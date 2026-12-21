import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Small durable marker for an in-flight reply. If the app is backgrounded,
/// suspended, or killed before the stream completes, the marker survives and
/// the controller can resume the pending answer on the next launch/resume.
class PendingGenerationStore {
  /// Serializes marker operations so an unawaited [clear] can never race an
  /// earlier unawaited [write] and leave a stale pending marker behind.
  Future<void> _queue = Future<void>.value();

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _queue.then((_) => action()).catchError((_) {});
    _queue = next;
    return next;
  }

  Future<File?> _file() async {
    try {
      final dir = await getApplicationSupportDirectory();
      if (!await dir.exists()) await dir.create(recursive: true);
      return File('${dir.path}/pending_generation.json');
    } catch (_) {
      return null;
    }
  }

  Future<int?> read() async {
    await _queue;
    final file = await _file();
    if (file == null) return null;
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map && decoded['conversationId'] is int) {
        return decoded['conversationId'] as int;
      }
    } catch (_) {
      // Ignore a corrupt marker; it is only a hint.
    }
    return null;
  }

  Future<void> write(int conversationId) {
    return _enqueue(() async {
      final file = await _file();
      if (file == null) return;
      try {
        await file.writeAsString(
          jsonEncode({'conversationId': conversationId}),
          flush: true,
        );
      } catch (_) {
        // Best effort: a missing marker never breaks chatting.
      }
    });
  }

  Future<void> clear() {
    return _enqueue(() async {
      final file = await _file();
      if (file == null) return;
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best effort.
      }
    });
  }
}
