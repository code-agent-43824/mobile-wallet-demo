package com.example.mobile_wallet_demo.rutoken

import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import java.io.File
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_CLASS
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_DERIVE
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_EC_PARAMS
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_ID
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_KEY_TYPE
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_PRIVATE
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_TOKEN
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11AttributeType.CKA_VALUE
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11MechanismType.CKM_ECDSA
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ObjectClass.CKO_PRIVATE_KEY
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ObjectClass.CKO_PUBLIC_KEY
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue.CKR_ATTRIBUTE_SENSITIVE
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue.CKR_ATTRIBUTE_TYPE_INVALID
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue.CKR_FUNCTION_NOT_SUPPORTED
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue.CKR_MECHANISM_INVALID
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11UserType.CKU_USER
import ru.rutoken.pkcs11wrapper.datatype.Pkcs11TokenInfo
import ru.rutoken.pkcs11wrapper.datatype.Pkcs11InitializeArgs
import ru.rutoken.pkcs11wrapper.main.Pkcs11Exception
import ru.rutoken.pkcs11wrapper.main.Pkcs11Session
import ru.rutoken.pkcs11wrapper.mechanism.Pkcs11Mechanism
import ru.rutoken.pkcs11wrapper.mechanism.parameter.CkVendorBip32DeriveParams
import ru.rutoken.pkcs11wrapper.`object`.key.Pkcs11EcPrivateKeyObject
import ru.rutoken.pkcs11wrapper.`object`.key.Pkcs11EcPublicKeyObject
import ru.rutoken.pkcs11wrapper.`object`.key.Pkcs11PrivateKeyObject
import ru.rutoken.pkcs11wrapper.rutoken.constant.RtPkcs11KeyType.CKK_VENDOR_BIP32
import ru.rutoken.pkcs11wrapper.rutoken.constant.RtPkcs11MechanismType.CKM_VENDOR_BIP32_DERIVE_PRIVATE_FROM_PRIVATE
import ru.rutoken.pkcs11wrapper.rutoken.constant.RtPkcs11MechanismType.CKM_VENDOR_BIP32_DERIVE_PUBLIC_FROM_PRIVATE
import ru.rutoken.pkcs11wrapper.rutoken.constant.RtPkcs11AttributeType.CKA_VENDOR_BIP32_CHAINCODE
import ru.rutoken.pkcs11wrapper.rutoken.constant.RtPkcs11AttributeType.CKA_VENDOR_BIP32_ID
import ru.rutoken.pkcs11wrapper.rutoken.main.RtPkcs11Session
import ru.rutoken.pkcs11wrapper.rutoken.main.RtPkcs11Token

/**
 * Serializes every PKCS#11 call on one thread and binds module lifetime to the
 * foreground Activity. The runtime owns all login/session guards; Dart only
 * receives opaque UUIDs.
 */
