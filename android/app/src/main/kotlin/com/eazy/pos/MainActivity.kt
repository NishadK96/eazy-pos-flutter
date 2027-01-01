package com.eazy.pos

import android.Manifest
import android.app.PendingIntent
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import io.flutter.plugin.common.StandardMethodCodec
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import com.sunmi.peripheral.printer.InnerPrinterCallback
import com.sunmi.peripheral.printer.InnerPrinterManager
import com.sunmi.peripheral.printer.InnerResultCallback
import com.sunmi.peripheral.printer.SunmiPrinterService
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var rearDisplay: RearDisplayController? = null
    private var sunmiPrinter: SunmiPrinterService? = null
    private val sunmiJobLock = Any()
    private var sunmiBound = false
    private val sunmiCallback = object : InnerPrinterCallback() {
        override fun onConnected(service: SunmiPrinterService) {
            runOnUiThread { sunmiPrinter = service }
        }

        override fun onDisconnected() {
            runOnUiThread { sunmiPrinter = null }
        }
    }
    private val channelName = "com.eazy.pos/bluetooth_printer"
    private val usbPermissionAction = "com.eazy.pos.USB_PRINTER_PERMISSION"
    private val connectPermissionRequest = 3017
    private val serialPortUuid = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private var pendingListResult: MethodChannel.Result? = null
    private var pendingUsbPrint: PendingUsbPrint? = null
    private var usbReceiverRegistered = false

    private data class PendingUsbPrint(
        val deviceId: Int,
        val bytes: ByteArray,
        val result: MethodChannel.Result,
    )

    private val usbPermissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != usbPermissionAction) return
            val pending = pendingUsbPrint ?: return
            val device = usbDeviceFrom(intent)
            if (device == null || device.deviceId != pending.deviceId) return
            pendingUsbPrint = null
            if (intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)) {
                writeUsb(device, pending.bytes, pending.result)
            } else {
                pending.result.error(
                    "USB_PERMISSION",
                    "Allow Eazy POS to access the USB printer, then try again.",
                    null,
                )
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        rearDisplay = RearDisplayController(this, flutterEngine.dartExecutor.binaryMessenger)
        registerUsbPermissionReceiver()
        if (Build.MANUFACTURER.equals("SUNMI", ignoreCase = true)) {
            sunmiBound = runCatching {
                InnerPrinterManager.getInstance().bindService(this, sunmiCallback)
            }.getOrDefault(false)
        }
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        registerCheckoutStorage(messenger, filesDir)
        val diagnostics = getSharedPreferences("print_timings", MODE_PRIVATE)
        MethodChannel(messenger, "com.eazy.pos/print_diagnostics",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "append" -> {
                    val previous = diagnostics.getString("recent", "").orEmpty()
                    val text = (call.arguments as String).take(1500) + "\n" + previous
                    diagnostics.edit().putString("recent", text.lines().take(40).joinToString("\n")).apply()
                    result.success(null)
                }
                "read" -> result.success(diagnostics.getString("recent", "").orEmpty())
                "model" -> result.success(Build.MANUFACTURER + " " + Build.MODEL)
                "clear" -> {
                    diagnostics.edit().remove("recent").apply()
                    result.success(null)
                }
                "share" -> runOnUiThread {
                    try {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, call.arguments as String)
                        }
                        startActivity(Intent.createChooser(send, "Print diagnostics"))
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("SHARE_FAILED", "Unable to share", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            messenger,
            "com.eazy.pos/sunmi_raster",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            if (call.method != "encode") {
                result.notImplemented()
            } else {
                try {
                    result.success(SunmiRasterEncoder.encode(
                        requireNotNull(call.argument<ByteArray>("pixels")),
                        requireNotNull(call.argument<Int>("width")),
                        requireNotNull(call.argument<Int>("height")),
                        requireNotNull(call.argument<Int>("targetWidth")),
                    ))
                } catch (error: Exception) {
                    result.error("SUNMI_RASTER", "Unable to encode the receipt.", null)
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "eazy_pos/sign_in_recovery")
            .setMethodCallHandler { call, result ->
                if (call.method == "rebuildSecureStorage") {
                    rebuildSignInStorage(result)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listPairedPrinters" -> listPairedPrinters(result)
                    "rescanDirectPrinters" -> listPairedPrinters(result, requestBluetoothPermission = false)
                    "usbDiscoveryStatus" -> {
                        val manager = getSystemService(Context.USB_SERVICE) as UsbManager
                        val devices = manager.deviceList.values
                        result.success(when {
                            !packageManager.hasSystemFeature(PackageManager.FEATURE_USB_HOST) -> "unsupported"
                            devices.isEmpty() -> "empty"
                            devices.any { printerEndpoint(it) != null } -> "connected"
                            else -> "no_endpoint"
                        })
                    }
                    "usbPrinterConnected" -> {
                        val address = call.argument<String>("address").orEmpty()
                        result.success(findUsbPrinter(address, usbPrinterDevices()) != null)
                    }
                    "hasSunmiPrinter" -> result.success(sunmiPrinter != null)
                    "openSunmiDrawer" -> openSunmiDrawer(result)
                    "printBytes" -> printBytes(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun rebuildSignInStorage(result: MethodChannel.Result) {
        Thread {
            val recovery = runCatching {
                val keyStore = java.security.KeyStore.getInstance("AndroidKeyStore")
                keyStore.load(null)
                for (suffix in listOf("FlutterSecureStoragePluginKey", "FlutterSecureStoragePluginKeyOAEP")) {
                    val alias = "$packageName.$suffix"
                    if (keyStore.containsAlias(alias)) keyStore.deleteEntry(alias)
                }
                // Only the secure storage plugin's files. The offline sales
                // queue lives in Flutter's separate SharedPreferences file.
                for (name in listOf("FlutterSecureStorage", "FlutterSecureKeyStorage")) {
                    check(getSharedPreferences(name, MODE_PRIVATE).edit().clear().commit())
                }
            }
            runOnUiThread {
                if (recovery.isSuccess) {
                    result.success(null)
                } else {
                    result.error("SIGN_IN_STORAGE_REBUILD_FAILED", null, null)
                }
            }
        }.start()
    }

    private fun hasConnectPermission(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED

    private fun listPairedPrinters(
        result: MethodChannel.Result,
        requestBluetoothPermission: Boolean = true,
    ) {
        val usb = usbPrinterDevices().map { device ->
            mapOf(
                "transport" to "usb",
                "name" to usbPrinterName(device),
                // Android's deviceId changes after reconnect. Keep the hardware IDs.
                "address" to usbPrinterAddress(device),
            )
        }
        if (!hasConnectPermission()) {
            if (usb.isNotEmpty() || !requestBluetoothPermission || pendingListResult != null) {
                result.success(usb)
                return
            }
            pendingListResult = result
            requestPermissions(arrayOf(Manifest.permission.BLUETOOTH_CONNECT), connectPermissionRequest)
            return
        }
        try {
            val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
            if (adapter == null || !adapter.isEnabled) {
                result.success(usb)
                return
            }
            val bluetooth = adapter.bondedDevices
                .filter { it.bluetoothClass?.majorDeviceClass != BluetoothClass.Device.Major.AUDIO_VIDEO }
                .map { device ->
                    mapOf(
                        "transport" to "bluetooth",
                        "name" to (device.name ?: "Bluetooth printer"),
                        "address" to device.address,
                    )
                }
            result.success(usb + bluetooth)
        } catch (error: SecurityException) {
            result.success(usb)
        }
    }

    private fun openSunmiDrawer(result: MethodChannel.Result) {
        val service = sunmiPrinter
        if (service == null) {
            result.success(false)
            return
        }
        Thread {
            try {
                // Never insert a drawer request between a raster job and its cut.
                synchronized(sunmiJobLock) { service.openDrawer(null) }
                runOnUiThread { result.success(true) }
            } catch (error: Exception) {
                runOnUiThread { result.success(false) }
            }
        }.start()
    }

    private fun printSunmiTransaction(
        service: SunmiPrinterService,
        bytes: ByteArray,
        mark: (String) -> Unit,
    ) {
        val confirmation = SunmiPrintConfirmation()
        val callback = object : InnerResultCallback() {
            // A successful command only means the service accepted it.
            override fun onRunResult(success: Boolean) {
                mark("command callback accepted=$success")
                if (!success) confirmation.finish(false)
            }

            override fun onReturnString(value: String?) = Unit

            override fun onRaiseException(code: Int, message: String?) {
                mark("exception callback code=$code")
                confirmation.finish(false)
            }

            override fun onPrintResult(code: Int, message: String?) {
                mark("print result callback code=$code")
                confirmation.finish(code == 0)
            }
        }
        mark("enter buffer called")
        service.enterPrinterBuffer(true)
        mark("enter buffer returned")
        try {
            mark("send RAW called")
            service.sendRAWData(bytes, callback)
            mark("send RAW returned")
        } catch (error: Exception) {
            // Discard only an uncommitted buffer. Never repeat an uncertain commit.
            runCatching { service.exitPrinterBuffer(false) }
            throw error
        }
        mark("commit buffer called")
        service.exitPrinterBufferWithCallback(true, callback)
        mark("commit buffer returned; awaiting print result")
        confirmation.await()
        mark("print confirmed")
    }

    private fun printBytes(call: MethodCall, result: MethodChannel.Result) {
        val transport = call.argument<String>("transport") ?: "bluetooth"
        if (transport == "sunmi") {
            val service = sunmiPrinter
            val bytes = call.argument<ByteArray>("bytes")
            if (service == null || bytes == null || bytes.isEmpty()) {
                result.error("SUNMI_UNAVAILABLE", "The SUNMI printer is unavailable.", null)
                return
            }
            Thread {
                val started = android.os.SystemClock.elapsedRealtime()
                val job = java.util.UUID.randomUUID().toString().take(8)
                val events = mutableListOf<String>()
                fun mark(stage: String) {
                    val entry = "${android.os.SystemClock.elapsedRealtime() - started}ms $stage"
                    synchronized(events) { if (events.size < 48) events.add(entry) }
                    android.util.Log.i("EazyPOS-SUNMI", "$job $entry")
                }
                fun trace() = synchronized(events) { events.toList() }
                try {
                    mark("waiting for printer lock; bytes=${bytes.size}")
                    synchronized(sunmiJobLock) {
                        mark("printer lock acquired")
                        submitWhenReady(status = {
                            mark("read printer state called")
                            val state = try {
                                service.updatePrinterState()
                            } catch (_: AbstractMethodError) {
                                0
                            } catch (_: UnsupportedOperationException) {
                                0
                            }
                            mark("printer state=$state")
                            state
                        }) { printSunmiTransaction(service, bytes, ::mark) }
                        // Model strings vary by firmware. Submit one cut after
                        // the feed, before another job can enter this lock.
                        try {
                            mark("cut called")
                            service.cutPaper(null)
                            mark("cut returned")
                        } catch (error: Exception) {
                            // A missing cutter must never cause a job reprint.
                            android.util.Log.w("EazyPOS", "Cut unavailable on ${Build.MODEL}", error)
                        }
                    }
                    runOnUiThread {
                        if (call.argument<Boolean>("returnSunmiTrace") == true) {
                            result.success(mapOf("printed" to true, "trace" to trace()))
                        } else {
                            result.success(true)
                        }
                    }
                } catch (error: Exception) {
                    val code = if (error is SunmiNotReady) "SUNMI_STATE_${error.status}" else "SUNMI_PRINT"
                    val message = if (error is SunmiNotReady) error.message else
                        "SUNMI did not confirm printing. Check the paper before reprinting."
                    mark("job failed: ${error.javaClass.simpleName}")
                    runOnUiThread { result.error(code, message, trace()) }
                }
            }.start()
            return
        }
        if (transport == "usb") {
            printUsb(call, result)
            return
        }
        if (!hasConnectPermission()) {
            result.error("BLUETOOTH_PERMISSION", "Allow Nearby devices for Eazy POS in Android Settings.", null)
            return
        }
        val address = call.argument<String>("address")
        val bytes = call.argument<ByteArray>("bytes")
        if (address.isNullOrBlank() || bytes == null || bytes.isEmpty()) {
            result.error("INVALID_PRINT_JOB", "Printer address or receipt data is missing.", null)
            return
        }
        Thread {
            var socket: BluetoothSocket? = null
            try {
                val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
                    ?: throw IllegalStateException("Bluetooth is not available on this tablet.")
                if (!adapter.isEnabled) throw IllegalStateException("Turn on Bluetooth on this tablet.")
                val device = adapter.bondedDevices.firstOrNull { it.address == address }
                    ?: throw IllegalStateException("Printer is not paired. Pair it in Android Bluetooth settings first.")
                val secureSocket = device.createRfcommSocketToServiceRecord(serialPortUuid)
                try {
                    secureSocket.connect()
                    socket = secureSocket
                } catch (_: Exception) {
                    try { secureSocket.close() } catch (_: Exception) { }
                    val insecureSocket = device.createInsecureRfcommSocketToServiceRecord(serialPortUuid)
                    insecureSocket.connect()
                    socket = insecureSocket
                }
                val connectedSocket = socket ?: throw IllegalStateException("Could not connect to the printer.")
                connectedSocket.outputStream.use { output ->
                    var offset = 0
                    while (offset < bytes.size) {
                        val count = minOf(4096, bytes.size - offset)
                        output.write(bytes, offset, count)
                        output.flush()
                        offset += count
                    }
                }
                runOnUiThread { result.success(true) }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error("BLUETOOTH_PRINT_FAILED", error.message ?: "Could not print over Bluetooth.", null)
                }
            } finally {
                try { socket?.close() } catch (_: Exception) { }
            }
        }.start()
    }

    private fun findUsbPrinter(address: String, printers: List<UsbDevice>): UsbDevice? {
        val legacyId = address.toIntOrNull()
        // Only legacy routes used temporary Android device IDs.
        if (legacyId != null) return printers.firstOrNull { it.deviceId == legacyId }
            ?: printers.singleOrNull()
        return printers.firstOrNull { usbPrinterAddress(it) == address }
    }

    private fun printUsb(call: MethodCall, result: MethodChannel.Result, attempt: Int = 0) {
        val address = call.argument<String>("address")
        val bytes = call.argument<ByteArray>("bytes")
        if (address.isNullOrBlank() || bytes == null || bytes.isEmpty()) {
            result.error("INVALID_PRINT_JOB", "USB printer or receipt data is missing.", null)
            return
        }
        val manager = getSystemService(Context.USB_SERVICE) as UsbManager
        val printers = usbPrinterDevices()
        val device = findUsbPrinter(address, printers)
        if (device == null) {
            // Android may briefly lose the USB device during re-enumeration.
            // Only repeat discovery, never permission requests or a transfer.
            if (attempt < 10) {
                android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                    if (isFinishing || isDestroyed) {
                        result.error("USB_CANCELLED", "Printer discovery cancelled.", null)
                    } else {
                        printUsb(call, result, attempt + 1)
                    }
                }, 500L)
                return
            }
            result.error(
                "USB_PRINTER_NOT_FOUND",
                if (printers.isEmpty()) "No USB printer detected. Check power, cable and USB host adapter, then scan again."
                else "The selected USB printer was not found. Scan again and check the printer pairing.",
                null,
            )
            return
        }
        if (manager.hasPermission(device)) {
            writeUsb(device, bytes, result)
            return
        }
        if (pendingUsbPrint != null) {
            result.error("USB_PRINT_BUSY", "Another USB printer permission request is active.", null)
            return
        }
        pendingUsbPrint = PendingUsbPrint(device.deviceId, bytes, result)
        val permissionIntent = PendingIntent.getBroadcast(
            this,
            device.deviceId,
            Intent(usbPermissionAction).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
        )
        manager.requestPermission(device, permissionIntent)
    }

    private companion object {
        val usbWriter = java.util.concurrent.Executors.newSingleThreadExecutor()
    }

    private fun writeUsb(device: UsbDevice, bytes: ByteArray, result: MethodChannel.Result) {
        usbWriter.execute {
            val manager = getSystemService(Context.USB_SERVICE) as UsbManager
            val target = printerEndpoint(device)
            if (target == null) {
                runOnUiThread {
                    result.error("USB_PRINTER_NOT_FOUND", "No writable USB printer endpoint was found.", null)
                }
                return@execute
            }
            val (usbInterface, endpoint) = target
            val connection = runCatching { manager.openDevice(device) }.getOrNull()
            if (connection == null) {
                runOnUiThread {
                    result.error("USB_OPEN_FAILED", "Could not open the USB printer.", null)
                }
                return@execute
            }
            try {
                if (!connection.claimInterface(usbInterface, true)) {
                    throw IllegalStateException("Could not claim the USB printer interface.")
                }
                writeUsbTicket(bytes.size, endpoint.maxPacketSize) { offset, count ->
                    connection.bulkTransfer(endpoint, bytes, offset, count, 5000)
                }
                runOnUiThread { result.success(true) }
            } catch (error: Exception) {
                runOnUiThread {
                    result.error(
                        "USB_PRINT_FAILED",
                        error.message ?: "Could not print over USB.",
                        null,
                    )
                }
            } finally {
                try { connection.releaseInterface(usbInterface) } catch (_: Exception) { }
                connection.close()
            }
        }
    }

    private fun usbPrinterDevices(): List<UsbDevice> {
        val manager = getSystemService(Context.USB_SERVICE) as UsbManager
        return manager.deviceList.values.filter { printerEndpoint(it) != null }
    }

    private fun printerEndpoint(device: UsbDevice): Pair<UsbInterface, UsbEndpoint>? {
        var fallback: Pair<UsbInterface, UsbEndpoint>? = null
        for (interfaceIndex in 0 until device.interfaceCount) {
            val usbInterface = device.getInterface(interfaceIndex)
            for (endpointIndex in 0 until usbInterface.endpointCount) {
                val endpoint = usbInterface.getEndpoint(endpointIndex)
                if (endpoint.direction != UsbConstants.USB_DIR_OUT ||
                    endpoint.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
                val candidate = usbInterface to endpoint
                if (usbInterface.interfaceClass == UsbConstants.USB_CLASS_PRINTER) return candidate
                fallback ?: run { fallback = candidate }
            }
        }
        return fallback
    }

    private fun usbPrinterName(device: UsbDevice): String {
        val product = try { device.productName } catch (_: SecurityException) { null }
        val manufacturer = try { device.manufacturerName } catch (_: SecurityException) { null }
        return listOfNotNull(manufacturer, product)
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
            .joinToString(" ")
            .ifEmpty { "USB thermal printer" }
    }

    private fun usbPrinterAddress(device: UsbDevice): String =
        "${device.vendorId}:${device.productId}"

    @Suppress("DEPRECATION")
    private fun usbDeviceFrom(intent: Intent): UsbDevice? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
        } else {
            intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
        }

    private fun registerUsbPermissionReceiver() {
        if (usbReceiverRegistered) return
        val filter = IntentFilter(usbPermissionAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(usbPermissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(usbPermissionReceiver, filter)
        }
        usbReceiverRegistered = true
    }

    override fun onStart() {
        super.onStart()
        rearDisplay?.start()
    }

    override fun onStop() {
        rearDisplay?.stop()
        super.onStop()
    }

    override fun onDestroy() {
        rearDisplay?.dispose()
        rearDisplay = null
        if (sunmiBound) {
            runCatching { InnerPrinterManager.getInstance().unBindService(this, sunmiCallback) }
        }
        if (usbReceiverRegistered) {
            unregisterReceiver(usbPermissionReceiver)
            usbReceiverRegistered = false
        }
        pendingUsbPrint?.result?.error("USB_PRINT_CANCELLED", "USB print was cancelled.", null)
        pendingUsbPrint = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != connectPermissionRequest) return
        val result = pendingListResult ?: return
        pendingListResult = null
        listPairedPrinters(result, requestBluetoothPermission = false)
    }
}
