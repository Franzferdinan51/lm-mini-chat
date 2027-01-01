/// Self-paced and fixed-interval `/loop` support.
///
/// Pure Dart: session state is serialized by the controller into conversation
/// extras; these helpers parse `/loop` commands and compute wakeups.
library;

const String loopCompleteToken = 'LOOP_COMPLETE';

/// True when [reply] contains [loopCompleteToken] on its own trimmed line.
bool loopReplyIsComplete(String reply) {
  for (final line in reply.split('\n')) {
    if (line.trim() == loopCompleteToken) return true;
  }
  return false;
}

/// Normalized content fingerprint for self-paced loop progress checks.
///
/// Lowercases the reply and strips digits, timestamps, punctuation, and extra
/// whitespace so a loop can notice that nothing new was said.
String digestLoopReply(String reply) {
  var text = reply.toLowerCase();
  text = text.replaceAll(
    RegExp(
      r'\d{4}-\d{2}-\d{2}(?:[t ]\d{2}:\d{2}(?::\d{2})?(?:\.\d+)?(?:z|[+-]\d{2}:?\d{2})?)?',
    ),
    ' ',
  );
  text = text.replaceAll(RegExp(r'\d{1,2}:\d{2}(?::\d{2})?'), ' ');
  text = text.replaceAll(RegExp(r'[^\p{L}\s]', unicode: true), ' ');
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _compactNumber(double value) {
  var text = value.toStringAsFixed(2);
  text = text.replaceFirst(RegExp(r'\.?0+$'), '');
  return text.isEmpty ? '0' : text;
}

/// One active `/loop` session.
class SessionLoop {
  const SessionLoop({
    required this.prompt,
    this.interval,
    this.maxRuns,
    this.runLater = false,
    this.untilCondition,
    this.forever = false,
    this.paused = false,
    this.ticksFired = 0,
    this.nextRunAtIso,
    this.lastDigest = '',
  });

  final String prompt;
  final Duration? interval;
  final int? maxRuns;
  final bool runLater;
  final String? untilCondition;
  final bool forever;
  final bool paused;
  final int ticksFired;
  final String? nextRunAtIso;
  final String lastDigest;

  DateTime? get nextRunAt =>
      nextRunAtIso == null ? null : DateTime.tryParse(nextRunAtIso!);

  Duration? remainingAt(DateTime now) => nextRunAt?.difference(now);

  bool isDueAt(DateTime now) {
    if (paused) return false;
    final next = nextRunAt;
    if (next == null) return false;
    return !now.isBefore(next);
  }

  String get cadenceLabel {
    final value = interval;
    if (value == null) return 'self-paced';
    final ms = value.inMilliseconds;
    if (ms < 60000) {
      return 'every ${_compactNumber(ms / 1000)}s';
    }
    if (ms < 3600000) {
      return 'every ${_compactNumber(ms / 60000)}m';
    }
    if (ms < 86400000) {
      return 'every ${_compactNumber(ms / 3600000)}h';
    }
    return 'every ${_compactNumber(ms / 86400000)}d';
  }

  SessionLoop copyWith({
    String? prompt,
    Duration? interval,
    bool clearInterval = false,
    int? maxRuns,
    bool clearMaxRuns = false,
    bool? runLater,
    String? untilCondition,
    bool clearUntil = false,
    bool? forever,
    bool? paused,
    int? ticksFired,
    String? nextRunAtIso,
    bool clearNextRun = false,
    String? lastDigest,
  }) {
    return SessionLoop(
      prompt: prompt ?? this.prompt,
      interval: clearInterval ? null : (interval ?? this.interval),
      maxRuns: clearMaxRuns ? null : (maxRuns ?? this.maxRuns),
      runLater: runLater ?? this.runLater,
      untilCondition: clearUntil
          ? null
          : (untilCondition ?? this.untilCondition),
      forever: forever ?? this.forever,
      paused: paused ?? this.paused,
      ticksFired: ticksFired ?? this.ticksFired,
      nextRunAtIso: clearNextRun ? null : (nextRunAtIso ?? this.nextRunAtIso),
      lastDigest: lastDigest ?? this.lastDigest,
    );
  }

  Map<String, dynamic> toJson() => {
    'prompt': prompt,
    'intervalMs': interval?.inMilliseconds,
    'maxRuns': maxRuns,
    'runLater': runLater,
    'untilCondition': untilCondition,
    'forever': forever,
    'paused': paused,
    'ticksFired': ticksFired,
    'nextRunAtIso': nextRunAtIso,
    'lastDigest': lastDigest,
  };

  static SessionLoop? fromJson(Map<String, dynamic> raw) {
    final prompt = raw['prompt']?.toString().trim() ?? '';
    if (prompt.isEmpty) return null;

    Duration? interval;
    final rawInterval = raw['intervalMs'];
    if (rawInterval != null) {
      if (rawInterval is! num || rawInterval < 1000) return null;
      interval = Duration(milliseconds: rawInterval.toInt());
    }

    final rawMaxRuns = raw['maxRuns'];
    final maxRuns = rawMaxRuns is num ? rawMaxRuns.toInt() : null;
    final rawUntil = raw['untilCondition']?.toString().trim() ?? '';
    final rawNext = raw['nextRunAtIso']?.toString().trim() ?? '';
    final rawTicks = raw['ticksFired'];
    final rawDigest = raw['lastDigest'];

    return SessionLoop(
      prompt: prompt,
      interval: interval,
      maxRuns: maxRuns,
      runLater: raw['runLater'] == true,
      untilCondition: rawUntil.isEmpty ? null : rawUntil,
      forever: raw['forever'] == true,
      paused: raw['paused'] == true,
      ticksFired: rawTicks is num ? rawTicks.toInt() : 0,
      nextRunAtIso: rawNext.isEmpty ? null : rawNext,
      lastDigest: rawDigest is String ? rawDigest : '',
    );
  }
}

/// Result of parsing a `/loop` command string.
class LoopCommandParse {
  const LoopCommandParse({
    required this.action,
    this.loop,
    required this.message,
  });

  /// One of `start`, `status`, `pause`, `resume`, `stop`, or `error`.
  final String action;

  /// Populated only for a successful `start`.
  final SessionLoop? loop;

  /// Human-readable Markdown response.
  final String message;
}

const Map<String, int> _intervalUnits = {
  's': 1000,
  'sec': 1000,
  'second': 1000,
  'seconds': 1000,
  'm': 60000,
  'min': 60000,
  'minute': 60000,
  'minutes': 60000,
  'h': 3600000,
  'hr': 3600000,
  'hour': 3600000,
  'hours': 3600000,
  'd': 86400000,
  'day': 86400000,
  'days': 86400000,
};

const String _loopUsage =
    'Usage:\n- `/loop 5m check the deploy`\n- `/loop 1h30m review the garden --until tests pass --times 5`\n- `/loop 30m --later --forever check the inbox`';

LoopCommandParse _loopError(String reason) => LoopCommandParse(
  action: 'error',
  message: 'Could not parse loop request: $reason\n\n$_loopUsage',
);

LoopCommandParse _loopStatus() => const LoopCommandParse(
  action: 'status',
  message: 'Loop status:\n\n- Check the loop card for this chat to see whether a loop is active, its cadence, and its next run.\n- Start a loop with `/loop <interval> <prompt>`, or `/loop <prompt>` for a self-paced loop.\n- Control it with `/loop pause`, `/loop resume`, or `/loop stop`.',
);

/// Parse the argument text following `/loop`.
LoopCommandParse parseLoopCommand(
  String args, {
  bool fromHeartbeat = false,
  DateTime? now,
}) {
  final trimmed = args.trim();
  if (trimmed.isEmpty) return _loopStatus();

  final firstMatch = RegExp(r'^\S+').firstMatch(trimmed);
  final firstWord = firstMatch?.group(0) ?? trimmed;
  final firstLower = firstWord.toLowerCase();

  if (firstLower == 'status' || firstLower == 'show') {
    return _loopStatus();
  }
  if (firstLower == 'pause') {
    return const LoopCommandParse(
      action: 'pause',
      message: 'Loop paused.\n\n- Use `/loop resume` to continue it.\n- Use `/loop stop` to clear it.',
    );
  }
  if (firstLower == 'resume' || firstLower == 'unpause') {
    return const LoopCommandParse(
      action: 'resume',
      message: 'Loop resumed.\n\n- Use `/loop pause` to pause it again.\n- Use `/loop stop` to clear it.',
    );
  }
  if (firstLower == 'stop' || firstLower == 'off' || firstLower == 'clear') {
    return const LoopCommandParse(
      action: 'stop',
      message: 'Loop stopped.\n\n- Start a new one anytime with `/loop <interval> <prompt>`.',
    );
  }

  var working = trimmed;
  var hadEvery = false;
  final everyMatch = RegExp(
    r'^every\s+',
    caseSensitive: false,
  ).firstMatch(working);
  if (everyMatch != null) {
    final after = working.substring(everyMatch.end).trimLeft();
    if (after.isNotEmpty && RegExp(r'^\d').hasMatch(after)) {
      hadEvery = true;
      working = after;
    }
  }

  var totalMs = 0.0;
  var hasInterval = false;
  final segmentPattern = RegExp(r'^(\d+(?:\.\d+)?)\s*([A-Za-z]+)');
  final immediatePattern = RegExp(r'^(\d+(?:\.\d+)?)([A-Za-z]+)');
  while (working.isNotEmpty) {
    final match = segmentPattern.firstMatch(working);
    if (match == null) break;
    final numberText = match.group(1)!;
    final unitText = match.group(2)!;
    final multiplier = _intervalUnits[unitText.toLowerCase()];
    if (multiplier == null) {
      final looksImmediate = immediatePattern.hasMatch(working);
      if (looksImmediate || hadEvery) {
        return _loopError('invalid interval unit "$unitText".');
      }
      break;
    }
    final number = double.tryParse(numberText);
    if (number == null) break;
    totalMs += number * multiplier;
    hasInterval = true;
    working = working.substring(match.end).trimLeft();
  }
  if (hadEvery && !hasInterval) {
    return _loopError('invalid interval.');
  }

  Duration? interval;
  if (hasInterval) {
    final ms = totalMs.round();
    if (ms < 5000) {
      return _loopError('interval must be at least 5 seconds.');
    }
    interval = Duration(milliseconds: ms);
  }

  final tokens = working
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList();

  bool isFlagToken(String token) =>
      token == '--times' ||
      token == '--forever' ||
      token == '--later' ||
      token == '--until';

  int? maxRuns;
  var forever = false;
  var runLater = false;
  String? untilCondition;
  final promptWords = <String>[];

  var index = 0;
  while (index < tokens.length) {
    final token = tokens[index];
    if (token == '--times') {
      if (index + 1 >= tokens.length) {
        return _loopError('`--times` requires a positive integer.');
      }
      final raw = tokens[index + 1];
      final parsed = int.tryParse(raw);
      if (parsed == null || parsed < 1) {
        return _loopError('`--times` must be a positive integer, got "$raw".');
      }
      maxRuns = parsed;
      index += 2;
    } else if (token == '--forever') {
      forever = true;
      index += 1;
    } else if (token == '--later') {
      runLater = true;
      index += 1;
    } else if (token == '--until') {
      index += 1;
      final condition = <String>[];
      while (index < tokens.length && !isFlagToken(tokens[index])) {
        condition.add(tokens[index]);
        index += 1;
      }
      if (condition.isEmpty) {
        return _loopError('`--until` requires a stop condition.');
      }
      untilCondition = condition.join(' ');
    } else {
      promptWords.add(token);
      index += 1;
    }
  }

  final prompt = promptWords.join(' ');
  if (prompt.isEmpty) {
    return _loopError('missing prompt.');
  }

  final anchor = now ?? DateTime.now();
  final draft = SessionLoop(
    prompt: prompt,
    interval: interval,
    maxRuns: maxRuns,
    runLater: runLater,
    untilCondition: untilCondition,
    forever: forever,
  );
  final loop = draft.copyWith(
    nextRunAtIso: computeNextWakeup(draft, anchor).toUtc().toIso8601String(),
  );

  if (fromHeartbeat) {
    return const LoopCommandParse(
      action: 'error',
      message: '`/heartbeat` is retired into `/loop`.\n\n- Heartbeat never auto-starts a loop.\n- Use `/loop <interval> <prompt> --later --forever` (for example `/loop 30m check the inbox --later --forever`).',
    );
  }

  final runCap = loop.forever
      ? 'forever'
      : (loop.maxRuns != null
            ? '${loop.maxRuns} ${loop.maxRuns == 1 ? 'run' : 'runs'}'
            : 'until backstop');
  final detail = StringBuffer()
    ..writeln('Loop started.')
    ..writeln()
    ..writeln('- Cadence: ${loop.cadenceLabel}')
    ..writeln('- Run cap: $runCap');
  if (loop.untilCondition != null) {
    detail.writeln('- Stop condition: ${loop.untilCondition}');
  }
  detail
    ..writeln('- Prompt: ${loop.prompt}')
    ..writeln('- Stop anytime with `/loop stop`.');

  return LoopCommandParse(
    action: 'start',
    loop: loop,
    message: detail.toString().trimRight(),
  );
}

/// Compute the next time [loop] should wake up after [from].
DateTime computeNextWakeup(SessionLoop loop, DateTime from) {
  final interval = loop.interval;
  if (interval != null) return from.add(interval);
  return from.add(nextSelfPacedDelay(loop, ''));
}

/// Backoff schedule for a self-paced loop.
///
/// Returns [floor] when [unchangedStreak] is zero or negative, otherwise
/// doubles the floor per unchanged tick up to [ceiling].
Duration nextSelfPacedDelay(
  SessionLoop loop,
  String latestReply, {
  Duration floor = const Duration(minutes: 1),
  Duration ceiling = const Duration(minutes: 15),
  int unchangedStreak = 0,
}) {
  if (unchangedStreak <= 0) return floor;
  final floorUs = floor.inMicroseconds;
  final ceilingUs = ceiling.inMicroseconds;
  if (floorUs <= 0) return floor;
  var delay = floorUs;
  for (var i = 0; i < unchangedStreak; i++) {
    if (delay >= ceilingUs) {
      delay = ceilingUs;
      break;
    }
    delay *= 2;
    if (delay >= ceilingUs) {
      delay = ceilingUs;
      break;
    }
  }
  if (delay > ceilingUs) delay = ceilingUs;
  return Duration(microseconds: delay);
}
