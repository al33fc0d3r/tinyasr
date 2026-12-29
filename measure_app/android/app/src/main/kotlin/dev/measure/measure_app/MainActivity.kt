package dev.measure.measure_app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "dev.measure.app/platform"
        private const val EVENTS_CHANNEL = "dev.measure.app/events"
        private const val REQ_PERMISSIONS = 2001
        private const val REQ_PICK_AUDIO = 2002
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val recorder by lazy { WavRecorder(applicationContext) }
    private val decoder by lazy { AudioDecoder(applicationContext) }
    private val player = WavRangePlayer()

    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null
    @Volatile private var isForeground = true

    override fun onResume() {
        super.onResume()
        isForeground = true
    }

    override fun onPause() {
        isForeground = false
        super.onPause()
    }

    override fun onDestroy() {
        player.stop()
        try {
            recorder.stop()
        } catch (_: Throwable) {
        }
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ProcessingForegroundService.ensureChannels(applicationContext)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENTS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result -> handleCall(call, result) }
    }

    private fun emitEvent(event: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(event)
        }
    }

    private fun handleCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "requestPermissions" -> handleRequestPermissions(result)
                "getDeviceInfo" -> result.success(DeviceTelemetry.getDeviceInfo(applicationContext))
                "getRuntimeTelemetry" -> result.success(DeviceTelemetry.getRuntimeTelemetry(applicationContext))
                "startRecording" -> {
                    val outputPath = call.argument<String>("outputPath")
                        ?: return result.error("ARG", "outputPath required", null)
                    val source = call.argument<String>("source") ?: "UNPROCESSED"
                    val stereo = call.argument<Boolean>("stereo") ?: true
                    ioExecutor.execute {
                        try {
                            val info = recorder.start(outputPath, source, stereo)
                            mainHandler.post { result.success(info) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("REC_START", t.message ?: "startRecording failed", t.stackTraceToString())
                            }
                        }
                    }
                }
                "stopRecording" -> {
                    ioExecutor.execute {
                        try {
                            val info = recorder.stop()
                            mainHandler.post { result.success(info) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("REC_STOP", t.message ?: "stopRecording failed", t.stackTraceToString())
                            }
                        }
                    }
                }
                "getRecordingDuration" -> result.success(recorder.currentDurationSec)
                "probeStereoSources" -> {
                    val durationMs = call.argument<Int>("durationMs") ?: 1500
                    ioExecutor.execute {
                        try {
                            val list = recorder.probeStereoSources(durationMs)
                            mainHandler.post { result.success(list) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error(
                                    "STEREO_PROBE",
                                    t.message ?: "probeStereoSources failed",
                                    t.stackTraceToString()
                                )
                            }
                        }
                    }
                }
                "pickAudioFile" -> handlePickAudio(result)
                "decodeAudioToWav" -> {
                    val uriOrPath = call.argument<String>("uriOrPath")
                        ?: return result.error("ARG", "uriOrPath required", null)
                    val outputPath = call.argument<String>("outputPath")
                        ?: return result.error("ARG", "outputPath required", null)
                    ioExecutor.execute {
                        try {
                            val info = decoder.decodeToMono16kWav(uriOrPath, outputPath) { prog ->
                                emitEvent(mapOf("type" to "decode_progress", "progress" to prog))
                            }
                            mainHandler.post { result.success(info) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("DECODE", t.message ?: "decodeAudioToWav failed", t.stackTraceToString())
                            }
                        }
                    }
                }
                "playWavRange" -> {
                    val path = call.argument<String>("path")
                        ?: return result.error("ARG", "path required", null)
                    val startSec = call.argument<Double>("startSec") ?: 0.0
                    val endSec = call.argument<Double>("endSec") ?: startSec
                    val playId = call.argument<String>("playId") ?: ""
                    player.playRange(path, startSec, endSec, playId) { finishedId, completed, error ->
                        emitEvent(
                            mapOf(
                                "type" to "playback_finished",
                                "playId" to finishedId,
                                "completed" to completed,
                                "error" to error,
                            )
                        )
                    }
                    result.success(true)
                }
                "stopPlayback" -> {
                    player.stop()
                    result.success(true)
                }
                "startForegroundService" -> {
                    val mode = call.argument<String>("mode") ?: "process"
                    val title = call.argument<String>("title") ?: "ASR Measure"
                    val text = call.argument<String>("text") ?: "Working..."
                    val intent = Intent(this, ProcessingForegroundService::class.java).apply {
                        action = ProcessingForegroundService.ACTION_START
                        putExtra(ProcessingForegroundService.EXTRA_MODE, mode)
                        putExtra(ProcessingForegroundService.EXTRA_TITLE, title)
                        putExtra(ProcessingForegroundService.EXTRA_TEXT, text)
                    }
                    ContextCompat.startForegroundService(this, intent)
                    result.success(true)
                }
                "updateForegroundService" -> {
                    val title = call.argument<String>("title") ?: "ASR Measure"
                    val text = call.argument<String>("text") ?: "Processing..."
                    val intent = Intent(this, ProcessingForegroundService::class.java).apply {
                        action = ProcessingForegroundService.ACTION_UPDATE
                        putExtra(ProcessingForegroundService.EXTRA_TITLE, title)
                        putExtra(ProcessingForegroundService.EXTRA_TEXT, text)
                    }
                    startService(intent)
                    result.success(true)
                }
                "stopForegroundService" -> {
                    val intent = Intent(this, ProcessingForegroundService::class.java).apply {
                        action = ProcessingForegroundService.ACTION_STOP
                    }
                    startService(intent)
                    result.success(true)
                }
                "notifyComplete" -> {
                    val title = call.argument<String>("title") ?: "Processing complete"
                    val text = call.argument<String>("text") ?: "Tap to view results."
                    val onlyIfBackground = call.argument<Boolean>("onlyIfBackground") ?: true
                    if (!onlyIfBackground || !isForeground) {
                        ProcessingForegroundService.postCompleteNotification(applicationContext, title, text)
                    }
                    result.success(true)
                }
                "dumpLogcat" -> {
                    val outputPath = call.argument<String>("outputPath")
                        ?: return result.error("ARG", "outputPath required", null)
                    ioExecutor.execute {
                        try {
                            val info = DeviceTelemetry.dumpLogcat(outputPath)
                            mainHandler.post { result.success(info) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("LOGCAT", t.message ?: "dumpLogcat failed", t.stackTraceToString())
                            }
                        }
                    }
                }
                "shareFile" -> {
                    val path = call.argument<String>("path")
                        ?: return result.error("ARG", "path required", null)
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    val title = call.argument<String>("title") ?: "Share"
                    handleShareFile(path, mimeType, title, result)
                }
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val title = call.argument<String>("title") ?: "Share transcript"
                    val sendIntent = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, text)
                    }
                    startActivity(Intent.createChooser(sendIntent, title))
                    result.success(true)
                }
                "isAppInForeground" -> result.success(isForeground)
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            result.error("PLATFORM_ERROR", t.message ?: t.javaClass.simpleName, t.stackTraceToString())
        }
    }

    private fun handleRequestPermissions(result: MethodChannel.Result) {
        val needed = mutableListOf<String>()
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.RECORD_AUDIO)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                needed.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        if (needed.isEmpty()) {
            result.success(mapOf("recordAudio" to true, "notifications" to true))
            return
        }
        pendingPermResult = result
        ActivityCompat.requestPermissions(this, needed.toTypedArray(), REQ_PERMISSIONS)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_PERMISSIONS) {
            val res = pendingPermResult
            pendingPermResult = null
            if (res != null) {
                val micGranted = ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.RECORD_AUDIO
                ) == PackageManager.PERMISSION_GRANTED
                val notifGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.POST_NOTIFICATIONS
                    ) == PackageManager.PERMISSION_GRANTED
                } else {
                    true
                }
                res.success(mapOf("recordAudio" to micGranted, "notifications" to notifGranted))
            }
        }
    }

    private fun handlePickAudio(result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            result.error("BUSY", "File picker already open", null)
            return
        }
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("audio/*", "application/ogg", "video/mp4", "application/octet-stream")
            )
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivityForResult(intent, REQ_PICK_AUDIO)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_PICK_AUDIO) {
            val res = pendingPickResult
            pendingPickResult = null
            if (res == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                res.success(null)
                return
            }
            val uri: Uri = data.data!!
            var name = uri.lastPathSegment ?: "imported_audio"
            var size = 0L
            try {
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val nameIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        val sizeIdx = c.getColumnIndex(OpenableColumns.SIZE)
                        if (nameIdx >= 0 && !c.isNull(nameIdx)) name = c.getString(nameIdx)
                        if (sizeIdx >= 0 && !c.isNull(sizeIdx)) size = c.getLong(sizeIdx)
                    }
                }
            } catch (_: Throwable) {
            }
            res.success(
                mapOf(
                    "uri" to uri.toString(),
                    "displayName" to name,
                    "sizeBytes" to size,
                )
            )
        }
    }

    private fun handleShareFile(path: String, mimeType: String, title: String, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.exists()) {
            result.error("NOT_FOUND", "File does not exist: $path", null)
            return
        }
        val uri = FileProvider.getUriForFile(this, "${applicationContext.packageName}.fileprovider", file)
        val sendIntent = Intent(Intent.ACTION_SEND).apply {
            type = mimeType
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(sendIntent, title))
        result.success(true)
    }
}
