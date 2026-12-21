import 'package:flutter/services.dart';

const MethodChannel _channel = MethodChannel('lm_mini_chat/background');

/// Asks iOS for a short background execution allowance while a reply is
/// streaming. Android keeps the process alive on its own; the call is a
/// no-op there. Failures are silent — this is only an optimization.
Future<void> beginBackgroundTask() async {
  try {
    await _channel.invokeMethod<void>('begin');
  } catch (_) {
    // Missing/unsupported channel: foreground-only is still fine.
  }
}

Future<void> endBackgroundTask() async {
  try {
    await _channel.invokeMethod<void>('end');
  } catch (_) {
    // Best effort.
  }
}
