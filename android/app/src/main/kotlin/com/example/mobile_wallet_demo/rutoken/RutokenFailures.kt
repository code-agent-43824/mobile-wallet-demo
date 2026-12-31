package com.example.mobile_wallet_demo.rutoken

import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue.*
import ru.rutoken.pkcs11wrapper.main.Pkcs11Exception

/** Map only public SDK result codes. Neither raw diagnostics nor key data cross the channel. */
internal object RutokenFailures {
    private fun code(error: Throwable): Long? =
        generateSequence(error) { it.cause }.take(8)
            .filterIsInstance<Pkcs11Exception>().firstOrNull()?.code?.asLong

    fun isPinResponse(error: Throwable): Boolean = when (code(error)) {
        CKR_PIN_INCORRECT.asLong, CKR_PIN_INVALID.asLong, CKR_PIN_LOCKED.asLong,
        CKR_PIN_LEN_RANGE.asLong, CKR_PIN_EXPIRED.asLong -> true
        else -> false
    }

    fun classify(operation: String, error: Throwable): String {
        when (error) {
            is RutokenPinLockedException -> return "rutoken_pin_locked"
            is RutokenManualPinException -> return "rutoken_manual_pin"
            is RutokenLastTryException -> return "rutoken_last_try"
            is RutokenWrongCardException -> return "rutoken_wrong_card"
            is RutokenWalletExistsException -> return "rutoken_wallet_exists"
            is RutokenTonKeyExistsException -> return "rutoken_ton_key_exists"
            is RutokenOperationCancelledException -> return "rutoken_cancelled"
            is RutokenWaitTimeoutException -> return "rutoken_timeout"
            is RutokenNfcLostException -> return "rutoken_nfc_lost"
        }
        // Only optional reads may be skipped on older cards. A rejected
        // operation must never turn a failed write into a capability fallback.
        val optionalRead = when (operation) {
            "readEthereumAccountKey", "readBitcoinAccountKeys", "readTonKeys" -> true
            else -> false
        }
        val login = operation == "openSession" || operation == "openBoundSession"
        return when (code(error)) {
            CKR_PIN_LOCKED.asLong -> "rutoken_pin_locked"
            CKR_PIN_INCORRECT.asLong, CKR_PIN_INVALID.asLong, CKR_PIN_LEN_RANGE.asLong ->
                if (login) "rutoken_pin_invalid" else "rutoken_operation_state"
            CKR_USER_NOT_LOGGED_IN.asLong, CKR_SESSION_CLOSED.asLong,
            CKR_SESSION_HANDLE_INVALID.asLong -> "rutoken_session_expired"
            CKR_TOKEN_NOT_PRESENT.asLong, CKR_DEVICE_REMOVED.asLong -> "rutoken_nfc_lost"
            CKR_DEVICE_ERROR.asLong -> "rutoken_device_error"
            CKR_DEVICE_MEMORY.asLong -> "rutoken_storage_full"
            CKR_FUNCTION_NOT_SUPPORTED.asLong -> "rutoken_unsupported"
            CKR_ATTRIBUTE_TYPE_INVALID.asLong, CKR_ATTRIBUTE_SENSITIVE.asLong,
            CKR_MECHANISM_INVALID.asLong ->
                if (optionalRead) "rutoken_unsupported" else "rutoken_operation_state"
            CKR_PIN_EXPIRED.asLong, CKR_USER_PIN_NOT_INITIALIZED.asLong,
            CKR_OPERATION_ACTIVE.asLong, CKR_OPERATION_NOT_INITIALIZED.asLong,
            CKR_KEY_FUNCTION_NOT_PERMITTED.asLong, CKR_TOKEN_WRITE_PROTECTED.asLong,
            CKR_ACTION_PROHIBITED.asLong -> "rutoken_operation_state"
            else -> "rutoken_native"
        }
    }
}
