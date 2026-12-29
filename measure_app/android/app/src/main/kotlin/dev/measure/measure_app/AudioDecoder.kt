package dev.measure.measure_app

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.floor

class AudioDecoder(private val context: Context) {
    companion object {
        private const val TARGET_RATE = 16000
    }

    fun decodeToMono16kWav(
        uriOrPath: String,
        outputPath: String,
        onProgress: ((Double) -> Unit)? = null
    ): Map<String, Any?> {
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()

        val uri = if (uriOrPath.startsWith("content://") || uriOrPath.startsWith("file://")) {
            Uri.parse(uriOrPath)
        } else {
            Uri.fromFile(File(uriOrPath))
        }

        val inputSize = resolveFileSize(uri, uriOrPath)
        val displayName = resolveDisplayName(uri, uriOrPath)
        val container = displayName.substringAfterLast('.', "").lowercase().ifEmpty { "unknown" }

        return try {
            decodeWithMediaCodec(uri, uriOrPath, outFile, container, displayName, inputSize, onProgress)
        } catch (mediaErr: Throwable) {
            // Fallback for PCM WAV files that MediaExtractor rejects on some devices.
            try {
                decodeWavDirect(uri, uriOrPath, outFile, container, displayName, inputSize, onProgress)
            } catch (wavErr: Throwable) {
                throw IllegalStateException(
                    "MediaCodec decode failed (${mediaErr.message}); direct WAV fallback failed (${wavErr.message})",
                    mediaErr
                )
            }
        }
    }

