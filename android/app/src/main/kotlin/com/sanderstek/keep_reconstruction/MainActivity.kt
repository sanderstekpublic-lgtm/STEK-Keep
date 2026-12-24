package com.sanderstek.keep_reconstruction

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import com.journeyapps.barcodescanner.ScanOptions
import android.Manifest.permission.ACCESS_COARSE_LOCATION
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StringCodec
import kotlin.math.round

class MainActivity : FlutterActivity() {
    private var syncChannel: MethodChannel? = null
    private val permissionRequest = 784
    private var locationReply: MethodChannel.Result? = null
    private var locationCancel: CancellationSignal? = null
    private val timer = Handler(Looper.getMainLooper())

    private val screenCommand = Regex("where|list|back|open [a-z0-9.-]{1,64}")
    private val labCommand = Regex("""lab [A-Za-z0-9 ./_+=-]+""")

    private val navigation = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (!isOrderedBroadcast || intent.`package` != packageName) return
            val request = intent.getStringExtra("request") ?: return
            val lab = packageName == "com.sanderstek.keep.flutter.lab" &&
                (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
            if (request.length > 32768 || !(screenCommand.matches(request) || lab && labCommand.matches(request))) {
                setResult(Activity.RESULT_OK, "ERROR Unsupported navigation request", null)
                return
            }
            val pending = goAsync()
            val messenger = flutterEngine?.dartExecutor?.binaryMessenger
            if (messenger == null) {
                pending.resultCode = 2
                pending.finish()
                return
            }
            val handler = Handler(mainLooper)
            var finished = false
            fun finish(code: Int, data: String?) {
                if (finished) return
                finished = true
                handler.removeCallbacksAndMessages(null)
                pending.setResult(code, data, null)
                pending.finish()
            }
            // Give Dart's five-second route timeout time to return its own error.
            handler.postDelayed({ finish(1, "Navigation acknowledgment timed out.") }, 8000)
            BasicMessageChannel(messenger, "keep/navigation", StringCodec.INSTANCE).send(request) { reply ->
                finish(if (reply == null) 2 else Activity.RESULT_OK, reply)
            }
        }
    }

    // Recents would otherwise keep a picture of the last room, also of text that
    // was deleted since on another device. Screenshots the owner takes still work.
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(false)
    }

    override fun onStart() {
        super.onStart()
        ContextCompat.registerReceiver(this, navigation, IntentFilter("$packageName.NAVIGATE"),
            android.Manifest.permission.DUMP, null, ContextCompat.RECEIVER_EXPORTED)
    }

    // Timeout, activity shutdown and the provider callback run on the main thread.
    // Take the pending reply first because cancelling the provider can call back.
    private fun finishLocation(coords: List<Double>? = null, error: String = "No current location. Choose a town or retry.") {
        val reply = locationReply ?: return
        locationReply = null
        locationCancel?.cancel()
        locationCancel = null
        timer.removeCallbacksAndMessages(null)
        if (coords == null) reply.error("location", error, null) else reply.success(coords)
    }

    private fun locate() {
        val manager = getSystemService(LOCATION_SERVICE) as LocationManager
        val provider = LocationManager.NETWORK_PROVIDER
        val signal = CancellationSignal()
        locationCancel = signal
        timer.postDelayed({ finishLocation(error = "Location timed out. Choose a town or retry.") }, 20_000)
        try {
            if (!manager.isProviderEnabled(provider)) {
                finishLocation(error = "Approximate location is unavailable. Choose a town.")
                return
            }
            LocationManagerCompat.getCurrentLocation(manager, provider, signal, ContextCompat.getMainExecutor(this)) { fix ->
                if (locationCancel === signal) {
                    // Only the rounded point crosses into Flutter and the forecast request.
                    finishLocation(fix?.let { listOf(round(it.latitude * 10) / 10, round(it.longitude * 10) / 10) })
                }
            }
        } catch (error: Exception) {
            finishLocation(error = error.localizedMessage ?: "Location unavailable.")
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == permissionRequest && locationReply != null) {
            if (results.firstOrNull() == PERMISSION_GRANTED) locate()
            else finishLocation(error = "Approximate location permission was declined. Choose a town.")
        }
    }

    // A permission sheet can pause the activity before a fix has started.
    // Once a provider request exists, leaving the foreground ends that request.
    override fun onStop() {
        unregisterReceiver(navigation)
        if (locationCancel != null) finishLocation(error = "The location lookup stopped because you left Keep. Choose a town or retry.")
        super.onStop()
    }

    override fun onDestroy() {
        finishLocation(error = "Location cancelled.")
        super.onDestroy()
    }

    private var scanReply: MethodChannel.Result? = null

    @Deprecated("The embedded scanner returns its result to this activity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 0x4b51) {
            val reply = scanReply
            scanReply = null
            reply?.success(if (resultCode == Activity.RESULT_OK) data?.getStringExtra("SCAN_RESULT") else null)
        }
    }

    override fun cleanUpFlutterEngine(engine: FlutterEngine) {
        KeepSyncJob.detach(syncChannel)
        syncChannel = null
        super.cleanUpFlutterEngine(engine)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        syncChannel = KeepSyncJob.attach(applicationContext, engine)
        val messenger = engine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "keep/pairing").setMethodCallHandler { call, result ->
            if (call.method != "scan") result.notImplemented()
            else if (scanReply != null) result.error("busy", "A scan is already open.", null)
            else {
                scanReply = result
                try {
                    val options = ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                        .setBeepEnabled(false).setBarcodeImageEnabled(false).setOrientationLocked(false)
                        .setPrompt("Scan the other device’s Keep pairing QR")
                    startActivityForResult(options.createScanIntent(this), 0x4b51)
                } catch (error: Exception) {
                    scanReply = null
                    result.error("camera", error.message ?: "Camera unavailable. Use a QR image or paste the code.", null)
                }
            }
        }
        // Hands a Keep release download to the phone's browser. Only an address
        // under Keep's own releases is accepted, whatever Dart sends.
        MethodChannel(messenger, "keep/updates").setMethodCallHandler { call, reply ->
            val link = call.arguments as? String
            if (call.method != "open") reply.notImplemented()
            else if (link == null || !link.startsWith("https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/")) {
                reply.error("link", "That is not a Keep release download.", null)
            } else try {
                startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(link)))
                reply.success(null)
            } catch (error: Exception) {
                reply.error("browser", "No app on this phone can open the download.", null)
            }
        }
        MethodChannel(messenger, "keep/weather").setMethodCallHandler { call, reply ->
            when {
                call.method != "locate" -> reply.notImplemented()
                locationReply != null -> reply.error("busy", "Location is already pending.", null)
                else -> {
                    locationReply = reply
                    if (checkSelfPermission(ACCESS_COARSE_LOCATION) == PERMISSION_GRANTED) locate()
                    else requestPermissions(arrayOf(ACCESS_COARSE_LOCATION), permissionRequest)
                }
            }
        }
    }
}
