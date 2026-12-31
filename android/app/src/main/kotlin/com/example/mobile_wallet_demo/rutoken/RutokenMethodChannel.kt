package com.example.mobile_wallet_demo.rutoken

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class RutokenMethodChannel(
    messenger: BinaryMessenger,
    private val runtime: RutokenRuntime,
    private val activity: Activity,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL_NAME)

    fun register() {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "inspectCard" -> execute(call.method, result) {
                runtime.inspectCard(
                    operationId = call.requiredString("operationId"),
                    expectedSerial = call.argument<String>("expectedSerial"),
                )
            }
            "openSession", "openBoundSession" -> execute(call.method, result) {
                runtime.openSession(
                    inspectionId = call.requiredString("inspectionId"),
                    confirmedLastTry = call.argument<Boolean>("confirmedLastTry") == true,
                    expectedSerial = if (call.method == "openBoundSession") {
                        call.requiredString("expectedSerial")
                    } else null,
                    pin = call.requiredString("pin"),
                )
            }
            "cancelOperation" -> {
                runtime.cancelOperation(call.requiredString("operationId"))
                result.success(null)
            }
            "readAccountDescriptor" -> execute(call.method, result) {
                runtime.readAccountDescriptor(call.requiredString("sessionId"))
            }
            "readEthereumAccountKey" -> execute(call.method, result) {
                runtime.readEthereumAccountKey(call.requiredString("sessionId"))
            }
            "readBitcoinAccountKeys" -> execute(call.method, result) {
                val paths = call.argument<List<List<Number>>>("accountPaths")
                    ?: throw IllegalArgumentException("Missing 'accountPaths'.")
                runtime.readBitcoinAccountKeys(
                    sessionId = call.requiredString("sessionId"),
                    accountPaths = paths.map { path -> path.map(Number::toLong).toLongArray() },
                    readMasterPoint = call.argument<Boolean>("readMasterPoint") == true,
                )
            }
            "signDigest" -> execute(call.method, result) {
                runtime.signDigest(
                    sessionId = call.requiredString("sessionId"),
                    derivationPath = call.requiredLongArray("derivationPath"),
                    digest = call.requiredBytes("digest"),
                )
            }
            "importWallet" -> execute(call.method, result) {
                runtime.importWallet(
                    sessionId = call.requiredString("sessionId"),
                    masterPrivateKey = call.requiredBytes("masterPrivateKey"),
                    chainCode = call.requiredBytes("chainCode"),
                )
            }
            "readTonKeys" -> execute(call.method, result) {
                runtime.readTonKeys(call.requiredString("sessionId"))
            }
            "importTonKey", "importWalletTonKey" -> execute(call.method, result) {
                runtime.importTonKey(
                    requireEmptyMasterSlot = call.method == "importWalletTonKey",
                    sessionId = call.requiredString("sessionId"),
                    seed = call.requiredBytes("seed"),
                    publicKey = call.requiredBytes("publicKey"),
                )
            }
            "signTonHash" -> execute(call.method, result) {
                runtime.signTonHash(
                    sessionId = call.requiredString("sessionId"),
                    keyId = call.requiredBytes("keyId"),
                    hash = call.requiredBytes("hash"),
                )
            }
            "closeSession" -> execute(call.method, result) {
                runtime.closeSession(call.requiredString("sessionId"))
                null
            }
            else -> result.notImplemented()
        }
    }

    private fun execute(method: String, result: MethodChannel.Result, block: RutokenRuntime.() -> Any?) {
        runtime.submit(block) { operation ->
            activity.runOnUiThread {
                operation.fold(
                    onSuccess = result::success,
                    onFailure = { error ->
                        val code = RutokenFailures.classify(method, error)
                        result.error(code, nativeErrorMessage(code), null)
                    },
                )
            }
        }
    }

    private fun MethodCall.requiredString(name: String): String =
        argument<String>(name)?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("Missing non-empty '$name'.")

    private fun MethodCall.requiredBytes(name: String): ByteArray =
        argument<ByteArray>(name) ?: throw IllegalArgumentException("Missing '$name'.")

    private fun MethodCall.requiredLongArray(name: String): LongArray {
        val values = argument<List<Number>>(name)
            ?: throw IllegalArgumentException("Missing '$name'.")
        return values.map(Number::toLong).toLongArray()
    }

    private fun nativeErrorMessage(code: String): String =
        when (code) {
            "rutoken_cancelled" -> "Rutoken NFC wait was cancelled."
            "rutoken_timeout" -> "Rutoken was not detected over NFC within 30 seconds."
            "rutoken_pin_invalid" -> "Rutoken PIN is invalid."
            "rutoken_pin_locked" -> "Rutoken PIN is locked."
            "rutoken_nfc_lost" -> "Rutoken NFC connection was lost."
            else -> "Rutoken native operation failed."
        }

    companion object {
        const val CHANNEL_NAME = "wallet_demo/rutoken"
    }
}
