package io.github.slawa19.audiobook_reader

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.RectF
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Local Android minSdk 31 Audio Quote exporter (Spec 004, FR-7):
 * - Composites static card bitmap + animated waveform onto MediaCodec.createInputSurface() -> MP4.
 * - Transcodes cached AAC (.m4a) to 48 kHz mono Opus in MUXER_OUTPUT_OGG for Telegram voice notes.
 */
object QuoteMediaExporter {
    private const val WAIT_US = 10_000L
    private const val STALL_MS = 45_000L
    private const val VIDEO_FPS = 30
    private const val VIDEO_BIT_RATE = 2_500_000
    private const val OPUS_SAMPLE_RATE = 48_000
    private const val OPUS_BIT_RATE = 32_000
    private const val STALE_EXPORT_MS = 3_600_000L

    fun cleanStaleExports(dir: File) {
        if (!dir.exists()) return
        val cutoff = System.currentTimeMillis() - STALE_EXPORT_MS
        dir.listFiles()?.forEach { file ->
            if (file.isFile && file.lastModified() < cutoff) {
                file.delete()
            }
        }
    }

    fun exportMp4(
        cardPngPath: String,
        audioPath: String,
        outputPath: String,
        width: Int,
        height: Int,
        accentColorArgb: Int,
    ) {
        val rawBitmap = BitmapFactory.decodeFile(cardPngPath)
            ?: throw IOException("Failed to decode quote card PNG")
        val cardBitmap = if (rawBitmap.width == width && rawBitmap.height == height) {
            rawBitmap
        } else {
            Bitmap.createScaledBitmap(rawBitmap, width, height, true).also {
                rawBitmap.recycle()
            }
        }

        val extractor = MediaExtractor()
        var videoEncoder: MediaCodec? = null
        var muxer: MediaMuxer? = null
        var complete = false
        try {
            extractor.setDataSource(audioPath)
            var audioTrackSrc = -1
            var audioFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/")) {
                    audioTrackSrc = i
                    audioFormat = fmt
                    break
                }
            }
            if (audioTrackSrc >= 0) extractor.selectTrack(audioTrackSrc)

            val durationUs = (audioFormat?.takeIf { it.containsKey(MediaFormat.KEY_DURATION) }
                ?.getLong(MediaFormat.KEY_DURATION) ?: 4_000_000L).coerceAtLeast(1_500_000L)
            val totalFrames = ((durationUs / 1_000_000.0) * VIDEO_FPS).toInt().coerceAtLeast(VIDEO_FPS)