internal class RutokenRuntime private constructor(noBackupFilesDir: File) : DefaultLifecycleObserver {
    private val recovery = RutokenChildRecovery(noBackupFilesDir)
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "wallet-demo-rutoken").apply { isDaemon = true }
    }
    private val slotEventExecutor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "wallet-demo-rutoken-slots").apply { isDaemon = true }
    }
    private val module = WtPkcs11Module()
    private val sessions = linkedMapOf<String, OpenSession>()
    private val tokenMonitor = Object()
    // A new insertion has a new identity even when the SDK reuses its slot/token.
    private class Presence(val token: RtPkcs11Token)

    private var presentTokens = emptyMap<Long, Presence>()
    private var inspection: RutokenInspection<Presence>? = null
    private val activeOperations = mutableSetOf<String>()
    private val cancelledOperations = mutableSetOf<String>()
    private var slotEventGeneration = 0L
    private var initialized = false

    override fun onStart(owner: LifecycleOwner) {
        executor.execute { initializeIfNeeded() }
    }

    override fun onStop(owner: LifecycleOwner) {
        executor.execute { finalizeModule() }
    }

    fun <T> submit(block: RutokenRuntime.() -> T, callback: (Result<T>) -> Unit) {
        executor.execute {
            callback(runCatching {
                initializeIfNeeded()
                block()
            })
        }
    }

    fun inspectCard(operationId: String, expectedSerial: String?): Map<String, Any?> {
        inspection = null
        synchronized(tokenMonitor) {
            activeOperations += operationId
        }
        val tokenEntry = try {
            awaitSingleToken(operationId)
        } finally {
            synchronized(tokenMonitor) {
                activeOperations -= operationId
                cancelledOperations -= operationId
            }
        }
        val (slotId, presence) = tokenEntry
        val token = presence.token
        val info = token.tokenInfo
        val serial = info.serialNumber.trim()
        if (expectedSerial != null && (expectedSerial.isBlank() || serial != expectedSerial)) {
            throw RutokenWrongCardException()
        }
        val status = pinStatus(token, info)
        val mechanisms = optionalInfo { token.mechanismList.map { it.asLong } }
        val ticket = RutokenInspection(
            UUID.randomUUID().toString(), slotId, presence, serial, expectedSerial,
        )
        ticket.checkBinding(ticket.id, expectedSerial, currentToken(slotId), serial)
        inspection = ticket
        return mapOf(
            "inspectionId" to ticket.id,
            "tokenSerial" to serial,
            "tokenLabel" to info.label.trim(),
            "tokenModel" to info.model.trim(),
            "pinLocked" to status.locked,
            "pinFinalTry" to status.finalTry,
            "pinChangeRequired" to status.changeRequired,
            "pinRetriesLeft" to status.remaining,
            "mechanisms" to mechanisms,
        )
    }

    private fun currentToken(slotId: Long) = synchronized(tokenMonitor) { presentTokens[slotId] }

    private fun pinStatus(token: RtPkcs11Token, info: Pkcs11TokenInfo): RutokenPinStatus {
        val extended = optionalInfo { token.tokenInfoExtended }
        return RutokenPinStatus.from(
            locked = info.isUserPinLocked,
            lastTry = info.isUserPinFinalTry,
            changeRequired = info.isUserPinToBeChanged,
            retriesLeft = extended?.userRetryCountLeft,
            maxRetries = extended?.maxUserRetryCount,
        )
    }

    // Some card versions expose flags only. Do not ignore a transport failure.
    private inline fun <T> optionalInfo(read: () -> T): T? = try {
        read()
    } catch (error: Pkcs11Exception) {
        if (error.code != CKR_FUNCTION_NOT_SUPPORTED &&
            error.code != CKR_ATTRIBUTE_TYPE_INVALID && error.code != CKR_MECHANISM_INVALID
        ) throw error
        null
    }

    fun openSession(
        inspectionId: String,
        pin: String,
        expectedSerial: String?,
        confirmedLastTry: Boolean,
    ): Map<String, Any> {
        require(pin.isNotEmpty()) { "Rutoken PIN must not be empty." }
        val ticket = inspection ?: throw RutokenNfcLostException()
        if (ticket.id != inspectionId) throw RutokenNfcLostException()
        inspection = null
        val token = ticket.presence.token
        val slotId = ticket.slotId
        ticket.checkBinding(inspectionId, expectedSerial, currentToken(slotId), ticket.serial)
        val session = token.openSession(true)
        val (info, open) = try {
            // The card or its retry count could have changed during confirmation.
            val info = token.tokenInfo
            val status = pinStatus(token, info)
            ticket.checkBinding(inspectionId, expectedSerial, currentToken(slotId), info.serialNumber.trim())
            status.checkLogin(expectedSerial != null, confirmedLastTry)
            val login = session.login(CKU_USER, pin)
            info to OpenSession(slotId, session, login, ticket.serial, ticket.presence)
        } catch (error: Throwable) {
            runCatching { session.close() }
            throw error
        }
        val id = UUID.randomUUID().toString()
        sessions[id] = open
        try {
            onCard(id) { recoverInterruptedChild(it) }
            return mapOf(
                "sessionId" to id,
                "tokenLabel" to info.label.trim(),
                "tokenModel" to info.model.trim(),
                "tokenSerial" to open.serial,
            )
        } catch (error: Throwable) {
            runCatching { closeSession(id) }
            throw error
        }
    }

    fun cancelOperation(operationId: String) {
        synchronized(tokenMonitor) {
            if (operationId in activeOperations) {
                cancelledOperations += operationId
                tokenMonitor.notifyAll()
            }
        }
    }

    fun readAccountDescriptor(sessionId: String): Map<String, ByteArray> = onCard(sessionId) { open ->
        val master = findSingleMasterKey(open.session)
        val addressPoint = derivePoint(open.session, master, ethereumPath())
        open.walletPoint = addressPoint.copyOf()
        mapOf("addressPublicKey" to addressPoint)
    }

    fun readEthereumAccountKey(sessionId: String): Map<String, ByteArray> = onCard(sessionId) { open ->
        val session = open.session
        val master = findSingleMasterKey(session)
        val path = longArrayOf(hardened(44), hardened(60), hardened(0))
        publicAccount(session, master, path) +
            ("masterPublicKey" to derivePoint(session, master, longArrayOf()))
    }

    private fun publicAccount(
        session: RtPkcs11Session,
        master: Pkcs11PrivateKeyObject,
        path: LongArray,
    ): Map<String, ByteArray> {
        val parent = derivePoint(session, master, path.copyOf(path.size - 1))
        val account = derivePublic(session, master, path)
        try {
            // Only a derived PUBLIC object may supply an account chain code.
            return mapOf(
                "publicKey" to ecPoint(session, account),
                "accountChainCode" to account.getByteArrayAttributeValue(
                    session,
                    CKA_VENDOR_BIP32_CHAINCODE,
                ).byteArrayValue,
                "parentPublicKey" to parent,
            )
        } finally {
            session.objectManager.destroyObject(account)
        }
    }

    fun readBitcoinAccountKeys(
        sessionId: String,
        accountPaths: List<LongArray>,
        readMasterPoint: Boolean,
    ): Map<String, Any> = onCard(sessionId) { open ->
        require(accountPaths.size == 4 && accountPaths.all { path ->
            path.size == 3 && path.all { it in HARDENED until HARDENED * 2 }
        }) { "Expected four hardened Bitcoin account paths." }
        val session = open.session
        val master = findSingleMasterKey(session)
        buildMap {
            if (readMasterPoint) {
                // The vendor's public derivation uses an empty path for the master.
                put("masterPublicKey", derivePoint(session, master, longArrayOf()))
            }
            put("accounts", accountPaths.map { path ->
                // Check the xpub against a point independently derived by the card.
                publicAccount(session, master, path) +
                    ("firstPublicKey" to derivePoint(session, master, path + longArrayOf(0, 0)))
            })
        }
    }

    fun signDigest(sessionId: String, derivationPath: LongArray, digest: ByteArray): ByteArray {
        require(digest.size == 32) { "CKM_ECDSA input must be a 32-byte EVM digest." }
        return onCard(sessionId) { open ->
            val master = findSingleMasterKey(open.session)
            val walletPoint = open.walletPoint ?: derivePoint(open.session, master, ethereumPath())
            recovery.remember(open.serial, walletPoint, derivationPath)
            val derived = derivePrivate(open.session, master, derivationPath)
            try {
                open.session.signManager.signAtOnce(
                    digest,
                    Pkcs11Mechanism.make(CKM_ECDSA),
                    derived,
                )
            } finally {
                open.session.objectManager.destroyObject(derived)
                recovery.forget(open.serial)
            }
        }
    }

    fun readTonKeys(sessionId: String): List<Map<String, Any>> =
        onCard(sessionId) { RutokenTonKeys(it.session).readAll() }

    fun importTonKey(
        sessionId: String,
        seed: ByteArray,
        publicKey: ByteArray,
        requireEmptyMasterSlot: Boolean,
    ): Map<String, Any> {
        try {
            return onCard(sessionId) { open ->
                // Combined import writes TON first. Reject an occupied BIP32
                // slot before leaving an unrelated TON key on a working card.
                if (requireEmptyMasterSlot && findMasterKeys(open.session).isNotEmpty()) {
                    throw RutokenWalletExistsException()
                }
                RutokenTonKeys(open.session).importKey(randomObjectId(), seed, publicKey)
            }
        } finally {
            seed.fill(0)
        }
    }

    fun signTonHash(sessionId: String, keyId: ByteArray, hash: ByteArray): ByteArray =
        onCard(sessionId) { RutokenTonKeys(it.session).sign(keyId, hash) }

    /**
     * Mirrors the supplied demo's importBip32PrivateKey implementation. The
     * token receives only the raw BIP32 master private key + chain code; all
     * BIP39 and EVM-specific processing remains software-side.
     */
    fun importWallet(
        sessionId: String,
        masterPrivateKey: ByteArray,
        chainCode: ByteArray,
    ): Map<String, ByteArray> {
        try {
            return importWalletMaterial(sessionId, masterPrivateKey, chainCode)
        } finally {
            // MethodChannel byte arrays are mutable. Release the native-side
            // copies immediately after C_CreateObject returns.
            masterPrivateKey.fill(0)
            chainCode.fill(0)
        }
    }

    private fun importWalletMaterial(
        sessionId: String,
        masterPrivateKey: ByteArray,
        chainCode: ByteArray,
    ): Map<String, ByteArray> {
        require(masterPrivateKey.size == 32) { "BIP32 master private key must be 32 bytes." }
        require(chainCode.size == 32) { "BIP32 chain code must be 32 bytes." }
        return onCard(sessionId) { open ->
            if (findMasterKeys(open.session).isNotEmpty()) throw RutokenWalletExistsException()
            val template = listOf(
                open.session.attributeFactory.makeAttribute(CKA_CLASS, CKO_PRIVATE_KEY),
                open.session.attributeFactory.makeAttribute(CKA_PRIVATE, true),
                open.session.attributeFactory.makeAttribute(CKA_TOKEN, true),
                open.session.attributeFactory.makeAttribute(CKA_ID, randomObjectId()),
                open.session.attributeFactory.makeAttribute(CKA_KEY_TYPE, CKK_VENDOR_BIP32),
                open.session.attributeFactory.makeAttribute(CKA_DERIVE, true),
                open.session.attributeFactory.makeAttribute(CKA_VALUE, masterPrivateKey),
                open.session.attributeFactory.makeAttribute(CKA_VENDOR_BIP32_CHAINCODE, chainCode),
                open.session.attributeFactory.makeAttribute(CKA_EC_PARAMS, SECP256K1_OID),
            )
            val imported = open.session.objectManager.createObject(
                Pkcs11EcPrivateKeyObject::class.java,
                template,
            )
            try {
                val addressPublic = derivePublic(
                    open.session,
                    imported,
                    ethereumPath(),
                )
                try {
                    mapOf("addressPublicKey" to ecPoint(open.session, addressPublic))
                } finally {
                    open.session.objectManager.destroyObject(addressPublic)
                }
            } catch (error: Throwable) {
                // Do not leave a half-provisioned master if the immediate
                // reference public-derivation verification fails.
                runCatching { open.session.objectManager.destroyObject(imported) }
                throw error
            }
        }
    }

    /**
     * Runs [block] against an open session and reports a card pulled *during*
     * the operation as NFC loss.
     *
     * [requireSession] only catches a card removed between operations. When it
     * goes mid-operation the vendor library raises its own PKCS#11 failure,
     * whose text differs by call and by library version — v1.51 dogfood showed
     * that pattern-matching it produced the generic native error instead of the
     * specified NFC-loss message. Presence is therefore checked directly: the
     * slot-event listener already knows whether the card is still there, and
     * "the card is gone" is the fact the user needs, whatever the library
     * called it.
     */
    private fun <T> onCard(sessionId: String, block: (OpenSession) -> T): T {
        val open = requireSession(sessionId)
        try {
            return block(open)
        } catch (error: Throwable) {
            if (error is RutokenNfcLostException) throw error
            // A failure the card itself answered — a wrong or locked PIN — keeps
            // its own classification even if the card is pulled right after.
            if (RutokenFailures.isPinResponse(error)) throw error
            if (!awaitTokenRemoval(open)) throw error
            sessions.remove(sessionId)
            runCatching { open.close() }
            throw RutokenNfcLostException()
        }
    }

    /**
     * True once the slot no longer holds a token. Waits briefly rather than
     * sampling once: the slot-event listener runs on its own thread, so a
     * removal can lose the race against the failure it caused. The wait only
     * runs on an already-failing operation, so its cost is invisible.
     */
    private fun awaitTokenRemoval(open: OpenSession): Boolean {
        synchronized(tokenMonitor) {
            val deadline = System.nanoTime() + REMOVAL_CONFIRMATION_NANOS
            while (presentTokens[open.slotId] === open.presence) {
                val remaining = deadline - System.nanoTime()
                if (remaining <= 0) return false
                tokenMonitor.wait(
                    remaining / NANOS_PER_MILLISECOND,
                    (remaining % NANOS_PER_MILLISECOND).toInt(),
                )
            }
            return true
        }
    }

    fun closeSession(sessionId: String) {
        sessions.remove(sessionId)?.close()
    }

    private fun initializeIfNeeded() {
        if (initialized) return
        module.initializeModule(Pkcs11InitializeArgs.Builder().setOsLockingOk(true).build())
        initialized = true
        startSlotEvents()
    }

    private fun finalizeModule() {
        inspection = null
        stopSlotEvents()
        sessions.values.toList().forEach { runCatching { it.close() } }
        sessions.clear()
        if (initialized) {
            runCatching { module.finalizeModule() }
            initialized = false
        }
    }

    private fun awaitSingleToken(operationId: String): Pair<Long, Presence> {
        val deadline = System.nanoTime() + TOKEN_WAIT_NANOS
        synchronized(tokenMonitor) {
            while (true) {
                if (operationId in cancelledOperations) {
                    throw RutokenOperationCancelledException()
                }
                if (presentTokens.size == 1) return presentTokens.entries.single().toPair()
                if (presentTokens.size > 1) {
                    error("More than one Rutoken is connected; leave exactly one token in NFC range.")
                }

                val remaining = deadline - System.nanoTime()
                if (remaining <= 0) throw RutokenWaitTimeoutException()
                val waitMillis = remaining / NANOS_PER_MILLISECOND
                val waitNanos = (remaining % NANOS_PER_MILLISECOND).toInt()
                tokenMonitor.wait(waitMillis, waitNanos)
            }
        }
    }

    /**
     * The Android PC/SC bridge publishes NFC insertion/removal through
     * C_WaitForSlotEvent. Repeated C_GetSlotList calls only snapshot known
     * slots; they do not replace the bridge's blocking slot-event listener.
     */
    private fun startSlotEvents() {
        val generation = synchronized(tokenMonitor) {
            slotEventGeneration += 1
            presentTokens = currentTokens()
            tokenMonitor.notifyAll()
            slotEventGeneration
        }
        slotEventExecutor.execute {
            while (isSlotEventGenerationActive(generation)) {
                try {
                    val slot = module.waitForSlotEvent(false) ?: continue
                    synchronized(tokenMonitor) {
                        if (slotEventGeneration != generation) return@execute
                        presentTokens = if (slot.slotInfo.isTokenPresent) {
                            presentTokens + (slot.id to Presence(slot.token as RtPkcs11Token))
                        } else {
                            presentTokens - slot.id
                        }
                        tokenMonitor.notifyAll()
                    }
                } catch (_: Throwable) {
                    // C_Finalize unblocks the vendor's blocking slot wait during
                    // Activity teardown. A new generation is started on resume.
                    synchronized(tokenMonitor) {
                        if (slotEventGeneration == generation) {
                            presentTokens = emptyMap()
                            tokenMonitor.notifyAll()
                        }
                    }
                    return@execute
                }
            }
        }
    }

    private fun stopSlotEvents() {
        synchronized(tokenMonitor) {
            slotEventGeneration += 1
            presentTokens = emptyMap()
            tokenMonitor.notifyAll()
        }
    }

    private fun isSlotEventGenerationActive(generation: Long): Boolean =
        synchronized(tokenMonitor) { slotEventGeneration == generation }

    private fun currentTokens(): Map<Long, Presence> =
        module.getSlotList(true).associate { it.id to Presence(it.token as RtPkcs11Token) }

    private fun requireSession(id: String): OpenSession {
        val open = sessions[id] ?: error("Rutoken session is closed or unknown.")
        val tokenStillPresent = synchronized(tokenMonitor) {
            presentTokens[open.slotId] === open.presence
        }
        if (!tokenStillPresent) {
            sessions.remove(id)
            runCatching { open.close() }
            throw RutokenNfcLostException()
        }
        return open
    }

    private fun ethereumPath() = longArrayOf(hardened(44), hardened(60), hardened(0), 0, 0)

    private fun recoverInterruptedChild(open: OpenSession) {
        val session = open.session
        recovery.recover(
            serial = open.serial,
            keys = { findMasterKeys(session) },
            walletPoint = { key ->
                if (key.getDeriveAttributeValue(session).value == true) {
                    derivePoint(session, key, ethereumPath())
                } else null
            },
            matchesChild = { master, child, path ->
                master.handle != child.handle && matchesPublicChild(session, master, child, path)
            },
            destroy = { child -> session.objectManager.destroyObject(child) },
        )
    }

    private fun matchesPublicChild(
        session: RtPkcs11Session,
        master: Pkcs11PrivateKeyObject,
        child: Pkcs11PrivateKeyObject,
        path: LongArray,
    ): Boolean {
        // Recreate only a session PUBLIC object. CKA_ID, object order and a
        // four-byte fingerprint are insufficient evidence for deletion.
        val expected = derivePublic(session, master, path)
        try {
            val rootId: ByteArray
            val childId: ByteArray
            val expectedId: ByteArray
            try {
                rootId = master.getByteArrayAttributeValue(session, CKA_VENDOR_BIP32_ID).byteArrayValue
                childId = child.getByteArrayAttributeValue(session, CKA_VENDOR_BIP32_ID).byteArrayValue
                expectedId = expected.getByteArrayAttributeValue(session, CKA_VENDOR_BIP32_ID).byteArrayValue
            } catch (error: Pkcs11Exception) {
                if (error.code != CKR_ATTRIBUTE_TYPE_INVALID && error.code != CKR_ATTRIBUTE_SENSITIVE) {
                    throw error
                }
                if (child.getDeriveAttributeValue(session).value != true) return false
                return RutokenChildRecovery.sameChildPoint(
                    derivePoint(session, master, longArrayOf()),
                    derivePoint(session, child, longArrayOf()),
                    ecPoint(session, expected),
                )
            }
            return RutokenChildRecovery.sameChild(rootId, childId, expectedId)
        } finally {
            session.objectManager.destroyObject(expected)
        }
    }

    private fun findSingleMasterKey(session: RtPkcs11Session): Pkcs11PrivateKeyObject {
        val keys = findMasterKeys(session)
        check(keys.isNotEmpty()) {
            "Rutoken contains no BIP32 ECDSA master key; create or import a wallet first."
        }
        check(keys.size == 1) {
            "Rutoken contains ${keys.size} BIP32 ECDSA master keys; Wallet Demo currently supports exactly one."
        }
        return keys.single()
    }

    private fun findMasterKeys(session: RtPkcs11Session): List<Pkcs11PrivateKeyObject> {
        val template = listOf(
            session.attributeFactory.makeAttribute(CKA_CLASS, CKO_PRIVATE_KEY),
            session.attributeFactory.makeAttribute(CKA_PRIVATE, true),
            session.attributeFactory.makeAttribute(CKA_KEY_TYPE, CKK_VENDOR_BIP32),
        )
        return session.objectManager.findObjectsAtOnce(
            Pkcs11PrivateKeyObject::class.java,
            template,
        )
    }

    private fun derivePoint(
        session: RtPkcs11Session,
        master: Pkcs11PrivateKeyObject,
        path: LongArray,
    ): ByteArray {
        val publicKey = derivePublic(session, master, path)
        try {
            return ecPoint(session, publicKey)
        } finally {
            session.objectManager.destroyObject(publicKey)
        }
    }

    private fun derivePublic(
        session: RtPkcs11Session,
        master: Pkcs11PrivateKeyObject,
        path: LongArray,
    ): Pkcs11EcPublicKeyObject {
        val template = listOf(
            session.attributeFactory.makeAttribute(CKA_CLASS, CKO_PUBLIC_KEY),
            session.attributeFactory.makeAttribute(CKA_PRIVATE, false),
            session.attributeFactory.makeAttribute(CKA_TOKEN, false),
            session.attributeFactory.makeAttribute(CKA_KEY_TYPE, CKK_VENDOR_BIP32),
            session.attributeFactory.makeAttribute(CKA_EC_PARAMS, SECP256K1_OID),
        )
        return session.keyManager.deriveKey(
            Pkcs11EcPublicKeyObject::class.java,
            Pkcs11Mechanism.make(
                CKM_VENDOR_BIP32_DERIVE_PUBLIC_FROM_PRIVATE,
                // The SDK serializes an absent path as NULL with length zero.
                CkVendorBip32DeriveParams(path.takeUnless { it.isEmpty() }),
            ),
            master,
            template,
        )
    }

    private fun derivePrivate(
        session: RtPkcs11Session,
        master: Pkcs11PrivateKeyObject,
        path: LongArray,
    ): Pkcs11EcPrivateKeyObject {
        val template = listOf(
            session.attributeFactory.makeAttribute(CKA_CLASS, CKO_PRIVATE_KEY),
            session.attributeFactory.makeAttribute(CKA_PRIVATE, true),
            // Match the vendor demo exactly. The per-operation child is
            // destroyed in signDigest's finally block immediately after use.
            session.attributeFactory.makeAttribute(CKA_TOKEN, true),
            session.attributeFactory.makeAttribute(CKA_KEY_TYPE, CKK_VENDOR_BIP32),
            session.attributeFactory.makeAttribute(CKA_EC_PARAMS, SECP256K1_OID),
        )
        return session.keyManager.deriveKey(
            Pkcs11EcPrivateKeyObject::class.java,
            Pkcs11Mechanism.make(
                CKM_VENDOR_BIP32_DERIVE_PRIVATE_FROM_PRIVATE,
                CkVendorBip32DeriveParams(path),
            ),
            master,
            template,
        )
    }

    private fun ecPoint(session: Pkcs11Session, key: Pkcs11EcPublicKeyObject): ByteArray =
        key.getEcPointAttributeValue(session).byteArrayValue

    private fun hardened(index: Long): Long {
        require(index in 0 until HARDENED)
        return index or HARDENED
    }

    private fun randomObjectId(): ByteArray {
        val uuid = UUID.randomUUID()
        return ByteBuffer.allocate(16)
            .putLong(uuid.mostSignificantBits)
            .putLong(uuid.leastSignificantBits)
            .array()
    }

    private data class OpenSession(
        val slotId: Long,
        val session: RtPkcs11Session,
        val login: Pkcs11Session.LoginGuard,
        val serial: String,
        val presence: Presence,
    ) {
        var walletPoint: ByteArray? = null

        fun close() {
            try {
                login.close()
            } finally {
                session.close()
            }
        }
    }

    companion object {
        private const val TOKEN_WAIT_NANOS = 30_000_000_000L
        private const val NANOS_PER_MILLISECOND = 1_000_000L

        /**
         * How long a failed operation waits for the slot-event listener to
         * confirm a removal before the failure is reported as-is.
         */
        private const val REMOVAL_CONFIRMATION_NANOS = 400_000_000L
        private const val HARDENED = 0x80000000L
        private val SECP256K1_OID = byteArrayOf(0x06, 0x05, 0x2B, 0x81.toByte(), 0x04, 0x00, 0x0A)

        @Volatile private var instance: RutokenRuntime? = null

        fun get(noBackupFilesDir: File): RutokenRuntime =
            instance ?: synchronized(this) {
                instance ?: RutokenRuntime(noBackupFilesDir).also { instance = it }
            }
    }
}

internal class RutokenOperationCancelledException :
    RuntimeException("Rutoken NFC wait was cancelled.")

internal class RutokenWaitTimeoutException :
    RuntimeException("Rutoken was not detected over NFC within 30 seconds.")

internal class RutokenNfcLostException :
    RuntimeException("Rutoken NFC connection was lost.")

internal class RutokenWrongCardException :
    RuntimeException("Unexpected Rutoken serial.")

internal class RutokenWalletExistsException :
    RuntimeException("Rutoken already contains a wallet.")
