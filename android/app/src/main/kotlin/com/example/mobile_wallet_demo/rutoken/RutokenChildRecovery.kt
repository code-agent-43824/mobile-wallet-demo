package com.example.mobile_wallet_demo.rutoken

import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Base64

/**
 * One in-flight private derivation per card. All calls run on RutokenRuntime's
 * serial executor. Only the public path and a digest bound to the card and
 * the wallet's verified ETH point survive process death. No token handles.
 */
internal class RutokenChildRecovery(private val directory: File) {
    fun remember(serial: String, walletPoint: ByteArray, path: LongArray) {
        if (serial.isBlank()) return
        // The account reader already validates the point. Keep the exact SDK
        // bytes so recovery does not change the encodings signing accepts.
        require(isWalletPath(path) && walletPoint.isNotEmpty())
        val encoded = ByteBuffer.allocate(PATH_BYTES)
        for (index in path) encoded.putInt(index.toInt())
        // No child is created until this write completes. An interrupted or
        // corrupt record cannot pass the size and wallet checks below.
        FileOutputStream(record(serial)).use { output ->
            output.write(encoded.array())
            output.write(proof(serial, encoded.array(), walletPoint))
            output.fd.sync()
        }
    }

    fun forget(serial: String) {
        if (serial.isNotBlank()) record(serial).delete()
    }

    /**
     * Only the original master and exactly one matching, reproducible child
     * qualify. Leave unrelated objects alone, regardless of iteration order.
     * Failure during deletion leaves the record for the next authenticated tap.
     */
    fun <K : Any> recover(
        serial: String,
        keys: () -> List<K>,
        walletPoint: (K) -> ByteArray?,
        matchesChild: (K, K, LongArray) -> Boolean,
        destroy: (K) -> Unit,
    ) {
        if (serial.isBlank()) return
        val file = record(serial)
        if (file.length() != (PATH_BYTES + 32).toLong()) return
        val bytes = file.readBytes()
        if (bytes.size != PATH_BYTES + 32) return
        val encoded = bytes.copyOfRange(0, PATH_BYTES)
        val input = ByteBuffer.wrap(encoded)
        val path = LongArray(PATH_COMPONENTS) { input.int.toLong() and 0xffffffffL }
        if (!isWalletPath(path)) return
        val expected = bytes.copyOfRange(PATH_BYTES, bytes.size)
        val candidates = keys()
        if (candidates.size !in 1..2) return
        val master = candidates.singleOrNull { key ->
            val point = walletPoint(key) ?: return@singleOrNull false
            point.isNotEmpty() && proof(serial, encoded, point).contentEquals(expected)
        } ?: return
        if (candidates.size == 2) {
            val child = candidates.single { it !== master }
            if (!matchesChild(master, child, path)) return
            destroy(child)
        }
        // A single, verified master also covers a disconnect after destruction.
        forget(serial)
    }

    private fun record(serial: String): File {
        val hash = MessageDigest.getInstance("SHA-256").digest(serial.toByteArray())
        val id = Base64.getUrlEncoder().withoutPadding().encodeToString(hash)
        return File(directory, "rutoken-pending-v1-$id")
    }

    private fun proof(serial: String, path: ByteArray, point: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").run {
            update(serial.toByteArray())
            update(path)
            digest(point)
        }

    private fun isWalletPath(path: LongArray): Boolean {
        if (path.size != PATH_COMPONENTS || path[2] != HARDENED) return false
        if (path[1] == HARDENED + 60) {
            return path[0] == HARDENED + 44 && path[3] == 0L && path[4] == 0L
        }
        return (path[0] == HARDENED + 44 || path[0] == HARDENED + 84) &&
            path[1] in HARDENED..(HARDENED + 1) &&
            path[3] in 0L..1L && path[4] in 0L until HARDENED
    }

    companion object {
        private const val HARDENED = 0x80000000L
        private const val PATH_COMPONENTS = 5
        private const val PATH_BYTES = PATH_COMPONENTS * Int.SIZE_BYTES

        fun sameChild(rootId: ByteArray, childId: ByteArray, expectedId: ByteArray): Boolean =
            rootId.size == 20 && childId.size == 20 &&
                rootId.any { it != 0.toByte() } && childId.any { it != 0.toByte() } &&
                !childId.contentEquals(rootId) && childId.contentEquals(expectedId)

        // Require identical SDK encodings. Never interpret a missing, truncated
        // or differently encoded point as proof that the keys are distinct.
        fun sameChildPoint(root: ByteArray, child: ByteArray, expected: ByteArray): Boolean =
            root.size == child.size && isPublicPoint(root) && isPublicPoint(child) &&
                !root.contentEquals(child) && child.contentEquals(expected)

        private fun isPublicPoint(bytes: ByteArray): Boolean {
            val offset = when (bytes.size) {
                33, 65 -> 0
                35, 67 -> {
                    if (bytes[0].toInt() != 4 || bytes[1].toInt() != bytes.size - 2) return false
                    2
                }
                else -> return false
            }
            val prefix = bytes[offset].toInt()
            val validPrefix = if (bytes.size - offset == 33) prefix == 2 || prefix == 3 else prefix == 4
            return validPrefix && (offset + 1 until bytes.size).any { bytes[it].toInt() != 0 }
        }
    }
}
