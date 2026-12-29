package dev.measure.measure_app

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sqrt

class WavRecorder(private val context: Context) {
    private var audioRecord: AudioRecord? = null
    private var recordingThread: Thread? = null
    @Volatile private var isRecording = false

    private var outputFile: File? = null
    private var requestedSourceName = "UNPROCESSED"
    private var actualSourceName = "VOICE_RECOGNITION"
    private var unprocessedSupported = false
    private var requestedChannels = 2
    private var actualChannels = 1
    private var sampleRate = 16000
    private var audioSessionId = -1
    private var activeMicrophones = listOf<Map<String, Any?>>()
    private var fallbackNotes = mutableListOf<String>()
    @Volatile private var totalBytesWritten = 0L
    @Volatile private var droppedReads = 0L
    @Volatile private var lastError: String? = null

    // Correlation accumulators over first 10 seconds (160,000 stereo frames).
    private val maxCorrFrames = 160_000L
    private var corrFrames = 0L
    private var sumL = 0.0
    private var sumR = 0.0
    private var sumL2 = 0.0
    private var sumR2 = 0.0
    private var sumLR = 0.0
    private var sumDiff2 = 0.0
    private var identicalFrames = 0L

    val currentDurationSec: Double
        get() {
            val bytesPerFrame = actualChannels * 2L
            return if (bytesPerFrame > 0 && sampleRate > 0) {
                totalBytesWritten.toDouble() / (bytesPerFrame * sampleRate)
            } else {
                0.0
            }
        }

    @SuppressLint("MissingPermission")
    fun start(outputPath: String, requestedSource: String, requestStereo: Boolean): Map<String, Any?> {
        if (isRecording) {
            throw IllegalStateException("Recorder is already running")
        }

        fallbackNotes.clear()
        totalBytesWritten = 0L
        droppedReads = 0L
        lastError = null
        corrFrames = 0L
        sumL = 0.0
        sumR = 0.0
        sumL2 = 0.0
        sumR2 = 0.0
        sumLR = 0.0
        sumDiff2 = 0.0
        identicalFrames = 0L

        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        unprocessedSupported = am
            .getProperty(AudioManager.PROPERTY_SUPPORT_AUDIO_SOURCE_UNPROCESSED)
            .equals("true", ignoreCase = true)

        requestedSourceName = requestedSource
        requestedChannels = if (requestStereo) 2 else 1

        val sourceCandidates = mutableListOf<Pair<String, Int>>()
        when (requestedSource) {
            "UNPROCESSED" -> {
                if (unprocessedSupported) {
                    sourceCandidates.add("UNPROCESSED" to MediaRecorder.AudioSource.UNPROCESSED)
                } else {
                    fallbackNotes.add("UNPROCESSED reported unsupported by AudioManager; trying VOICE_RECOGNITION")
                }
                sourceCandidates.add("VOICE_RECOGNITION" to MediaRecorder.AudioSource.VOICE_RECOGNITION)
                sourceCandidates.add("MIC" to MediaRecorder.AudioSource.MIC)
            }
            "VOICE_RECOGNITION" -> {
                sourceCandidates.add("VOICE_RECOGNITION" to MediaRecorder.AudioSource.VOICE_RECOGNITION)
                sourceCandidates.add("MIC" to MediaRecorder.AudioSource.MIC)
            }
            "CAMCORDER" -> {
                sourceCandidates.add("CAMCORDER" to MediaRecorder.AudioSource.CAMCORDER)
                sourceCandidates.add("VOICE_RECOGNITION" to MediaRecorder.AudioSource.VOICE_RECOGNITION)
                sourceCandidates.add("MIC" to MediaRecorder.AudioSource.MIC)
            }
            else -> {
                sourceCandidates.add("MIC" to MediaRecorder.AudioSource.MIC)
            }
        }

        val channelCandidates = if (requestStereo) {
            listOf(AudioFormat.CHANNEL_IN_STEREO to 2, AudioFormat.CHANNEL_IN_MONO to 1)
        } else {
            listOf(AudioFormat.CHANNEL_IN_MONO to 1)
        }

        var chosen: AudioRecord? = null
        var chosenSourceName = ""
        var chosenChannels = 1
        var chosenBufferSize = 0

        outer@ for ((srcName, srcConst) in sourceCandidates) {
            for ((chConfig, chCount) in channelCandidates) {
                val minBuf = AudioRecord.getMinBufferSize(
                    16000,
                    chConfig,
                    AudioFormat.ENCODING_PCM_16BIT
                )
                if (minBuf <= 0) {
                    fallbackNotes.add("getMinBufferSize failed ($minBuf) for $srcName ch=$chCount")
                    continue
                }
                val bufSize = (minBuf * 4).coerceAtLeast(16000 * chCount * 2) // >= 0.5s buffer
                try {
                    val rec = AudioRecord(
                        srcConst,
                        16000,
                        chConfig,
                        AudioFormat.ENCODING_PCM_16BIT,
                        bufSize
                    )
                    if (rec.state == AudioRecord.STATE_INITIALIZED) {
                        chosen = rec
                        chosenSourceName = srcName
                        chosenChannels = rec.channelCount.takeIf { it > 0 } ?: chCount
                        chosenBufferSize = bufSize
                        sampleRate = rec.sampleRate.takeIf { it > 0 } ?: 16000
                        audioSessionId = rec.audioSessionId
                        break@outer
                    } else {
                        rec.release()
                        fallbackNotes.add("AudioRecord not initialized for $srcName ch=$chCount")
                    }
                } catch (t: Throwable) {
                    fallbackNotes.add("AudioRecord threw for $srcName ch=$chCount: ${t.message}")
                }
            }
        }

        val rec = chosen ?: throw IllegalStateException(
            "Could not initialize AudioRecord. Notes: ${fallbackNotes.joinToString("; ")}"
        )

        if (chosenSourceName != requestedSourceName) {
            fallbackNotes.add("Fell back from $requestedSourceName to $chosenSourceName")
        }
        if (chosenChannels != requestedChannels) {
            fallbackNotes.add("Requested $requestedChannels channels, obtained $chosenChannels")
        }

        actualSourceName = chosenSourceName
        actualChannels = chosenChannels
        audioRecord = rec

        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        outputFile = outFile

        val bos = BufferedOutputStream(FileOutputStream(outFile), 65536)
        writeWavHeader(bos, sampleRate, actualChannels, 0L)
        bos.flush()

        rec.startRecording()
        if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            bos.close()
            rec.release()
            audioRecord = null
            throw IllegalStateException("AudioRecord failed to enter RECORDSTATE_RECORDING")
        }

