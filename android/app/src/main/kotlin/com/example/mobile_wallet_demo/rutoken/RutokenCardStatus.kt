package com.example.mobile_wallet_demo.rutoken

/** Public information only. The retry counter is optional on older cards. */
internal data class RutokenPinStatus(
    val remaining: Long?,
    val locked: Boolean,
    val finalTry: Boolean,
    val changeRequired: Boolean,
) {
    fun checkLogin(savedPin: Boolean, confirmedLastTry: Boolean) {
        if (locked) throw RutokenPinLockedException()
        if (savedPin && (changeRequired || finalTry)) throw RutokenManualPinException()
        if (finalTry && !confirmedLastTry) throw RutokenLastTryException()
    }

    companion object {
        fun from(
            locked: Boolean,
            lastTry: Boolean,
            changeRequired: Boolean,
            retriesLeft: Long?,
            maxRetries: Long?,
        ): RutokenPinStatus {
            val remaining = retriesLeft?.takeIf {
                maxRetries != null && maxRetries > 0 && it in 0L..maxRetries
            }
            val blocked = locked || remaining == 0L
            return RutokenPinStatus(
                remaining,
                blocked,
                !blocked && (lastTry || remaining == 1L),
                changeRequired,
            )
        }
    }
}

internal class RutokenPinLockedException : RuntimeException()
internal class RutokenManualPinException : RuntimeException()
internal class RutokenLastTryException : RuntimeException()

/** A slot can be reused after a card leaves the field, even by the same serial.
 * A new inspection supersedes the old one. The runtime consumes the ticket before login.
 */
internal class RutokenInspection<T>(
    val id: String,
    val slotId: Long,
    val presence: T,
    val serial: String,
    val expectedSerial: String?,
) {
    fun checkBinding(request: String, expected: String?, current: T?, actualSerial: String) {
        if (request != id || current !== presence) throw RutokenNfcLostException()
        if (expectedSerial != expected || actualSerial != serial ||
            (expected != null && (expected.isBlank() || expected != actualSerial))
        ) throw RutokenWrongCardException()
    }
}