    private fun decodeWithMediaCodec(
        uri: Uri,
        uriOrPath: String,
        outFile: File,
        container: String,
        displayName: String,
        inputSize: Long,
        onProgress: ((Double) -> Unit)?
    ): Map<String, Any?> {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            if (uri.scheme == "content") {
                extractor.setDataSource(context, uri, null)
            } else {
                val path = uri.path ?: uriOrPath
                extractor.setDataSource(path)
            }

            var trackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/")) {
                    trackIndex = i
                    format = f
                    break
                }
            }
            if (trackIndex < 0 || format == null) {
                throw IllegalArgumentException("No audio track found in input")
            }

            extractor.selectTrack(trackIndex)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: "unknown"
            var srcRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                TARGET_RATE
            }
            var srcChannels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                1
            }
            var pcmEncoding = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                format.containsKey(MediaFormat.KEY_PCM_ENCODING)
            ) {
                format.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }
            val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }

            codec = MediaCodec.createDecoderByType(mime)
            val codecName = codec.name
            codec.configure(format, null, null, 0)
            codec.start()

            val resampler = StreamingResampler(srcRate, TARGET_RATE)
            var inputDone = false
            var outputDone = false
            val info = MediaCodec.BufferInfo()
            var dataBytesWritten = 0L
            var lastReportedPct = -1

            BufferedOutputStream(FileOutputStream(outFile), 65536).use { bos ->
                writeWavHeader(bos, TARGET_RATE, 1, 0L)
                val pcmOutScratch = ByteArray(8192)
                var scratchPos = 0

                fun emitSample(sample: Float) {
                    val clamped = (sample * 32767.0f).toInt().coerceIn(-32768, 32767)
                    pcmOutScratch[scratchPos++] = (clamped and 0xFF).toByte()
                    pcmOutScratch[scratchPos++] = ((clamped shr 8) and 0xFF).toByte()
                    dataBytesWritten += 2L
                    if (scratchPos >= pcmOutScratch.size) {
                        bos.write(pcmOutScratch, 0, scratchPos)
                        scratchPos = 0
                    }
                }

                while (!outputDone) {
                    if (!inputDone) {
                        val inIdx = codec.dequeueInputBuffer(10_000)
                        if (inIdx >= 0) {
                            val inBuf = codec.getInputBuffer(inIdx)
                            if (inBuf != null) {
                                val sampleSize = extractor.readSampleData(inBuf, 0)
                                if (sampleSize < 0) {
                                    codec.queueInputBuffer(
                                        inIdx,
                                        0,
                                        0,
                                        0,
                                        MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                    )
                                    inputDone = true
                                } else {
                                    val pts = extractor.sampleTime
                                    codec.queueInputBuffer(inIdx, 0, sampleSize, pts, 0)
                                    extractor.advance()
                                }
                            }
                        }
                    }

                    val outIdx = codec.dequeueOutputBuffer(info, 10_000)
                    when {
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val outFmt = codec.outputFormat
                            if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                srcRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                                resampler.setRates(srcRate, TARGET_RATE)
                            }
                            if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                srcChannels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                                outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)
                            ) {
                                pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            }
                        }
                        outIdx >= 0 -> {
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null && info.size > 0) {
                                outBuf.position(info.offset)
                                outBuf.limit(info.offset + info.size)
                                outBuf.order(ByteOrder.LITTLE_ENDIAN)
                                processDecodedBuffer(
                                    outBuf,
                                    srcChannels,
                                    pcmEncoding,
                                    resampler,
                                    ::emitSample
                                )
                            }
                            if (durationUs > 0 && onProgress != null) {
                                val pct = ((info.presentationTimeUs.coerceAtLeast(0L) * 100L) / durationUs).toInt().coerceIn(0, 100)
                                if (pct >= lastReportedPct + 5) {
                                    lastReportedPct = pct
                                    onProgress(pct / 100.0)
                                }
                            }
                            codec.releaseOutputBuffer(outIdx, false)
                            if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                outputDone = true
                            }
                        }
                    }
                }

                resampler.flush(::emitSample)
                if (scratchPos > 0) {
                    bos.write(pcmOutScratch, 0, scratchPos)
                }
                bos.flush()
            }

            patchWavHeader(outFile, dataBytesWritten)
            val outDurationSec = dataBytesWritten.toDouble() / (TARGET_RATE * 2)
            return mapOf(
                "displayName" to displayName,
                "container" to container,
                "mime" to mime,
                "codec" to codecName,
                "decoderPath" to "MediaCodec",
                "sourceSampleRate" to srcRate,
                "sourceChannels" to srcChannels,
                "durationSec" to outDurationSec,
                "inputFileSizeBytes" to inputSize,
                "outputPath" to outFile.absolutePath,
                "outputFileSizeBytes" to outFile.length(),
                "sampleRate" to TARGET_RATE,
                "channels" to 1,
            )
        } finally {
            try {
                codec?.stop()
            } catch (_: Throwable) {
            }
            try {
                codec?.release()
            } catch (_: Throwable) {
            }
            try {
                extractor.release()
            } catch (_: Throwable) {
            }
        }
    }

    private fun processDecodedBuffer(
        buf: ByteBuffer,
        channels: Int,
        pcmEncoding: Int,
        resampler: StreamingResampler,
        emit: (Float) -> Unit
    ) {
        val ch = channels.coerceAtLeast(1)
        when (pcmEncoding) {
            AudioFormat.ENCODING_PCM_FLOAT -> {
                while (buf.remaining() >= 4 * ch) {
                    var sum = 0f
                    for (c in 0 until ch) {
                        sum += buf.float
                    }
                    resampler.push(sum / ch, emit)
                }
            }
            AudioFormat.ENCODING_PCM_8BIT -> {
                while (buf.remaining() >= ch) {
                    var sum = 0f
                    for (c in 0 until ch) {
                        val unsigned = buf.get().toInt() and 0xFF
                        sum += (unsigned - 128) / 128.0f
                    }
                    resampler.push(sum / ch, emit)
                }
            }
            else -> { // ENCODING_PCM_16BIT default
                while (buf.remaining() >= 2 * ch) {
                    var sum = 0f
                    for (c in 0 until ch) {
                        sum += buf.short / 32768.0f
                    }
                    resampler.push(sum / ch, emit)
                }
            }
        }
    }

    private fun decodeWavDirect(
        uri: Uri,
        uriOrPath: String,
        outFile: File,
        container: String,
        displayName: String,
        inputSize: Long,
        onProgress: ((Double) -> Unit)?
    ): Map<String, Any?> {
        val input: InputStream = if (uri.scheme == "content") {
            context.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("Could not open content URI stream")
        } else {
            FileInputStream(uri.path ?: uriOrPath)
        }
        BufferedInputStream(input, 65536).use { bis ->
            val riff = ByteArray(12)
            readFully(bis, riff)
            val riffTag = String(riff, 0, 4, Charsets.US_ASCII)
            val waveTag = String(riff, 8, 4, Charsets.US_ASCII)
            if (riffTag != "RIFF" || waveTag != "WAVE") {
                throw IllegalArgumentException("Not a RIFF/WAVE file")
            }

            var audioFormat = 0
            var srcChannels = 0
            var srcRate = 0
            var bitsPerSample = 0
            var dataBytes = -1L

            val chunkHeader = ByteArray(8)
            while (true) {
                if (!tryReadFully(bis, chunkHeader)) break
                val id = String(chunkHeader, 0, 4, Charsets.US_ASCII)
                val size = ByteBuffer.wrap(chunkHeader, 4, 4).order(ByteOrder.LITTLE_ENDIAN).int.toLong() and 0xFFFFFFFFL
                if (id == "fmt ") {
                    val fmt = ByteArray(size.toInt())
                    readFully(bis, fmt)
                    val bb = ByteBuffer.wrap(fmt).order(ByteOrder.LITTLE_ENDIAN)
                    audioFormat = bb.short.toInt() and 0xFFFF
                    srcChannels = bb.short.toInt() and 0xFFFF
                    srcRate = bb.int
                    bb.int // byteRate
                    bb.short // blockAlign
                    bitsPerSample = bb.short.toInt() and 0xFFFF
                } else if (id == "data") {
                    dataBytes = size
                    break
                } else {
                    val skipBytes = size + (size and 1L)
                    skipFully(bis, skipBytes)
                }
            }

            if (dataBytes < 0 || srcChannels <= 0 || srcRate <= 0 || (audioFormat != 1 && audioFormat != 3)) {
                throw IllegalArgumentException("Unsupported WAV fmt=$audioFormat ch=$srcChannels rate=$srcRate bits=$bitsPerSample")
            }
            if (audioFormat == 1 && bitsPerSample != 16) {
                throw IllegalArgumentException("Direct WAV fallback supports PCM16 or Float32, got bits=$bitsPerSample")
            }
            if (audioFormat == 3 && bitsPerSample != 32) {
                throw IllegalArgumentException("Direct WAV fallback supports PCM16 or Float32, got bits=$bitsPerSample")
            }

            val bytesPerSample = bitsPerSample / 8
            val frameBytes = srcChannels * bytesPerSample
            val resampler = StreamingResampler(srcRate, TARGET_RATE)
            var remaining = dataBytes
            var processed = 0L
            var dataBytesWritten = 0L
            var lastPct = -1

            BufferedOutputStream(FileOutputStream(outFile), 65536).use { bos ->
                writeWavHeader(bos, TARGET_RATE, 1, 0L)
                val inBuf = ByteArray(16384 - (16384 % frameBytes))
                val outBuf = ByteArray(8192)
                var outPos = 0

                fun emit(sample: Float) {
                    val clamped = (sample * 32767.0f).toInt().coerceIn(-32768, 32767)
                    outBuf[outPos++] = (clamped and 0xFF).toByte()
                    outBuf[outPos++] = ((clamped shr 8) and 0xFF).toByte()
                    dataBytesWritten += 2L
                    if (outPos >= outBuf.size) {
                        bos.write(outBuf, 0, outPos)
                        outPos = 0
                    }
                }

                while (remaining > 0) {
                    val toRead = minOf(remaining, inBuf.size.toLong()).toInt()
                    val n = bis.read(inBuf, 0, toRead)
                    if (n <= 0) break
                    val aligned = n - (n % frameBytes)
                    val bb = ByteBuffer.wrap(inBuf, 0, aligned).order(ByteOrder.LITTLE_ENDIAN)
                    val frames = aligned / frameBytes
                    for (f in 0 until frames) {
                        var sum = 0f
                        for (c in 0 until srcChannels) {
                            sum += if (audioFormat == 3) bb.float else (bb.short / 32768.0f)
                        }
                        resampler.push(sum / srcChannels, ::emit)
                    }
                    remaining -= n
                    processed += n
                    if (dataBytes > 0 && onProgress != null) {
                        val pct = ((processed * 100L) / dataBytes).toInt().coerceIn(0, 100)
                        if (pct >= lastPct + 5) {
                            lastPct = pct
                            onProgress(pct / 100.0)
                        }
                    }
                }
                resampler.flush(::emit)
                if (outPos > 0) bos.write(outBuf, 0, outPos)
                bos.flush()
            }
            patchWavHeader(outFile, dataBytesWritten)
            return mapOf(
                "displayName" to displayName,
                "container" to container,
                "mime" to "audio/wav",
                "codec" to if (audioFormat == 3) "pcm_f32le" else "pcm_s16le",
                "decoderPath" to "DirectWav",
                "sourceSampleRate" to srcRate,
                "sourceChannels" to srcChannels,
                "durationSec" to (dataBytesWritten.toDouble() / (TARGET_RATE * 2)),
                "inputFileSizeBytes" to inputSize,
                "outputPath" to outFile.absolutePath,
                "outputFileSizeBytes" to outFile.length(),
                "sampleRate" to TARGET_RATE,
                "channels" to 1,
            )
        }
    }

    private fun resolveDisplayName(uri: Uri, fallback: String): String {
        if (uri.scheme == "content") {
            try {
                context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) {
                            val name = c.getString(idx)
                            if (!name.isNullOrBlank()) return name
                        }
                    }
                }
            } catch (_: Throwable) {
            }
        }
        return uri.lastPathSegment ?: File(fallback).name
    }

    private fun resolveFileSize(uri: Uri, fallback: String): Long {
        if (uri.scheme == "content") {
            try {
                context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { c ->
                    if (c.moveToFirst()) {
                        val idx = c.getColumnIndex(OpenableColumns.SIZE)
                        if (idx >= 0 && !c.isNull(idx)) return c.getLong(idx)
                    }
                }
            } catch (_: Throwable) {
            }
        }
        return try {
            File(uri.path ?: fallback).length()
        } catch (_: Throwable) {
            0L
        }
    }

    private fun readFully(input: InputStream, buf: ByteArray) {
        var off = 0
        while (off < buf.size) {
            val n = input.read(buf, off, buf.size - off)
            if (n <= 0) throw IllegalStateException("Unexpected EOF")
            off += n
        }
    }

    private fun tryReadFully(input: InputStream, buf: ByteArray): Boolean {
        var off = 0
        while (off < buf.size) {
            val n = input.read(buf, off, buf.size - off)
            if (n <= 0) return false
            off += n
        }
        return true
    }

    private fun skipFully(input: InputStream, count: Long) {
        var left = count
        while (left > 0) {
            val skipped = input.skip(left)
            if (skipped > 0) {
                left -= skipped
            } else {
                if (input.read() < 0) break
                left--
            }
        }
    }

    private fun writeWavHeader(out: BufferedOutputStream, sampleRate: Int, channels: Int, dataLength: Long) {
        val byteRate = sampleRate * channels * 2
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt((36L + dataLength).coerceAtMost(0xFFFFFFFFL).toInt())
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1)
        header.putShort(channels.toShort())
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort((channels * 2).toShort())
        header.putShort(16)
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(dataLength.coerceAtMost(0xFFFFFFFFL).toInt())
        out.write(header.array())
    }

    private fun patchWavHeader(file: File, dataLength: Long) {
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
    }

    /** Stateful streaming linear resampler for constant-memory arbitrary-length conversion. */
    private class StreamingResampler(srcRate: Int, dstRate: Int) {
        private var ratio = srcRate.toDouble() / dstRate.toDouble()
        private var hasPrev = false
        private var prev = 0f
        private var pos = 0.0 // fractional index relative to prev (0.0) and current sample (1.0)

        fun setRates(srcRate: Int, dstRate: Int) {
            if (srcRate > 0 && dstRate > 0) {
                ratio = srcRate.toDouble() / dstRate.toDouble()
            }
        }

        fun push(sample: Float, emit: (Float) -> Unit) {
            if (ratio == 1.0) {
                emit(sample)
                return
            }
            if (!hasPrev) {
                prev = sample
                hasPrev = true
                pos = 0.0
                emit(sample)
                pos += ratio
                return
            }
            while (pos <= 1.0) {
                val frac = pos.toFloat()
                emit(prev + (sample - prev) * frac)
                pos += ratio
            }
            pos -= 1.0
            prev = sample
        }

        fun flush(emit: (Float) -> Unit) {
            if (hasPrev && ratio != 1.0 && pos <= 0.5) {
                emit(prev)
            }
            hasPrev = false
            pos = 0.0
        }
    }
}
