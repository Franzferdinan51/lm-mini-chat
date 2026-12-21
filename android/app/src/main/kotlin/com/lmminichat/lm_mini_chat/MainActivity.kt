package com.lmminichat.lm_mini_chat

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterFragmentActivity(), FlutterUiDisplayListener {
    private val channelName = "lm_mini_chat/video_thumbnail"

    override fun onFlutterUiDisplayed() {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
            reportFullyDrawn()
        }
    }

    override fun onFlutterUiNoLongerDisplayed() = Unit

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lm_mini_chat/background")
            .setMethodCallHandler { call, result ->
                if (call.method == "begin" || call.method == "end") {
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "frames" && call.method != "thumbnail") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("bad_args", "Missing video path", null)
                    return@setMethodCallHandler
                }
                val maxFrames = (call.argument<Int>("maxFrames") ?: 8).coerceIn(1, 32)
                val maxWidth = call.argument<Int>("maxWidth") ?: 768
                Thread {
                    val retriever = MediaMetadataRetriever()
                    try {
                        retriever.setDataSource(path)
                        val durationMs = retriever
                            .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                            ?.toLongOrNull() ?: 0L
                        val frames = ArrayList<ByteArray>()
                        val count = if (call.method == "thumbnail") 1 else maxFrames
                        for (i in 0 until count) {
                            val frac = if (count <= 1) 0.0 else i.toDouble() / (count - 1).toDouble()
                            val timeMs = if (durationMs > 0) {
                                val t = (durationMs * frac).toLong()
                                t.coerceAtMost(maxOf(durationMs - 100, 0L))
                            } else 0L
                            val frame = retriever.getFrameAtTime(
                                timeMs * 1000,
                                MediaMetadataRetriever.OPTION_CLOSEST_SYNC
                            ) ?: continue
                            val scaled = if (frame.width > maxWidth && frame.width > 0) {
                                val h = (frame.height.toLong() * maxWidth / frame.width)
                                    .toInt().coerceAtLeast(1)
                                Bitmap.createScaledBitmap(frame, maxWidth, h, true)
                            } else frame
                            val out = ByteArrayOutputStream()
                            scaled.compress(Bitmap.CompressFormat.JPEG, 80, out)
                            frames.add(out.toByteArray())
                        }
                        if (frames.isEmpty()) {
                            runOnUiThread {
                                result.error("no_frame", "No video frames found", null)
                            }
                        } else {
                            runOnUiThread { result.success(frames) }
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            result.error("thumbnail_failed", e.message, null)
                        }
                    } finally {
                        retriever.release()
                    }
                }.start()
            }
    }
}
