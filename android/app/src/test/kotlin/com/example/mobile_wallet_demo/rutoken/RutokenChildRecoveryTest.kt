package com.example.mobile_wallet_demo.rutoken

import java.io.IOException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class RutokenChildRecoveryTest {
    @get:Rule val folder = TemporaryFolder()

    // A fresh instance on each call models a restart between signing and login.
    private val recovery get() = RutokenChildRecovery(folder.root)
    private val h = 0x80000000L
    private val eth = longArrayOf(h + 44, h + 60, h, 0, 0)
    private val btc = longArrayOf(h + 84, h + 1, h, 1, 21)
    private val wallet = ByteArray(65) { 7 }.apply { this[0] = 4 }
    private val master = Key(wallet, 1)
    private val child = Key(null, 2)
    private val other = Key(ByteArray(65) { 9 }.apply { this[0] = 4 }, 3)
    private val destroyed = mutableListOf<Key>()
    private var scans = 0

    private class Key(val point: ByteArray?, id: Byte) {
        val identifier = ByteArray(20) { id }
    }

    private fun tap(
        keys: List<Key> = listOf(master, child),
        serial: String = "card-A",
        expectedPath: LongArray = eth,
        remove: (Key) -> Unit = { destroyed.add(it) },
    ) {
        recovery.recover(
            serial, { scans++; keys }, { it.point },
            { root, candidate, path ->
                assertEquals(master, root)
                assertArrayEquals(expectedPath, path)
                RutokenChildRecovery.sameChild(root.identifier, candidate.identifier, child.identifier)
            },
            remove,
        )
    }

    @Test fun noRecordOrCompletedOperationNeverScansTheCard() {
        tap()
        recovery.remember("card-A", wallet, eth)
        recovery.forget("card-A")
        tap()
        assertEquals(0, scans)
        assertTrue(destroyed.isEmpty())
    }

    @Test fun interruptedSignRemovesOnlyTheMatchingChildOnceInEitherOrder() {
        for (path in listOf(eth, btc, longArrayOf(h + 44, h, h, 0, 3))) {
            for (keys in listOf(listOf(master, child), listOf(child, master))) {
                recovery.remember("card-A", wallet, path)
                tap(keys, expectedPath = path)
                tap(keys, expectedPath = path)
                assertEquals(listOf(child), destroyed)
                destroyed.clear()
            }
        }
        assertEquals(6, scans)
    }

    @Test fun aSecondCardWithTheSameKeysCannotConsumeTheFirstCardsRecord() {
        recovery.remember("card-A", wallet, eth)
        tap(serial = "card-a")
        tap(serial = "card-B")
        tap(serial = "")
        assertEquals(0, scans)
        recovery.remember("card-B", wallet, btc)
        tap(serial = "card-B", expectedPath = btc)
        tap()
        assertEquals(listOf(child, child), destroyed)
    }

    @Test fun pendingFileKeepsOnlyThePathAndDigestAndDisappearsAfterCleanup() {
        recovery.remember("card-A", wallet, btc)
        val file = folder.root.listFiles()!!.single()
        assertFalse(file.name.contains("card-A"))
        assertEquals(52L, file.length())
        tap(expectedPath = btc)
        assertFalse(file.exists())
    }

    @Test fun missingSerialOrUnsafePathCannotAuthorizeDeletion() {
        recovery.remember("", wallet, eth)
        for (path in listOf(longArrayOf(), eth.copyOf(3), longArrayOf(h, h, h, h, 0))) {
            assertThrows(IllegalArgumentException::class.java) {
                recovery.remember("card-A", wallet, path)
            }
        }
        assertTrue(folder.root.listFiles()!!.isEmpty())
    }

    @Test fun interruptionBeforeCreationOrAfterRemovalLeavesOnlyMaster() {
        recovery.remember("card-A", wallet, eth)
        tap(listOf(master))
        tap()
        assertTrue(destroyed.isEmpty())
        assertEquals(1, scans)
    }

    @Test fun unrelatedAmbiguousAndReplacedWalletObjectsStayUntouched() {
        recovery.remember("card-A", wallet, eth)
        tap(emptyList())
        tap(listOf(other))
        tap(listOf(child))
        tap(listOf(master, other))
        tap(listOf(other, child))
        tap(listOf(master, Key(wallet.copyOf(), 4)))
        tap(listOf(master, child, other))
        tap(listOf(master, master))
        assertTrue(destroyed.isEmpty())
        tap()
        assertEquals(listOf(child), destroyed)
    }

    @Test fun anotherDisconnectKeepsTheRecordUntilSuccessfulDestruction() {
        recovery.remember("card-A", wallet, eth)
        assertThrows(IOException::class.java) {
            tap { throw IOException("NFC lost") }
        }
        tap()
        tap()
        assertEquals(listOf(child), destroyed)
        assertEquals(2, scans)
    }

    @Test fun aCorruptOrCopiedRecordDoesNotAuthorizeCleanup() {
        recovery.remember("card-A", wallet, eth)
        val file = folder.root.listFiles()!!.single()
        val original = file.readBytes()
        recovery.remember("card-B", wallet, btc)
        folder.root.listFiles()!!.single { it != file }.writeBytes(original)
        tap(serial = "card-B")
        file.writeBytes(original.copyOf(16))
        tap()
        file.writeBytes(original.copyOf().apply { this[0] = 0 })
        tap()
        file.writeBytes(original.copyOf().apply { this[lastIndex]++ })
        tap()
        file.writeBytes(original.copyOf().apply { this[19] = 22 })
        tap()
        assertTrue(destroyed.isEmpty())
    }

    @Test fun failedVerificationPreservesTheEvidenceAndNeverDestroysAnObject() {
        recovery.remember("card-A", wallet, btc)
        assertThrows(IOException::class.java) {
            recovery.recover(
                serial = "card-A",
                keys = { listOf(master, child) },
                walletPoint = { it.point },
                matchesChild = { _, _, _ -> throw IOException("NFC lost during verification") },
                destroy = { destroyed.add(it) },
            )
        }
        assertTrue(destroyed.isEmpty())
        tap(expectedPath = btc)
        assertEquals(listOf(child), destroyed)
    }

    @Test fun onlyMatchingPublicPointsInTheSameEncodingCanSubstituteForIdentifiers() {
        val root = ByteArray(33) { 2 }
        val point = ByteArray(33) { 3 }
        val der = byteArrayOf(4, 33)
        val uncompressed = ByteArray(65) { 4 }
        val bad = ByteArray(33)
        assertTrue(RutokenChildRecovery.sameChildPoint(root, point, point.copyOf()))
        assertTrue(RutokenChildRecovery.sameChildPoint(der + root, der + point, der + point))
        assertTrue(RutokenChildRecovery.sameChildPoint(wallet, uncompressed, uncompressed))
        assertFalse(RutokenChildRecovery.sameChildPoint(root, point, root))
        assertFalse(RutokenChildRecovery.sameChildPoint(root, root, root))
        assertFalse(RutokenChildRecovery.sameChildPoint(root, der + root, der + root))
        assertFalse(RutokenChildRecovery.sameChildPoint(root, bad, bad))
        assertFalse(RutokenChildRecovery.sameChildPoint(bad, point, point))
        val truncated = byteArrayOf(4, 32) + point
        assertFalse(RutokenChildRecovery.sameChildPoint(der + root, truncated, truncated))
    }

    @Test fun comparisonRequiresTheFullChildIdentifierDistinctFromTheMaster() {
        val root = master.identifier
        val id = child.identifier
        assertTrue(RutokenChildRecovery.sameChild(root, id, id.copyOf()))
        assertFalse(RutokenChildRecovery.sameChild(root, id, id.copyOf().apply { this[19]++ }))
        assertFalse(RutokenChildRecovery.sameChild(root, root, root))
        assertFalse(RutokenChildRecovery.sameChild(root, id.copyOf(4), id.copyOf(4)))
        assertFalse(RutokenChildRecovery.sameChild(root, ByteArray(20), ByteArray(20)))
        assertFalse(RutokenChildRecovery.sameChild(ByteArray(0), id, id))
    }
}
