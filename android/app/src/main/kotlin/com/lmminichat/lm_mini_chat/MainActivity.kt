package com.lmminichat.lm_mini_chat

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterActivity() {
    private val channelName = "lm_mini_chat/video_thumbnail"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "thumbnail") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("bad_args", "Missing video path", null)
                    return@setMethodCallHandler
                }
                val maxWidth = call.argument<Int>("maxWidth") ?: 1024
                Thread {
                    val retriever = MediaMetadataRetriever()
                    try {
                        retriever.setDataSource(path)
                        val frame: Bitmap? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                            retriever.getScaledFrameAtTime(
                                0,
                                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                                maxWidth,
                                (maxWidth * 3) / 4
                            )
                        } else {
                            retriever.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                        }
                        if (frame == null) {
                            runOnUiThread {
                                result.error("no_frame", "No video frame found", null)
                            }
                            return@Thread
                        }
                        val out = ByteArrayOutputStream()
                        frame.compress(Bitmap.CompressFormat.JPEG, 80, out)
                        val bytes = out.toByteArray()
                        runOnUiThread { result.success(bytes) }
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
