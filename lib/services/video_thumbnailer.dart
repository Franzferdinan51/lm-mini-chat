import 'package:flutter/services.dart';

const MethodChannel _videoThumbnailChannel =
    MethodChannel('lm_mini_chat/video_thumbnail');

/// Extracts a JPEG preview frame from a video using native AVFoundation
/// (iOS) or MediaMetadataRetriever (Android). Returns null when extraction is
/// unavailable — callers fall back to a text note describing the video.
Future<Uint8List?> deviceVideoThumbnail(
  String videoPath, {
  int maxWidth = 1024,
}) async {
  try {
    return await _videoThumbnailChannel.invokeMethod<Uint8List>('thumbnail', {
      'path': videoPath,
      'maxWidth': maxWidth,
    });
  } catch (_) {
    return null;
  }
}