            val videoFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE, VIDEO_BIT_RATE)
                setInteger(MediaFormat.KEY_FRAME_RATE, VIDEO_FPS)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            }
            val encoder = try {
                MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC).apply {
                    configure(videoFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                }
            } catch (_: Exception) {
                MediaCodec.createByCodecName("c2.android.avc.encoder").apply {
                    configure(videoFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                }
            }
            videoEncoder = encoder
            val surface = encoder.createInputSurface()
            File(outputPath).parentFile?.mkdirs()
            val writer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = writer
            encoder.start()

            val activePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = accentColorArgb }
            val mutedPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = (accentColorArgb and 0x00FFFFFF) or 0x44000000
            }
            val trackBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x33888888 }

            val barCount = 28
            val waveWidth = width * 0.68f
            val waveLeft = (width - waveWidth) / 2f
            val barSpacing = waveWidth / barCount
            val barWidth = barSpacing * 0.56f
            val waveCenterY = height * 0.865f
            val barMaxH = height * 0.036f
            val barRect = RectF()
            val progressY = height * 0.905f
            val progressH = max(4f, height * 0.0045f)

            var muxVideoTrack = -1
            var muxAudioTrack = -1
            var muxerStarted = false
            val info = MediaCodec.BufferInfo()
            var lastProgress = SystemClock.elapsedRealtime()
            val pendingVideoSamples = mutableListOf<Pair<ByteArray, MediaCodec.BufferInfo>>()

            fun ensureMuxerStarted(outVideoFormat: MediaFormat) {
                if (muxerStarted) return
                muxVideoTrack = writer.addTrack(outVideoFormat)
                if (audioFormat != null) {
                    muxAudioTrack = writer.addTrack(audioFormat)
                }
                writer.start()
                muxerStarted = true
                for ((bytes, bufInfo) in pendingVideoSamples) {
                    writer.writeSampleData(muxVideoTrack, ByteBuffer.wrap(bytes), bufInfo)
                }
                pendingVideoSamples.clear()
            }

            fun drainVideo(endOfStream: Boolean) {
                if (endOfStream) encoder.signalEndOfInputStream()
                while (true) {
                    if (SystemClock.elapsedRealtime() - lastProgress > STALL_MS) {
                        throw IOException("AVC encoder stalled during quote export")
                    }
                    when (val outIdx = encoder.dequeueOutputBuffer(info, WAIT_US)) {
                        MediaCodec.INFO_TRY_AGAIN_LATER -> {
                            if (!endOfStream) return
                        }
                        MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            ensureMuxerStarted(encoder.outputFormat)
                        }
                        else -> if (outIdx >= 0) {
                            lastProgress = SystemClock.elapsedRealtime()
                            val buf = checkNotNull(encoder.getOutputBuffer(outIdx))
                            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                                info.size = 0
                            }
                            if (info.size > 0) {
                                buf.position(info.offset)
                                buf.limit(info.offset + info.size)
                                val copyInfo = MediaCodec.BufferInfo().apply {
                                    set(0, info.size, info.presentationTimeUs, info.flags)
                                }
                                if (muxerStarted) {
                                    writer.writeSampleData(muxVideoTrack, buf, copyInfo)
                                } else {
                                    val bytes = ByteArray(info.size)
                                    buf.get(bytes)
                                    pendingVideoSamples.add(bytes to copyInfo)
                                }
                            }
                            encoder.releaseOutputBuffer(outIdx, false)
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                        }
                    }
                }
            }

            for (frameIdx in 0 until totalFrames) {
                val progress = frameIdx.toFloat() / totalFrames.toFloat()
                val canvas = surface.lockCanvas(null)
                try {
                    canvas.drawBitmap(cardBitmap, 0f, 0f, null)
                    val tSec = frameIdx.toDouble() / VIDEO_FPS.toDouble()
                    for (b in 0 until barCount) {
                        val barFrac = b.toFloat() / barCount.toFloat()
                        val amp = 0.28f + 0.72f * abs(sin(tSec * 4.2 + b * 0.55)).toFloat()
                        val bh = max(6f, barMaxH * amp)
                        val bx = waveLeft + b * barSpacing
                        barRect.set(bx, waveCenterY - bh / 2f, bx + barWidth, waveCenterY + bh / 2f)
                        canvas.drawRoundRect(
                            barRect,
                            barWidth / 2f,
                            barWidth / 2f,
                            if (barFrac <= progress) activePaint else mutedPaint,
                        )
                    }
                    barRect.set(waveLeft, progressY, waveLeft + waveWidth, progressY + progressH)
                    canvas.drawRoundRect(barRect, progressH / 2f, progressH / 2f, trackBgPaint)
                    barRect.set(waveLeft, progressY, waveLeft + waveWidth * progress, progressY + progressH)
                    canvas.drawRoundRect(barRect, progressH / 2f, progressH / 2f, activePaint)
                } finally {
                    surface.unlockCanvasAndPost(canvas)
                }
                drainVideo(endOfStream = false)
            }
            drainVideo(endOfStream = true)

            if (muxerStarted && muxAudioTrack >= 0) {
                val audioBuf = ByteBuffer.allocate(64 * 1024)
                val audioInfo = MediaCodec.BufferInfo()
                while (true) {
                    val sampleSize = extractor.readSampleData(audioBuf, 0)
                    if (sampleSize < 0) break
                    audioInfo.offset = 0
                    audioInfo.size = sampleSize
                    audioInfo.presentationTimeUs = extractor.sampleTime
                    audioInfo.flags = if ((extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else {
                        0
                    }
                    writer.writeSampleData(muxAudioTrack, audioBuf, audioInfo)
                    extractor.advance()
                }
            }
            complete = muxerStarted
        } finally {
            cardBitmap.recycle()
            runCatching { videoEncoder?.stop() }
            runCatching { videoEncoder?.release() }
            runCatching { if (complete) muxer?.stop() }
            runCatching { muxer?.release() }
            runCatching { extractor.release() }
            if (!complete) File(outputPath).delete()
        }
    }

    fun exportOggOpus(audioPath: String, outputPath: String) {
        val (srcPcm, srcRate, srcChannels) = decodeToPcm16(audioPath)
        val mono48k = resampleToMono48k(srcPcm, srcRate, srcChannels)
        if (mono48k.isEmpty()) throw IOException("Decoded PCM is empty")

        var codec: MediaCodec? = null
        var muxer: MediaMuxer? = null
        var complete = false
        try {
            File(outputPath).parentFile?.mkdirs()
            val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, OPUS_SAMPLE_RATE, 1).apply {
                setInteger(MediaFormat.KEY_BIT_RATE, OPUS_BIT_RATE)
                setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                // RFC 7845 valid OpusHead CSD fallback if vendor encoder delays CSD emission.
                setByteBuffer("csd-0", ByteBuffer.wrap(buildOpusHead(OPUS_SAMPLE_RATE, 1)))
            }
            val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
            codec = encoder
            encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            val writer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_OGG)
            muxer = writer
            encoder.start()

            val pcmBytes = ByteArray(mono48k.size * 2)
            ByteBuffer.wrap(pcmBytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().put(mono48k)

            var track = -1
            var submitted = 0
            var inputEnded = false
            var outputEnded = false
            var lastProgress = SystemClock.elapsedRealtime()
            val info = MediaCodec.BufferInfo()
            while (!outputEnded) {
                if (SystemClock.elapsedRealtime() - lastProgress > STALL_MS) {
                    throw IOException("Opus encoder stalled")
                }
                if (!inputEnded) {
                    val inIdx = encoder.dequeueInputBuffer(WAIT_US)
                    if (inIdx >= 0) {
                        val buf = checkNotNull(encoder.getInputBuffer(inIdx))
                        buf.clear()
                        val remaining = pcmBytes.size - submitted
                        val count = min(remaining, buf.remaining())
                        val alignedCount = count - (count % 2)
                        if (alignedCount > 0) {
                            buf.put(pcmBytes, submitted, alignedCount)
                        }
                        inputEnded = submitted >= pcmBytes.size || alignedCount == 0
                        val ptsUs = submitted.toLong() / 2L * 1_000_000L / OPUS_SAMPLE_RATE
                        encoder.queueInputBuffer(
                            inIdx,
                            0,
                            alignedCount,
                            ptsUs,
                            if (inputEnded) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0,
                        )
                        submitted += alignedCount
                        lastProgress = SystemClock.elapsedRealtime()
                    }
                }
                when (val outIdx = encoder.dequeueOutputBuffer(info, WAIT_US)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFmt = encoder.outputFormat
                        if (!outFmt.containsKey("csd-0")) {
                            outFmt.setByteBuffer("csd-0", ByteBuffer.wrap(buildOpusHead(OPUS_SAMPLE_RATE, 1)))
                        }
                        track = writer.addTrack(outFmt)
                        writer.start()
                    }
                    else -> if (outIdx >= 0) {
                        lastProgress = SystemClock.elapsedRealtime()
                        val outBuf = checkNotNull(encoder.getOutputBuffer(outIdx))
                        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) info.size = 0
                        if (info.size > 0 && track >= 0) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            writer.writeSampleData(track, outBuf, info)
                        }
                        encoder.releaseOutputBuffer(outIdx, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputEnded = true
                    }
                }
            }
            complete = track >= 0
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { if (complete) muxer?.stop() }
            runCatching { muxer?.release() }
            if (!complete) File(outputPath).delete()
        }
    }

    private fun decodeToPcm16(audioPath: String): Triple<ShortArray, Int, Int> {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(audioPath)
            var trackIdx = -1
            var srcFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                if ((fmt.getString(MediaFormat.KEY_MIME) ?: "").startsWith("audio/")) {
                    trackIdx = i
                    srcFormat = fmt
                    break
                }
            }
            if (trackIdx < 0 || srcFormat == null) throw IOException("No audio track found in $audioPath")
            extractor.selectTrack(trackIdx)
            val mime = srcFormat.getString(MediaFormat.KEY_MIME)!!
            val codec = MediaCodec.createDecoderByType(mime)
            decoder = codec
            codec.configure(srcFormat, null, null, 0)
            codec.start()

            var sampleRate = srcFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = srcFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val pcmOut = ByteArrayOutputStream()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var lastProgress = SystemClock.elapsedRealtime()

            while (!outputDone) {
                if (SystemClock.elapsedRealtime() - lastProgress > STALL_MS) {
                    throw IOException("Audio decoder stalled")
                }
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(WAIT_US)
                    if (inIdx >= 0) {
                        val buf = checkNotNull(codec.getInputBuffer(inIdx))
                        val size = extractor.readSampleData(buf, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                        lastProgress = SystemClock.elapsedRealtime()
                    }
                }
                when (val outIdx = codec.dequeueOutputBuffer(info, WAIT_US)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val fmt = codec.outputFormat
                        if (fmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (fmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                    }
                    else -> if (outIdx >= 0) {
                        lastProgress = SystemClock.elapsedRealtime()
                        val buf = checkNotNull(codec.getOutputBuffer(outIdx))
                        if (info.size > 0) {
                            val bytes = ByteArray(info.size)
                            buf.position(info.offset)
                            buf.get(bytes)
                            pcmOut.write(bytes)
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                    }
                }
            }
            val raw = pcmOut.toByteArray()
            val shorts = ShortArray(raw.size / 2)
            ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(shorts)
            return Triple(shorts, sampleRate, channels)
        } finally {
            runCatching { decoder?.stop() }
            runCatching { decoder?.release() }
            runCatching { extractor.release() }
        }
    }

    private fun resampleToMono48k(input: ShortArray, srcRate: Int, channels: Int): ShortArray {
        val safeChannels = channels.coerceAtLeast(1)
        val monoCount = input.size / safeChannels
        if (monoCount == 0) return ShortArray(0)
        val mono = ShortArray(monoCount) { idx ->
            var sum = 0
            val base = idx * safeChannels
            for (c in 0 until safeChannels) sum += input[base + c].toInt()
            (sum / safeChannels).toShort()
        }
        if (srcRate == OPUS_SAMPLE_RATE) return mono
        val dstCount = (monoCount.toDouble() * OPUS_SAMPLE_RATE / srcRate.toDouble()).toInt().coerceAtLeast(1)
        return ShortArray(dstCount) { i ->
            val srcPos = i.toDouble() * srcRate.toDouble() / OPUS_SAMPLE_RATE.toDouble()
            val idx0 = srcPos.toInt().coerceIn(0, monoCount - 1)
            val idx1 = min(idx0 + 1, monoCount - 1)
            val frac = srcPos - idx0
            val sample = mono[idx0] * (1.0 - frac) + mono[idx1] * frac
            sample.toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
    }

    private fun buildOpusHead(sampleRate: Int, channels: Int): ByteArray {
        return ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("OpusHead".toByteArray(Charsets.US_ASCII))
            put(1.toByte()) // Version
            put(channels.toByte())
            putShort(312.toShort()) // Pre-skip (~6.5 ms at 48 kHz)
            putInt(sampleRate)
            putShort(0.toShort()) // Output gain
            put(0.toByte()) // Channel mapping family 0 (mono/stereo)
        }.array()
    }
}
