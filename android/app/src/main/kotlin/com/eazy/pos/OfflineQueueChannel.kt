package com.eazy.pos

import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.FileNotFoundException

internal fun registerOfflineQueueChannel(messenger: BinaryMessenger, filesDir: File) {
    val file = AtomicFile(File(filesDir, "offline-pos-queue.json"))
    MethodChannel(
        messenger,
        "com.eazy.pos/offline_queue",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    ).setMethodCallHandler { call, result ->
        try {
            when (call.method) {
                "read" -> {
                    val payload = try {
                        file.readFully().toString(Charsets.UTF_8)
                    } catch (error: FileNotFoundException) {
                        if (file.baseFile.exists()) throw error
                        null
                    }
                    result.success(payload)
                }
                "write" -> {
                    val payload = requireNotNull(call.arguments as? String)
                    val stream = file.startWrite()
                    try {
                        stream.write(payload.toByteArray(Charsets.UTF_8))
                        stream.fd.sync()
                        file.finishWrite(stream)
                    } catch (error: Exception) {
                        file.failWrite(stream)
                        throw error
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("OFFLINE_QUEUE_IO", "Unable to access the offline sale queue.", null)
        }
    }
}
