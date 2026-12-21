package com.dorkforce.powwot

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream

class MainActivity : FlutterActivity() {
    private var pendingTonePick: MethodChannel.Result? = null
    private var pendingFile: MethodChannel.Result? = null
    private var pendingExportText: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Powwot.ensureChannels(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "powwot/app").setMethodCallHandler { call, result ->
            when (call.method) {
                "startMonitoring" -> { MonitorService.send(this, MonitorService.ACTION_START); result.success(null) }
                "stopMonitoring" -> { MonitorService.send(this, MonitorService.ACTION_STOP); result.success(null) }
                "pollNow" -> { MonitorService.send(this, MonitorService.ACTION_POLL_NOW); result.success(null) }
                "reloadConfig" -> { MonitorService.send(this, MonitorService.ACTION_RELOAD); result.success(null) }
                "isMonitoring" -> result.success(MonitorService.isMonitoringEnabled(this))
                "isAlarmActive" -> result.success(MonitorService.isAlarmActive)
                "dismissAlarm" -> { MonitorService.send(this, MonitorService.ACTION_DISMISS); result.success(null) }
                "testAlarm" -> {
                    MonitorService.send(this, MonitorService.ACTION_TEST_ALARM) {
                        putExtra(MonitorService.EXTRA_TONE, call.argument<String>("toneUri"))
                        putExtra(MonitorService.EXTRA_RAMP, call.argument<Int>("rampSeconds") ?: RampMath.DEFAULT_RAMP_SECONDS)
                        putExtra(MonitorService.EXTRA_MAX_STREAM, call.argument<Boolean>("maxStream") ?: true)
                    }
                    result.success(null)
                }
                "setKeepCpuAwake" -> {
                    Powwot.prefs(this).edit()
                        .putBoolean(Powwot.PREF_KEEP_CPU_AWAKE, call.argument<Boolean>("value") ?: true).apply()
                    result.success(null)
                }
                "permissionStatus" -> result.success(Powwot.permissionStatus(this))
                "requestNotifications" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 42)
                    } else {
                        startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                    }
                    result.success(null)
                }
                "openDndAccess" -> {
                    startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)); result.success(null)
                }
                "requestBatteryExemption" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            Uri.parse("package:$packageName")))
                    } catch (_: Exception) {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    }
                    result.success(null)
                }
                "openFullScreenIntentSettings" -> {
                    if (Build.VERSION.SDK_INT >= 34) {
                        try {
                            startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                                Uri.parse("package:$packageName")))
                        } catch (_: Exception) {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName")))
                        }
                    }
                    result.success(null)
                }
                "pickAlarmTone" -> {
                    pendingTonePick?.success(null)
                    cancelPendingFile()
                    pendingTonePick = result
                    val current = call.argument<String>("current")
                    val i = Intent(RingtoneManager.ACTION_RINGTONE_PICKER)
                        .putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, RingtoneManager.TYPE_ALARM)
                        .putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, false)
                        .putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                        .putExtra(RingtoneManager.EXTRA_RINGTONE_TITLE, "powwot alarm tone")
                    if (!current.isNullOrBlank()) {
                        i.putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, Uri.parse(current))
                    }
                    @Suppress("DEPRECATION")
                    startActivityForResult(i, REQ_TONE)
                }
                "saveSettingsDocument" -> startSaveSettings(call.argument<String>("name"), call.argument<String>("contents"), result)
                "openSettingsDocument" -> startOpenSettings(result)
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_TONE -> finishTonePick(resultCode, data)
            REQ_EXPORT -> finishExport(resultCode, data)
            REQ_IMPORT -> finishImport(resultCode, data)
        }
    }

    private fun finishTonePick(resultCode: Int, data: Intent?) {
        val r = pendingTonePick ?: return
        pendingTonePick = null
        if (resultCode != RESULT_OK || data == null) { r.success(null); return }
        val uri: Uri? = if (Build.VERSION.SDK_INT >= 33)
            data.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI, Uri::class.java)
        else @Suppress("DEPRECATION") data.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
        if (uri == null) { r.success(null); return }
        val title = try { RingtoneManager.getRingtone(this, uri)?.getTitle(this) } catch (_: Exception) { null }
        r.success(mapOf("uri" to uri.toString(), "title" to (title ?: "System tone")))
    }

    /** Storage Access Framework "save as". No storage permission required. */
    private fun startSaveSettings(name: String?, contents: String?, result: MethodChannel.Result) {
        pendingTonePick?.success(null)
        pendingTonePick = null
        cancelPendingFile()
        if (contents == null) {
            result.error("bad_args", "Missing backup contents.", null)
            return
        }
        pendingFile = result
        pendingExportText = contents
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/json"
            putExtra(Intent.EXTRA_TITLE, if (name.isNullOrBlank()) "powwot-settings.json" else name)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_EXPORT)
        } catch (_: Exception) {
            pendingFile = null
            pendingExportText = null
            result.error("unavailable", "Could not open the file picker.", null)
        }
    }

    /** Storage Access Framework "open". No storage permission required. */
    private fun startOpenSettings(result: MethodChannel.Result) {
        pendingTonePick?.success(null)
        pendingTonePick = null
        cancelPendingFile()
        pendingFile = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("application/json", "text/json", "text/plain", "application/octet-stream"),
            )
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_IMPORT)
        } catch (_: Exception) {
            pendingFile = null
            result.error("unavailable", "Could not open the file picker.", null)
        }
    }

    private fun finishExport(resultCode: Int, data: Intent?) {
        val r = pendingFile ?: return
        val text = pendingExportText
        pendingFile = null
        pendingExportText = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null || text == null) {
            r.success(null)
            return
        }
        try {
            val stream = contentResolver.openOutputStream(uri)
            if (stream == null) {
                r.error("write_failed", "Could not save the backup.", null)
                return
            }
            stream.use { it.write(text.toByteArray(Charsets.UTF_8)) }
            val savedName = try {
                displayName(uri)
            } catch (_: Exception) {
                "powwot-settings.json"
            }
            r.success(savedName)
        } catch (_: Exception) {
            r.error("write_failed", "Could not save the backup.", null)
        }
    }

    private fun finishImport(resultCode: Int, data: Intent?) {
        val r = pendingFile ?: return
        pendingFile = null
        pendingExportText = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            r.success(null)
            return
        }
        try {
            val stream = contentResolver.openInputStream(uri)
            if (stream == null) {
                r.error("read_failed", "Could not read that file.", null)
                return
            }
            val text = stream.use { String(readLimited(it, MAX_SETTINGS_BYTES), Charsets.UTF_8) }
            r.success(text)
        } catch (_: SettingsFileTooLargeException) {
            r.error("too_large", "That file is too large to be a Powwot settings backup.", null)
        } catch (_: Exception) {
            r.error("read_failed", "Could not read that file.", null)
        }
    }

    private fun cancelPendingFile() {
        pendingFile?.success(null)
        pendingFile = null
        pendingExportText = null
    }

    private fun displayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val name = cursor.getString(0)
                if (!name.isNullOrBlank()) return name
            }
        }
        return "powwot-settings.json"
    }

    private fun readLimited(input: InputStream, max: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        var total = 0
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            total += n
            if (total > max) throw SettingsFileTooLargeException()
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }

    private class SettingsFileTooLargeException : Exception()

    companion object {
        private const val REQ_TONE = 7001
        private const val REQ_EXPORT = 7002
        private const val REQ_IMPORT = 7003
        private const val MAX_SETTINGS_BYTES = 1024 * 1024
    }
}