        activeMicrophones = readActiveMicrophones(rec)
        isRecording = true

        recordingThread = Thread({
            val buf = ByteArray(minOf(chosenBufferSize, 16384))
            try {
                while (isRecording) {
                    val read = rec.read(buf, 0, buf.size)
                    if (read > 0) {
                        val aligned = read - (read % (actualChannels * 2))
                        if (aligned > 0) {
                            bos.write(buf, 0, aligned)
                            totalBytesWritten += aligned
                            if (actualChannels == 2 && corrFrames < maxCorrFrames) {
                                accumulateCorrelation(buf, aligned)
                            }
                        }
                    } else if (read < 0) {
                        droppedReads++
                        lastError = "AudioRecord.read returned $read"
                    }
                }
            } catch (t: Throwable) {
                lastError = "Recording thread error: ${t.message}"
            } finally {
                try {
                    bos.flush()
                    bos.close()
                } catch (_: Throwable) {
                }
                patchWavHeader(outFile, totalBytesWritten)
            }
        }, "measure_app_recorder").apply { start() }

        return mapOf(
            "path" to outFile.absolutePath,
            "requestedSource" to requestedSourceName,
            "actualSource" to actualSourceName,
            "unprocessedSupported" to unprocessedSupported,
            "sampleRate" to sampleRate,
            "requestedChannels" to requestedChannels,
            "actualChannels" to actualChannels,
            "audioSessionId" to audioSessionId,
            "encoding" to "PCM_16BIT",
            "activeMicrophones" to activeMicrophones,
            "fallbackNotes" to fallbackNotes.toList(),
        )
    }

    fun stop(): Map<String, Any?> {
        if (!isRecording && audioRecord == null) {
            return mapOf("status" to "idle")
        }
        isRecording = false
        try {
            audioRecord?.stop()
        } catch (_: Throwable) {
        }
        try {
            recordingThread?.join(5000)
        } catch (_: Throwable) {
        }
        recordingThread = null
        try {
            audioRecord?.release()
        } catch (_: Throwable) {
        }
        audioRecord = null

        val outFile = outputFile
        if (outFile != null && outFile.exists()) {
            patchWavHeader(outFile, totalBytesWritten)
        }

        val stats = buildCorrelationStats()
        return mapOf(
            "path" to outFile?.absolutePath,
            "requestedSource" to requestedSourceName,
            "actualSource" to actualSourceName,
            "unprocessedSupported" to unprocessedSupported,
            "sampleRate" to sampleRate,
            "requestedChannels" to requestedChannels,
            "actualChannels" to actualChannels,
            "durationSec" to currentDurationSec,
            "fileSizeBytes" to (outFile?.length() ?: 0L),
            "pcmDataBytes" to totalBytesWritten,
            "droppedReads" to droppedReads,
            "audioSessionId" to audioSessionId,
            "activeMicrophones" to activeMicrophones,
            "fallbackNotes" to fallbackNotes.toList(),
            "lastError" to lastError,
            "channelStats" to stats,
        )
    }

    private fun accumulateCorrelation(buf: ByteArray, length: Int) {
        val bb = ByteBuffer.wrap(buf, 0, length).order(ByteOrder.LITTLE_ENDIAN)
        val frames = length / 4
        var i = 0
        while (i < frames && corrFrames < maxCorrFrames) {
            val lRaw = bb.short.toInt()
            val rRaw = bb.short.toInt()
            val l = lRaw / 32768.0
            val r = rRaw / 32768.0
            sumL += l
            sumR += r
            sumL2 += l * l
            sumR2 += r * r
            sumLR += l * r
            val diff = l - r
            sumDiff2 += diff * diff
            if (lRaw == rRaw) {
                identicalFrames++
            }
            corrFrames++
            i++
        }
    }

    private fun buildCorrelationStats(): Map<String, Any?>? {
        if (actualChannels != 2 || corrFrames == 0L) return null
        val n = corrFrames.toDouble()
        val meanL = sumL / n
        val meanR = sumR / n
        val varL = (sumL2 / n) - (meanL * meanL)
        val varR = (sumR2 / n) - (meanR * meanR)
        val cov = (sumLR / n) - (meanL * meanR)
        val denom = sqrt(varL.coerceAtLeast(0.0) * varR.coerceAtLeast(0.0))
        val corr = if (denom > 1e-12) (cov / denom).coerceIn(-1.0, 1.0) else null
        val leftRms = sqrt((sumL2 / n).coerceAtLeast(0.0))
        val rightRms = sqrt((sumR2 / n).coerceAtLeast(0.0))
        val diffRms = sqrt((sumDiff2 / n).coerceAtLeast(0.0))
        val identicalFrac = identicalFrames.toDouble() / n
        val distinct = identicalFrac < 0.99 && diffRms > 1e-5
        return mapOf(
            "framesAnalyzed" to corrFrames,
            "secondsAnalyzed" to (corrFrames.toDouble() / sampleRate),
            "correlation" to corr,
            "leftRms" to leftRms,
            "rightRms" to rightRms,
            "diffRms" to diffRms,
            "identicalFraction" to identicalFrac,
            "channelsDistinct" to distinct,
        )
    }

    private fun readActiveMicrophones(rec: AudioRecord): List<Map<String, Any?>> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return emptyList()
        return try {
            rec.activeMicrophones.map { mic ->
                val pos = mic.position
                val dir = mic.orientation
                mapOf(
                    "id" to mic.id,
                    "type" to mic.type,
                    "address" to mic.address,
                    "description" to mic.description,
                    "directionality" to mic.directionality,
                    "location" to mic.location,
                    "position" to listOf(pos.x, pos.y, pos.z),
                    "orientation" to listOf(dir.x, dir.y, dir.z),
                    "channelMapping" to mic.channelMapping.map { listOf(it.first, it.second) },
                )
            }
        } catch (t: Throwable) {
            fallbackNotes.add("getActiveMicrophones failed: ${t.message}")
            emptyList()
        }
    }

    private fun writeWavHeader(
        out: BufferedOutputStream,
        sampleRate: Int,
        channels: Int,
        dataLength: Long
    ) {
        val byteRate = sampleRate * channels * 2
        val blockAlign = channels * 2
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt((36L + dataLength).coerceAtMost(0xFFFFFFFFL).toInt())
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16) // PCM fmt chunk size
        header.putShort(1) // PCM format
        header.putShort(channels.toShort())
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort(blockAlign.toShort())
        header.putShort(16) // bits per sample
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(dataLength.coerceAtMost(0xFFFFFFFFL).toInt())
        out.write(header.array())
    }

    private fun patchWavHeader(file: File, dataLength: Long) {
        try {
            RandomAccessFile(file, "rw").use { raf ->
                if (raf.length() < 44) return
                val buf = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN)
                raf.seek(4)
                buf.putInt((36L + dataLength).coerceAtMost(0xFFFFFFFFL).toInt())
                raf.write(buf.array())
                buf.clear()
                raf.seek(40)
                buf.putInt(dataLength.coerceAtMost(0xFFFFFFFFL).toInt())
                raf.write(buf.array())
            }
        } catch (_: Throwable) {
        }
    }
}
