package com.example.mobile_wallet_demo.rutoken

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue
import ru.rutoken.pkcs11wrapper.constant.standard.Pkcs11ReturnValue.*
import ru.rutoken.pkcs11wrapper.main.Pkcs11Exception

class RutokenFailuresTest {
    private class Failure(code: Pkcs11ReturnValue) : Pkcs11Exception(code, "misleading CKR_PIN_LOCKED")

    @Test fun trustsSdkCodesEvenWithMisleadingTextOrWrappedCauses() {
        val wrapped = IllegalStateException("CKR_DEVICE_REMOVED", Failure(CKR_PIN_INCORRECT))
        assertEquals("rutoken_pin_invalid", RutokenFailures.classify("openBoundSession", wrapped))
        assertTrue(RutokenFailures.isPinResponse(wrapped))
        assertEquals("rutoken_operation_state", RutokenFailures.classify("signDigest", wrapped))
        val unknown = IllegalArgumentException("CKR_PIN_INCORRECT")
        assertFalse(RutokenFailures.isPinResponse(unknown))
        assertEquals("rutoken_native", RutokenFailures.classify("openSession", unknown))
    }

    @Test fun capabilityFallbackOnlyOnOptionalReads() {
        for (code in listOf(CKR_MECHANISM_INVALID, CKR_ATTRIBUTE_SENSITIVE, CKR_ATTRIBUTE_TYPE_INVALID)) {
            val error = Failure(code)
            assertEquals("rutoken_unsupported", RutokenFailures.classify("readBitcoinAccountKeys", error))
            assertEquals("rutoken_operation_state", RutokenFailures.classify("importWallet", error))
            assertEquals("rutoken_operation_state", RutokenFailures.classify("signDigest", error))
        }
    }

    @Test fun distinguishesCardStateFromTransportErrors() {
        for ((code, category) in mapOf(
            CKR_PIN_LOCKED to "rutoken_pin_locked",
            CKR_DEVICE_MEMORY to "rutoken_storage_full",
            CKR_DEVICE_ERROR to "rutoken_device_error",
            CKR_TOKEN_NOT_PRESENT to "rutoken_nfc_lost",
            CKR_DEVICE_REMOVED to "rutoken_nfc_lost",
            CKR_FUNCTION_NOT_SUPPORTED to "rutoken_unsupported",
            CKR_SESSION_HANDLE_INVALID to "rutoken_session_expired",
            CKR_USER_NOT_LOGGED_IN to "rutoken_session_expired",
            CKR_OPERATION_ACTIVE to "rutoken_operation_state",
            CKR_GENERAL_ERROR to "rutoken_native",
        )) assertEquals(category, RutokenFailures.classify("importTonKey", Failure(code)))
        assertEquals("rutoken_wrong_card", RutokenFailures.classify("openBoundSession", RutokenWrongCardException()))
    }
}
