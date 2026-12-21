import 'package:flutter/services.dart';

const MethodChannel _videoFramesChannel =
    MethodChannel('lm_mini_chat/video_thumbnail');

/// Extracts up to [maxFrames] JPEG frames evenly spaced through a video using
/// native AVFoundation (iOS) or MediaMetadataRetriever (Android). Returns an
/// empty list when extraction is unavailable — callers fall back to a text
/// note describing the video.
Future<List<Uint8List>> deviceVideoFrames(
  String videoPath, {
  int maxFrames = 8,
  int maxWidth = 768,
}) async {
  try {
    final raw =
        await _videoFramesChannel.invokeMethod<List<dynamic>>('frames', {
      'path': videoPath,
      'maxFrames': maxFrames,
      'maxWidth': maxWidth,
    });
    if (raw == null) return const [];
    return raw.whereType<Uint8List>().toList(growable: false);
  } catch (_) {
    return const [];
  }
}
