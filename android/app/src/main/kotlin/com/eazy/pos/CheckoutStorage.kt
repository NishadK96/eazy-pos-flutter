package com.eazy.pos

import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileNotFoundException

private val checkoutLock = Any()

private fun readSaved(file: AtomicFile): String? = try {
    file.readFully().toString(Charsets.UTF_8)
} catch (error: FileNotFoundException) {
    if (file.baseFile.exists() || File(file.baseFile.path + ".bak").exists()) throw error
    null
}

private fun saveVerified(file: AtomicFile, text: String) {
    val stream = file.startWrite()
    try {
        stream.write(text.toByteArray(Charsets.UTF_8))
        stream.fd.sync()
        file.finishWrite(stream)
    } catch (error: Exception) {
        file.failWrite(stream)
        throw error
    }
    check(readSaved(file) == text)
}

internal fun registerCheckoutStorage(messenger: BinaryMessenger, directory: File) {
    val queue = AtomicFile(File(directory, "pos-orders-v96.json"))
    val sequence = AtomicFile(File(directory, "pos-sequence-70-74"))
    MethodChannel(messenger, "com.eazy.pos/checkout_storage",
        StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
    ).setMethodCallHandler { call, result ->
        try {
            synchronized(checkoutLock) {
                when (call.method) {
                    "read" -> result.success(readSaved(queue))
                    "write" -> {
                        // Never overwrite a concurrent write from another engine.
                        check(readSaved(queue) == call.argument<String>("previous"))
                        saveVerified(queue, requireNotNull(call.argument<String>("payload")))
                        result.success(true)
                    }
                    "next" -> {
                        val floor = (call.arguments as Number).toLong()
                        val last = maxOf(floor, readSaved(sequence)?.toLong() ?: 0L)
                        check(last in 0L until Long.MAX_VALUE)
                        saveVerified(sequence, (last + 1).toString())
                        result.success(last + 1)
                    }
                    else -> result.notImplemented()
                }
            }
        } catch (error: Exception) {
            result.error("CHECKOUT_STORAGE", "Unable to verify offline storage. Check available space and retry.", null)
        }
    }
}
