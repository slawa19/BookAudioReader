package io.github.slawa19.audiobook_reader

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/** Platform channel for local quote card MP4/Opus encoding and Android share sheets (Spec 004, FR-7, FR-8). */
class QuoteExportChannel(private val context: Context, messenger: BinaryMessenger) {
    private val methods = MethodChannel(messenger, "audiobook_reader/quote_export")
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    var activity: Activity? = null

    private fun exportCacheDir(): File = File(context.cacheDir, "quotes_export").apply { mkdirs() }

    init {
        methods.setMethodCallHandler { call, result ->
            when (call.method) {
                "exportMp4" -> {
                    val cardPngPath = call.argument<String>("cardPngPath")
                    val audioPath = call.argument<String>("audioPath")
                    val outputName = call.argument<String>("outputName") ?: "quote_${System.currentTimeMillis()}.mp4"
                    val width = call.argument<Number>("width")?.toInt()
                    val height = call.argument<Number>("height")?.toInt()
                    // StandardMessageCodec sends ARGB ints >= 0x80000000 as Long.
                    val accentColor = call.argument<Number>("accentColor")?.toInt() ?: 0xFFB8864E.toInt()
                    if (cardPngPath == null || audioPath == null || width == null || height == null) {
                        result.error("invalid_arguments", "cardPngPath, audioPath, width, height required", null)
                    } else {
                        val exportDir = exportCacheDir()
                        val output = File(exportDir, File(outputName).name)
                        worker.execute {
                            val res = runCatching {
                                QuoteMediaExporter.cleanStaleExports(exportDir)
                                QuoteMediaExporter.exportMp4(cardPngPath, audioPath, output.absolutePath, width, height, accentColor)
                                output.absolutePath
                            }
                            main.post {
                                res.fold(
                                    onSuccess = { result.success(it) },
                                    onFailure = { result.error("quote_mp4_failed", it.message, null) }
                                )
                            }
                        }
                    }
                }
                "exportOggOpus" -> {
                    val audioPath = call.argument<String>("audioPath")
                    val outputName = call.argument<String>("outputName") ?: "quote_${System.currentTimeMillis()}.ogg"
                    if (audioPath == null) {
                        result.error("invalid_arguments", "audioPath required", null)
                    } else {
                        val exportDir = exportCacheDir()
                        val output = File(exportDir, File(outputName).name)
                        worker.execute {
                            val res = runCatching {
                                QuoteMediaExporter.cleanStaleExports(exportDir)
                                QuoteMediaExporter.exportOggOpus(audioPath, output.absolutePath)
                                output.absolutePath
                            }
                            main.post {
                                res.fold(
                                    onSuccess = { result.success(it) },
                                    onFailure = { result.error("quote_ogg_failed", it.message, null) }
                                )
                            }
                        }
                    }
                }
                "exportPng" -> {
                    val cardPngBytes = call.argument<ByteArray>("cardPngBytes")
                    val outputName = call.argument<String>("outputName") ?: "quote_${System.currentTimeMillis()}.png"
                    if (cardPngBytes == null) {
                        result.error("invalid_arguments", "cardPngBytes required", null)
                    } else {
                        val exportDir = exportCacheDir()
                        val output = File(exportDir, File(outputName).name)
                        worker.execute {
                            val res = runCatching {
                                QuoteMediaExporter.cleanStaleExports(exportDir)
                                output.writeBytes(cardPngBytes)
                                output.absolutePath
                            }
                            main.post {
                                res.fold(
                                    onSuccess = { result.success(it) },
                                    onFailure = { result.error("quote_png_failed", it.message, null) }
                                )
                            }
                        }
                    }
                }
                "shareFile" -> {
                    val path = call.argument<String>("path")
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    val subject = call.argument<String>("subject") ?: ""
                    if (path == null) {
                        result.error("invalid_arguments", "path required", null)
                    } else {
                        try {
                            val file = File(path)
                            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = mimeType
                                putExtra(Intent.EXTRA_STREAM, uri)
                                clipData = ClipData.newRawUri("", uri)
                                if (subject.isNotEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            val chooser = Intent.createChooser(intent, null).apply {
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            val host = activity
                            if (host != null) {
                                host.startActivity(chooser)
                            } else {
                                context.startActivity(chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("share_file_failed", e.message, null)
                        }
                    }
                }
                "shareText" -> {
                    val text = call.argument<String>("text")
                    val subject = call.argument<String>("subject") ?: ""
                    if (text == null) {
                        result.error("invalid_arguments", "text required", null)
                    } else {
                        try {
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_TEXT, text)
                                if (subject.isNotEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
                            }
                            val chooser = Intent.createChooser(intent, null)
                            val host = activity
                            if (host != null) {
                                host.startActivity(chooser)
                            } else {
                                context.startActivity(chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            }
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("share_text_failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun close() {
        methods.setMethodCallHandler(null)
        worker.shutdown()
    }
}
