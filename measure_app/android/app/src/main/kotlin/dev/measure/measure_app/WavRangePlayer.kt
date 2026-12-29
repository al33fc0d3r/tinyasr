package dev.measure.measure_app

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean

class WavRangePlayer {
    private var thread: Thread? = null
    private var track: AudioTrack? = null
    private val stopFlag = AtomicBoolean(false)
    @Volatile private var activePlayId: String? = null

    fun playRange(
        path: String,
        startSec: Double,
        endSec: Double,
        playId: String,
        onFinished: (String, Boolean, String?) -> Unit
    ) {
        stop()
        stopFlag.set(false)
        activePlayId = playId

        thread = Thread({
            var completed = false
            var error: String? = null
            var localTrack: AudioTrack? = null
            try {
                RandomAccessFile(path, "r").use { raf ->
                    val info = parseWavHeader(raf)
                    val totalFrames = info.dataSize / info.blockAlign
                    val startFrame = (startSec.coerceAtLeast(0.0) * info.sampleRate).toLong().coerceIn(0L, totalFrames)
                    val endFrame = (endSec.coerceAtLeast(startSec) * info.sampleRate).toLong().coerceIn(startFrame, totalFrames)
                    var remainingBytes = (endFrame - startFrame) * info.blockAlign
                    if (remainingBytes <= 0L) {
                        completed = true
                        return@use
                    }

                    val channelMask = if (info.channels == 2) {
                        AudioFormat.CHANNEL_OUT_STEREO
                    } else {
                        AudioFormat.CHANNEL_OUT_MONO
                    }
                    val minBuf = AudioTrack.getMinBufferSize(
                        info.sampleRate,
                        channelMask,
                        AudioFormat.ENCODING_PCM_16BIT
                    ).coerceAtLeast(8192)

                    localTrack = AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build()
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(info.sampleRate)
                                .setChannelMask(channelMask)
                                .build()
                        )
                        .setBufferSizeInBytes(minBuf * 2)
                        .setTransferMode(AudioTrack.MODE_STREAM)
                        .build()

                    track = localTrack
                    localTrack.play()

                    raf.seek(info.dataOffset + startFrame * info.blockAlign)
                    val buf = ByteArray(8192 - (8192 % info.blockAlign))
                    while (remainingBytes > 0L && !stopFlag.get()) {
                        val toRead = minOf(remainingBytes, buf.size.toLong()).toInt()
                        val read = raf.read(buf, 0, toRead)
                        if (read <= 0) break
                        val aligned = read - (read % info.blockAlign)
                        if (aligned > 0) {
                            var off = 0
                            while (off < aligned && !stopFlag.get()) {
                                val written = localTrack.write(buf, off, aligned - off)
                                if (written <= 0) break
                                off += written
                            }
                            remainingBytes -= aligned
                        }
                    }

                    if (!stopFlag.get()) {
                        completed = true
                        // Wait briefly so AudioTrack drains buffered tail.
                        try {
                            val drainMs = ((minBuf.toDouble() / (info.sampleRate * info.blockAlign)) * 1000.0).toLong().coerceIn(50L, 400L)
                            Thread.sleep(drainMs)
                        } catch (_: InterruptedException) {
                        }
                    }
                }
            } catch (t: Throwable) {
                error = t.message ?: t.javaClass.simpleName
            } finally {
                try {
                    localTrack?.stop()
                } catch (_: Throwable) {
                }
                try {
                    localTrack?.release()
                } catch (_: Throwable) {
                }
                if (track === localTrack) {
                    track = null
                }
                if (activePlayId == playId) {
                    activePlayId = null
                }
                onFinished(playId, completed && !stopFlag.get(), error)
            }
        }, "measure_app_wav_player").apply { start() }
    }

    fun stop() {
        stopFlag.set(true)
        try {
            track?.pause()
            track?.flush()
            track?.stop()
        } catch (_: Throwable) {
        }
        try {
            thread?.join(500)
        } catch (_: Throwable) {
        }
        thread = null
    }

    private data class WavInfo(
        val sampleRate: Int,
        val channels: Int,
        val blockAlign: Int,
        val dataOffset: Long,
        val dataSize: Long,
    )

    private fun parseWavHeader(raf: RandomAccessFile): WavInfo {
        val riff = ByteArray(12)
        raf.readFully(riff)
        if (String(riff, 0, 4, Charsets.US_ASCII) != "RIFF" ||
            String(riff, 8, 4, Charsets.US_ASCII) != "WAVE"
        ) {
            throw IllegalArgumentException("Not a RIFF/WAVE file")
        }
        var sampleRate = 16000
        var channels = 1
        var bitsPerSample = 16
        val hdr = ByteArray(8)
        while (raf.filePointer + 8 <= raf.length()) {
            raf.readFully(hdr)
            val id = String(hdr, 0, 4, Charsets.US_ASCII)
            val size = ByteBuffer.wrap(hdr, 4, 4).order(ByteOrder.LITTLE_ENDIAN).int.toLong() and 0xFFFFFFFFL
            if (id == "fmt ") {
                val fmt = ByteArray(size.toInt())
                raf.readFully(fmt)
                val bb = ByteBuffer.wrap(fmt).order(ByteOrder.LITTLE_ENDIAN)
                bb.short // format
                channels = bb.short.toInt() and 0xFFFF
                sampleRate = bb.int
                bb.int // byteRate
                bb.short // blockAlign
                bitsPerSample = bb.short.toInt() and 0xFFFF
            } else if (id == "data") {
                val offset = raf.filePointer
                val safeSize = minOf(size, (raf.length() - offset).coerceAtLeast(0L))
                val blockAlign = (channels * (bitsPerSample / 8)).coerceAtLeast(2)
                return WavInfo(sampleRate, channels, blockAlign, offset, safeSize)
            } else {
                raf.seek(raf.filePointer + size + (size and 1L))
            }
        }
        throw IllegalArgumentException("No data chunk found in WAV file")
    }
}
