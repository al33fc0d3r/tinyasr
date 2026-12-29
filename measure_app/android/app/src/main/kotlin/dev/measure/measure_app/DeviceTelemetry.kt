package dev.measure.measure_app

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.Process
import java.io.File
import java.io.FileOutputStream

object DeviceTelemetry {
    fun getDeviceInfo(context: Context): Map<String, Any?> {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memInfo = ActivityManager.MemoryInfo()
        am.getMemoryInfo(memInfo)

        val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val unprocessedProp = audioManager.getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED)
        val unprocessedSupported = unprocessedProp.equals("true", ignoreCase = true)

        val cores = Runtime.getRuntime().availableProcessors()
        val coreList = mutableListOf<Map<String, Any?>>()
        for (i in 0 until 64) {
            val capFile = File("/sys/devices/system/cpu/cpu$i/cpu_capacity")
            val freqFile = File("/sys/devices/system/cpu/cpu$i/cpufreq/cpuinfo_max_freq")
            val onlineFile = File("/sys/devices/system/cpu/cpu$i/online")
            if (!capFile.exists() && !freqFile.exists() && !onlineFile.exists()) {
                if (i >= cores) break
                continue
            }
            val cap = readLongFile(capFile)
            val maxFreqKhz = readLongFile(freqFile)
            coreList.add(
                mapOf(
                    "index" to i,
                    "capacity" to cap,
                    "maxFreqKhz" to maxFreqKhz
                )
            )
        }

        val socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Build.SOC_MODEL
        } else {
            null
        }
        val socManufacturer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            Build.SOC_MANUFACTURER
        } else {
            null
        }

        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "brand" to Build.BRAND,
            "device" to Build.DEVICE,
            "hardware" to Build.HARDWARE,
            "socManufacturer" to socManufacturer,
            "socModel" to socModel,
            "androidVersion" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "supportedAbis" to Build.SUPPORTED_ABIS.toList(),
            "cpuCoreCount" to cores,
            "cpuCores" to coreList,
            "totalRamBytes" to memInfo.totalMem,
            "availRamBytes" to memInfo.availMem,
            "unprocessedSupported" to unprocessedSupported,
            "pid" to Process.myPid(),
        )
    }

    fun getRuntimeTelemetry(context: Context): Map<String, Any?> {
        var vmRssKb: Long? = null
        var vmHwmKb: Long? = null
        var vmSizeKb: Long? = null
        var threads: Int? = null
        try {
            File("/proc/self/status").forEachLine { line ->
                when {
                    line.startsWith("VmRSS:") -> vmRssKb = parseProcKb(line)
                    line.startsWith("VmHWM:") -> vmHwmKb = parseProcKb(line)
                    line.startsWith("VmSize:") -> vmSizeKb = parseProcKb(line)
                    line.startsWith("Threads:") -> threads = line.substringAfter(':').trim().toIntOrNull()
                }
            }
        } catch (_: Throwable) {
        }

        val bm = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
        var batteryPct: Int? = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 }
        var isCharging: Boolean? = null
        var batteryTempC: Double? = null
        try {
            val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            if (intent != null) {
                if (batteryPct == null) {
                    val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                    val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                    if (level >= 0 && scale > 0) {
                        batteryPct = (level * 100) / scale
                    }
                }
                val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
                val tempTenths = intent.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
                if (tempTenths != Int.MIN_VALUE) {
                    batteryTempC = tempTenths / 10.0
                }
            }
        } catch (_: Throwable) {
        }

        var thermalStatusCode: Int? = null
        var thermalStatusName: String? = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
                val code = pm.currentThermalStatus
                thermalStatusCode = code
                thermalStatusName = when (code) {
                    PowerManager.THERMAL_STATUS_NONE -> "NONE"
                    PowerManager.THERMAL_STATUS_LIGHT -> "LIGHT"
                    PowerManager.THERMAL_STATUS_MODERATE -> "MODERATE"
                    PowerManager.THERMAL_STATUS_SEVERE -> "SEVERE"
                    PowerManager.THERMAL_STATUS_CRITICAL -> "CRITICAL"
                    PowerManager.THERMAL_STATUS_EMERGENCY -> "EMERGENCY"
                    PowerManager.THERMAL_STATUS_SHUTDOWN -> "SHUTDOWN"
                    else -> "UNKNOWN_$code"
                }
            } catch (_: Throwable) {
            }
        }

        return mapOf(
            "vmRssKb" to vmRssKb,
            "vmHwmKb" to vmHwmKb,
            "vmSizeKb" to vmSizeKb,
            "threads" to threads,
            "batteryPct" to batteryPct,
            "isCharging" to isCharging,
            "batteryTempC" to batteryTempC,
            "thermalStatusCode" to thermalStatusCode,
            "thermalStatusName" to thermalStatusName,
        )
    }

    fun dumpLogcat(outputPath: String): Map<String, Any?> {
        val pid = Process.myPid()
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        val cmd = listOf("logcat", "-d", "-v", "threadtime", "--pid=$pid")
        val process = ProcessBuilder(cmd).redirectErrorStream(true).start()
        var bytesWritten = 0L
        FileOutputStream(outFile).use { fos ->
            process.inputStream.use { input ->
                val buf = ByteArray(8192)
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    fos.write(buf, 0, n)
                    bytesWritten += n
                }
            }
        }
        val exitCode = process.waitFor()
        return mapOf(
            "path" to outFile.absolutePath,
            "pid" to pid,
            "exitCode" to exitCode,
            "bytes" to bytesWritten,
        )
    }

    private fun readLongFile(file: File): Long? {
        return try {
            if (!file.exists()) null else file.readText().trim().toLongOrNull()
        } catch (_: Throwable) {
            null
        }
    }

    private fun parseProcKb(line: String): Long? {
        val parts = line.trim().split(Regex("\\s+"))
        return if (parts.size >= 2) parts[1].toLongOrNull() else null
    }
}
