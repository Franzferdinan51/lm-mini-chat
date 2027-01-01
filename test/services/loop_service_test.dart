import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/loop_service.dart';

void main() {
  final anchor = DateTime.utc(2026, 1, 1, 12, 0, 0);

  group('loopReplyIsComplete', () {
    test('detects LOOP_COMPLETE only as a trimmed standalone line', () {
      expect(loopReplyIsComplete('LOOP_COMPLETE'), isTrue);
      expect(loopReplyIsComplete('work done\n  LOOP_COMPLETE  \nmore'), isTrue);
      expect(loopReplyIsComplete('LOOP_COMPLETE\r\n'), isTrue);
      expect(loopReplyIsComplete('LOOP_COMPLETE!'), isFalse);
      expect(loopReplyIsComplete('almost LOOP_COMPLETE here'), isFalse);
      expect(loopReplyIsComplete('loop_complete'), isFalse);
      expect(loopReplyIsComplete('LOOP_COMPLETE LOOP_COMPLETE'), isFalse);
      expect(loopReplyIsComplete(''), isFalse);
    });
  });

  group('digestLoopReply', () {
    test('normalizes digits, timestamps, punctuation and whitespace', () {
      expect(digestLoopReply('Done at 12:30:45!'), 'done at');
      expect(
        digestLoopReply('Progress: 5 items, 2026-01-01T12:30:00Z.'),
        'progress items',
      );
      expect(
        digestLoopReply('Progress: 9 items, 2026-01-02T08:15:00Z.'),
        'progress items',
      );
      expect(digestLoopReply('  SAME!!!  '), digestLoopReply('same'));
      expect(digestLoopReply('step 1 ... step 2'), isNot(contains('1')));
      expect(digestLoopReply(''), isEmpty);
    });
  });

  group('SessionLoop state', () {
    test('cadenceLabel formats compact fixed intervals and self-paced', () {
      const selfPaced = SessionLoop(prompt: 'p');
      expect(selfPaced.cadenceLabel, 'self-paced');
      expect(
        const SessionLoop(
          prompt: 'p',
          interval: Duration(seconds: 30),
        ).cadenceLabel,
        'every 30s',
      );
      expect(
        const SessionLoop(
          prompt: 'p',
          interval: Duration(minutes: 5),
        ).cadenceLabel,
        'every 5m',
      );
      expect(
        const SessionLoop(
          prompt: 'p',
          interval: Duration(minutes: 90),
        ).cadenceLabel,
        'every 1.5h',
      );
      expect(
        const SessionLoop(
          prompt: 'p',
          interval: Duration(days: 2),
        ).cadenceLabel,
        'every 2d',
      );
      expect(
        const SessionLoop(
          prompt: 'p',
          interval: Duration(milliseconds: 1500),
        ).cadenceLabel,
        'every 1.5s',
      );
    });

    test('nextRunAt, remainingAt and isDueAt respect schedule and pause', () {
      final due = SessionLoop(
        prompt: 'p',
        interval: const Duration(minutes: 5),
        nextRunAtIso: anchor.add(const Duration(minutes: 5)).toIso8601String(),
      );
      expect(due.nextRunAt, anchor.add(const Duration(minutes: 5)));
      expect(due.remainingAt(anchor), const Duration(minutes: 5));
      expect(
        due.remainingAt(anchor.add(const Duration(minutes: 6))),
        const Duration(minutes: -1),
      );
      expect(
        due.isDueAt(anchor.add(const Duration(minutes: 4, seconds: 59))),
        isFalse,
      );
      expect(due.isDueAt(anchor.add(const Duration(minutes: 5))), isTrue);
      expect(due.isDueAt(anchor.add(const Duration(minutes: 6))), isTrue);

      final paused = due.copyWith(paused: true);
      expect(paused.isDueAt(anchor.add(const Duration(minutes: 10))), isFalse);

      const unscheduled = SessionLoop(prompt: 'p');
      expect(unscheduled.nextRunAt, isNull);
      expect(unscheduled.remainingAt(anchor), isNull);
      expect(unscheduled.isDueAt(anchor), isFalse);
      expect(
        const SessionLoop(prompt: 'p', nextRunAtIso: 'not-a-date').nextRunAt,
        isNull,
      );
    });

    test('copyWith updates values and honours clear flags', () {
      final base = SessionLoop(
        prompt: 'check',
        interval: const Duration(minutes: 5),
        maxRuns: 3,
        runLater: true,
        untilCondition: 'tests pass',
        forever: false,
        paused: false,
        ticksFired: 2,
        nextRunAtIso: anchor.toIso8601String(),
        lastDigest: 'done',
      );
      final updated = base.copyWith(
        prompt: 'review',
        ticksFired: 4,
        paused: true,
      );
      expect(updated.prompt, 'review');
      expect(updated.ticksFired, 4);
      expect(updated.paused, isTrue);
      expect(updated.interval, const Duration(minutes: 5));
      expect(updated.maxRuns, 3);
      expect(updated.runLater, isTrue);
      expect(updated.untilCondition, 'tests pass');
      expect(updated.nextRunAtIso, anchor.toIso8601String());
      expect(updated.lastDigest, 'done');

      final cleared = base.copyWith(
        clearInterval: true,
        clearMaxRuns: true,
        clearUntil: true,
        clearNextRun: true,
        lastDigest: 'x',
      );
      expect(cleared.interval, isNull);
      expect(cleared.maxRuns, isNull);
      expect(cleared.untilCondition, isNull);
      expect(cleared.nextRunAtIso, isNull);
      expect(cleared.lastDigest, 'x');
      expect(cleared.prompt, 'check');
    });

    test('toJson/fromJson round-trips and rejects invalid data', () {
      final original = SessionLoop(
        prompt: 'check',
        interval: const Duration(minutes: 5),
        maxRuns: 3,
        runLater: true,
        untilCondition: 'tests pass',
        forever: false,
        paused: true,
        ticksFired: 2,
        nextRunAtIso: anchor.toIso8601String(),
        lastDigest: 'digest',
      );
      final json = original.toJson();
      expect(json['intervalMs'], 300000);
      expect(json['prompt'], 'check');
      expect(json['runLater'], isTrue);

      final round = SessionLoop.fromJson(json)!;
      expect(round.prompt, 'check');
      expect(round.interval, const Duration(minutes: 5));
      expect(round.maxRuns, 3);
      expect(round.runLater, isTrue);
      expect(round.untilCondition, 'tests pass');
      expect(round.forever, isFalse);
      expect(round.paused, isTrue);
      expect(round.ticksFired, 2);
      expect(round.nextRunAtIso, anchor.toIso8601String());
      expect(round.lastDigest, 'digest');

      final selfPaced = SessionLoop.fromJson(
        const SessionLoop(prompt: 'p').toJson(),
      )!;
      expect(selfPaced.interval, isNull);

      final minimal = SessionLoop.fromJson({'prompt': 'only prompt'})!;
      expect(minimal.interval, isNull);
      expect(minimal.maxRuns, isNull);
      expect(minimal.runLater, isFalse);
      expect(minimal.untilCondition, isNull);
      expect(minimal.forever, isFalse);
      expect(minimal.paused, isFalse);
      expect(minimal.ticksFired, 0);
      expect(minimal.nextRunAtIso, isNull);
      expect(minimal.lastDigest, '');

      expect(SessionLoop.fromJson({}), isNull);
      expect(SessionLoop.fromJson({'prompt': '   '}), isNull);
      expect(SessionLoop.fromJson({'prompt': 'x', 'intervalMs': 999}), isNull);
      expect(
        SessionLoop.fromJson({'prompt': 'x', 'intervalMs': '5000'}),
        isNull,
      );
      expect(SessionLoop.fromJson({'prompt': 'x', 'intervalMs': -5}), isNull);
      expect(
        SessionLoop.fromJson({'prompt': 'x', 'intervalMs': 1000})!.interval,
        const Duration(seconds: 1),
      );
    });
  });

  group('parseLoopCommand control actions', () {
    test('empty, status and show return status with Markdown guidance', () {
      for (final args in ['', '   ', 'status', 'show', 'STATUS extra']) {
        final parsed = parseLoopCommand(args);
        expect(parsed.action, 'status', reason: args);
        expect(parsed.loop, isNull);
        expect(parsed.message, contains('- '));
        expect(parsed.message, contains('\n'));
      }
    });

    test(
      'pause, resume, unpause, stop, off and clear are case-insensitive',
      () {
        expect(parseLoopCommand('pause').action, 'pause');
        expect(parseLoopCommand('PAUSE now').action, 'pause');
        expect(parseLoopCommand('pause').message, contains('`/loop resume`'));

        expect(parseLoopCommand('resume').action, 'resume');
        expect(parseLoopCommand('unpause').action, 'resume');
        expect(parseLoopCommand('resume').message, contains('`/loop pause`'));

        expect(parseLoopCommand('stop').action, 'stop');
        expect(parseLoopCommand('off').action, 'stop');
        expect(parseLoopCommand('CLEAR').action, 'stop');
        expect(parseLoopCommand('stop').message, contains('/loop'));
        expect(parseLoopCommand('stop').loop, isNull);
      },
    );
  });

  group('parseLoopCommand start', () {
    test('fixed interval parses prompt, schedule and summary message', () {
      final parsed = parseLoopCommand('5m check the build', now: anchor);
      expect(parsed.action, 'start');
      final loop = parsed.loop!;
      expect(loop.prompt, 'check the build');
      expect(loop.interval, const Duration(minutes: 5));
      expect(loop.maxRuns, isNull);
      expect(loop.runLater, isFalse);
      expect(loop.forever, isFalse);
      expect(loop.paused, isFalse);
      expect(loop.ticksFired, 0);
      expect(loop.untilCondition, isNull);
      expect(
        loop.nextRunAtIso,
        anchor.add(const Duration(minutes: 5)).toIso8601String(),
      );
      expect(parsed.message, contains('- Cadence: every 5m'));
      expect(parsed.message, contains('- Run cap: until backstop'));
      expect(parsed.message, contains('- Prompt: check the build'));
      expect(parsed.message, contains('/loop stop'));
    });

    test('interval formats: every, decimals, combined, long units', () {
      final every = parseLoopCommand(
        'every 10 minutes water plants',
        now: anchor,
      );
      expect(every.action, 'start');
      expect(every.loop!.interval, const Duration(minutes: 10));
      expect(every.loop!.prompt, 'water plants');

      final hours = parseLoopCommand('every 1.5h check the tent', now: anchor);
      expect(hours.loop!.interval, const Duration(minutes: 90));
      expect(hours.message, contains('every 1.5h'));

      final combined = parseLoopCommand('1h30m journal', now: anchor);
      expect(combined.loop!.interval, const Duration(minutes: 90));
      expect(combined.loop!.prompt, 'journal');

      final spaced = parseLoopCommand('1h 30m journal', now: anchor);
      expect(spaced.loop!.interval, const Duration(minutes: 90));

      final days = parseLoopCommand('2d cleanup', now: anchor);
      expect(days.loop!.interval, const Duration(days: 2));
      expect(days.message, contains('every 2d'));

      final seconds = parseLoopCommand('30s ping', now: anchor);
      expect(seconds.loop!.interval, const Duration(seconds: 30));
      expect(seconds.message, contains('every 30s'));
    });

    test('--later sets runLater for fixed and self-paced loops', () {
      final fixed = parseLoopCommand('5m check --later', now: anchor);
      expect(fixed.loop!.runLater, isTrue);
      expect(fixed.loop!.prompt, 'check');

      final selfPaced = parseLoopCommand('--later check inbox', now: anchor);
      expect(selfPaced.action, 'start');
      expect(selfPaced.loop!.interval, isNull);
      expect(selfPaced.loop!.runLater, isTrue);
      expect(selfPaced.loop!.prompt, 'check inbox');
      expect(
        selfPaced.loop!.nextRunAtIso,
        anchor.add(const Duration(minutes: 1)).toIso8601String(),
      );
    });

    test('self-paced without interval uses floor wakeup and label', () {
      final parsed = parseLoopCommand('check the garden', now: anchor);
      expect(parsed.action, 'start');
      final loop = parsed.loop!;
      expect(loop.interval, isNull);
      expect(loop.runLater, isFalse);
      expect(loop.prompt, 'check the garden');
      expect(loop.cadenceLabel, 'self-paced');
      expect(parsed.message, contains('- Cadence: self-paced'));
      expect(
        loop.nextRunAtIso,
        anchor.add(const Duration(minutes: 1)).toIso8601String(),
      );
    });

    test('minimum interval is five seconds', () {
      for (final args in ['3s check', '4.9s check', '0s check']) {
        final parsed = parseLoopCommand(args, now: anchor);
        expect(parsed.action, 'error', reason: args);
        expect(parsed.loop, isNull);
        expect(parsed.message, contains('at least 5 seconds'));
      }
      final ok = parseLoopCommand('5s check', now: anchor);
      expect(ok.action, 'start');
      expect(ok.loop!.interval, const Duration(seconds: 5));
    });

    test('invalid duration units error, unrelated digits stay in prompt', () {
      final bad = parseLoopCommand('5x check', now: anchor);
      expect(bad.action, 'error');
      expect(bad.message, contains('invalid interval unit "x"'));
      expect(bad.message, contains('/loop 5m check the deploy'));

      final bad2 = parseLoopCommand('every 5secx check', now: anchor);
      expect(bad2.action, 'error');
      expect(bad2.message, contains('invalid interval unit "secx"'));

      final promptText = parseLoopCommand('5 x check', now: anchor);
      expect(promptText.action, 'start');
      expect(promptText.loop!.interval, isNull);
      expect(promptText.loop!.prompt, '5 x check');
    });

    test('--times parses positive integers and rejects bad values', () {
      final parsed = parseLoopCommand('check tests --times 3', now: anchor);
      expect(parsed.action, 'start');
      expect(parsed.loop!.maxRuns, 3);
      expect(parsed.loop!.forever, isFalse);
      expect(parsed.message, contains('- Run cap: 3 runs'));

      final single = parseLoopCommand('check --times 1', now: anchor);
      expect(single.loop!.maxRuns, 1);
      expect(single.message, contains('- Run cap: 1 run'));

      for (final args in [
        'check --times 0',
        'check --times -2',
        'check --times abc',
        'check --times',
      ]) {
        final bad = parseLoopCommand(args, now: anchor);
        expect(bad.action, 'error', reason: args);
        expect(bad.loop, isNull);
        expect(bad.message, contains('--times'));
      }
    });

    test('--forever drops the run cap and mentions forever', () {
      final parsed = parseLoopCommand('check --forever', now: anchor);
      expect(parsed.action, 'start');
      expect(parsed.loop!.forever, isTrue);
      expect(parsed.loop!.maxRuns, isNull);
      expect(parsed.message, contains('- Run cap: forever'));
      expect(parsed.message, isNot(contains('until backstop')));
    });

    test('--until consumes condition words up to the next flag', () {
      final parsed = parseLoopCommand(
        '5m check the build --until tests pass --times 5',
        now: anchor,
      );
      expect(parsed.action, 'start');
      expect(parsed.loop!.prompt, 'check the build');
      expect(parsed.loop!.untilCondition, 'tests pass');
      expect(parsed.loop!.maxRuns, 5);
      expect(parsed.message, contains('- Stop condition: tests pass'));
      expect(parsed.message, contains('- Run cap: 5 runs'));

      final reversed = parseLoopCommand(
        '5m check --times 5 --until tests pass',
        now: anchor,
      );
      expect(reversed.action, 'start');
      expect(reversed.loop!.prompt, 'check');
      expect(reversed.loop!.maxRuns, 5);
      expect(reversed.loop!.untilCondition, 'tests pass');

      final noPrompt = parseLoopCommand(
        '5m --until tests pass --times 5',
        now: anchor,
      );
      expect(noPrompt.action, 'error');
      expect(noPrompt.message, contains('missing prompt'));

      final emptyUntil = parseLoopCommand('5m check --until', now: anchor);
      expect(emptyUntil.action, 'error');
      expect(emptyUntil.message, contains('--until'));

      final untilBeforeFlag = parseLoopCommand(
        '5m check --until --times 5',
        now: anchor,
      );
      expect(untilBeforeFlag.action, 'error');
      expect(untilBeforeFlag.message, contains('--until'));
    });

    test('flags can appear anywhere in any order', () {
      final laterFirst = parseLoopCommand('--later check tests', now: anchor);
      expect(laterFirst.action, 'start');
      expect(laterFirst.loop!.interval, isNull);
      expect(laterFirst.loop!.prompt, 'check tests');
      expect(laterFirst.loop!.runLater, isTrue);

      final mixed = parseLoopCommand(
        '1h --forever --until done --later review garden',
        now: anchor,
      );
      expect(mixed.action, 'start');
      final loop = mixed.loop!;
      expect(loop.interval, const Duration(hours: 1));
      expect(loop.forever, isTrue);
      expect(loop.untilCondition, 'done');
      expect(loop.runLater, isTrue);
      expect(loop.prompt, 'review garden');
      expect(mixed.message, contains('- Stop condition: done'));
    });

    test('missing prompt returns usage error', () {
      for (final args in ['5m', '--forever', '--later', '--until done']) {
        final parsed = parseLoopCommand(args, now: anchor);
        expect(parsed.action, 'error', reason: args);
        expect(parsed.loop, isNull);
        expect(parsed.message, contains('missing prompt'));
        expect(parsed.message, contains('Usage:'));
        expect(parsed.message, contains('/loop 5m check the deploy'));
      }
    });

    test('heartbeat commands never auto-start a loop', () {
      final parsed = parseLoopCommand(
        '5m check the build',
        fromHeartbeat: true,
        now: anchor,
      );
      expect(parsed.action, 'error');
      expect(parsed.loop, isNull);
      expect(parsed.message, contains('/heartbeat'));
      expect(parsed.message, contains('retired'));
      expect(
        parsed.message,
        contains('/loop <interval> <prompt> --later --forever'),
      );

      expect(parseLoopCommand('', fromHeartbeat: true).action, 'status');
      expect(parseLoopCommand('pause', fromHeartbeat: true).action, 'pause');
    });
  });

  group('wakeup scheduling', () {
    test(
      'computeNextWakeup uses interval for fixed and floor for self-paced',
      () {
        const fixed = SessionLoop(prompt: 'p', interval: Duration(minutes: 5));
        expect(
          computeNextWakeup(fixed, anchor),
          anchor.add(const Duration(minutes: 5)),
        );

        const selfPaced = SessionLoop(prompt: 'p');
        expect(
          computeNextWakeup(selfPaced, anchor),
          anchor.add(const Duration(minutes: 1)),
        );
      },
    );

    test('nextSelfPacedDelay doubles with unchanged streak and caps', () {
      const loop = SessionLoop(prompt: 'p');
      expect(nextSelfPacedDelay(loop, ''), const Duration(minutes: 1));
      expect(
        nextSelfPacedDelay(loop, '', unchangedStreak: -1),
        const Duration(minutes: 1),
      );
      expect(
        nextSelfPacedDelay(loop, '', unchangedStreak: 1),
        const Duration(minutes: 2),
      );
      expect(
        nextSelfPacedDelay(loop, '', unchangedStreak: 2),
        const Duration(minutes: 4),
      );
      expect(
        nextSelfPacedDelay(loop, '', unchangedStreak: 3),
        const Duration(minutes: 8),
      );
      expect(
        nextSelfPacedDelay(loop, '', unchangedStreak: 4),
        const Duration(minutes: 15),
      );
      expect(
        nextSelfPacedDelay(loop, '', unchangedStreak: 40),
        const Duration(minutes: 15),
      );

      expect(
        nextSelfPacedDelay(
          loop,
          '',
          floor: const Duration(seconds: 30),
          ceiling: const Duration(minutes: 5),
          unchangedStreak: 0,
        ),
        const Duration(seconds: 30),
      );
      expect(
        nextSelfPacedDelay(
          loop,
          '',
          floor: const Duration(seconds: 30),
          ceiling: const Duration(minutes: 5),
          unchangedStreak: 1,
        ),
        const Duration(minutes: 1),
      );
      expect(
        nextSelfPacedDelay(
          loop,
          '',
          floor: const Duration(seconds: 30),
          ceiling: const Duration(minutes: 5),
          unchangedStreak: 3,
        ),
        const Duration(minutes: 4),
      );
      expect(
        nextSelfPacedDelay(
          loop,
          '',
          floor: const Duration(seconds: 30),
          ceiling: const Duration(minutes: 5),
          unchangedStreak: 4,
        ),
        const Duration(minutes: 5),
      );
    });
  });

  test('LoopCommandParse constructor stores action, loop and message', () {
    const loop = SessionLoop(prompt: 'x');
    const parsed = LoopCommandParse(
      action: 'start',
      loop: loop,
      message: 'msg',
    );
    expect(parsed.action, 'start');
    expect(parsed.loop, loop);
    expect(parsed.message, 'msg');
  });
}
