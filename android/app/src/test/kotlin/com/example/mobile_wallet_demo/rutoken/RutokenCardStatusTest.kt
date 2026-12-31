package com.example.mobile_wallet_demo.rutoken

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class RutokenCardStatusTest {
    private fun status(
        locked: Boolean = false,
        last: Boolean = false,
        change: Boolean = false,
        left: Long? = null,
        max: Long? = null,
    ) = RutokenPinStatus.from(locked, last, change, left, max)

    @Test fun supportsFlagsWithoutAnExtendedCounter() {
        val unknown = status()
        assertNull(unknown.remaining)
        assertFalse(unknown.finalTry)
        unknown.checkLogin(savedPin = false, confirmedLastTry = false)
        assertNull(status(left = 0, max = 0).remaining)
        assertNull(status(left = -1, max = 3).remaining)
        assertNull(status(left = 10, max = 3).remaining)
        assertEquals(2L, status(left = 2, max = 3).remaining)
    }

    @Test fun aBlockedCardNeverUsesAPin() {
        for (blocked in listOf(status(locked = true), status(left = 0, max = 3))) {
            for (saved in listOf(false, true)) {
                assertThrows(RutokenPinLockedException::class.java) {
                    blocked.checkLogin(saved, confirmedLastTry = true)
                }
            }
        }
    }

    @Test fun lastAttemptRequiresExplicitManualConfirmation() {
        for (last in listOf(status(last = true), status(left = 1, max = 3), status(last = true, left = 2, max = 3))) {
            assertTrue(last.finalTry)
            assertThrows(RutokenManualPinException::class.java) { last.checkLogin(true, true) }
            assertThrows(RutokenLastTryException::class.java) { last.checkLogin(false, false) }
            last.checkLogin(false, true)
        }
    }

    @Test fun changeFlagStopsOnlyTheSavedPin() {
        val changed = status(change = true)
        assertThrows(RutokenManualPinException::class.java) { changed.checkLogin(true, false) }
        changed.checkLogin(false, false)
    }

    @Test fun noAuthorizationAfterRemovalReinsertionOrChangingTheBinding() {
        val present = Any()
        val card = RutokenInspection("id", 1, present, "001", "001")
        card.checkBinding("id", "001", present, "001")
        for (other in listOf(null, Any())) {
            assertThrows(RutokenNfcLostException::class.java) {
                card.checkBinding("id", "001", other, "001")
            }
        }
        assertThrows(RutokenNfcLostException::class.java) {
            card.checkBinding("stale", "001", present, "001")
        }
        assertThrows(RutokenWrongCardException::class.java) {
            card.checkBinding("id", null, present, "001")
        }
        assertThrows(RutokenWrongCardException::class.java) {
            card.checkBinding("id", "001", present, "1")
        }
    }
}
