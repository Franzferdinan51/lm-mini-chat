import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';

void main() {
  late Directory tempDir;
  late NotebookService service;
  final fixedNow = DateTime(2026, 12, 30, 14, 5);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lm_notebook_test_');
    service = NotebookService(
      directoryProvider: () async => tempDir,
      now: () => fixedNow,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('NotebookService notes', () {
    test('appends timestamped entries to today and reads them back', () async {
      await service.appendNote('First note');
      await service.appendNote(
        'Second note',
        at: DateTime(2026, 12, 30, 16, 30),
      );

      final doc = await service.readNote('today');
      expect(doc.date, '2026-12-30');
      expect(doc.file, 'notes/2026-12-30.md');
      expect(doc.content, contains('# Notes for 2026-12-30'));
      expect(doc.content, contains('- [14:05] First note'));
      expect(doc.content, contains('- [16:30] Second note'));

      final path = File('${tempDir.path}/notebook/notes/2026-12-30.md');
      expect(await path.exists(), isTrue);
    });

    test('supports a specific date and lists notes newest first', () async {
      await service.appendNote('Older note', date: '2026-12-28');
      await service.writeNote('2026-12-29', 'A note with a long first line');
      await service.appendNote('Today note');

      final notes = await service.listNotes(limit: 2);
      expect(notes.map((note) => note.date), ['2026-12-30', '2026-12-29']);
      expect(notes.first.preview, 'Today note');
      expect(notes[1].preview, 'A note with a long first line');
    });

    test('writeNote trims, replaces and removes empty notes', () async {
      await service.writeNote('2026-12-30', '  Edited content\r\n');
      expect(
        (await service.readNote('2026-12-30')).content,
        'Edited content\n',
      );

      await service.writeNote('2026-12-30', '   ');
      expect((await service.readNote('2026-12-30')).content, '');
    });

    test('rejects empty note text and invalid dates', () async {
      expect(
        () => service.appendNote('   '),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.appendNote('hello', date: '2026-02-30'),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.readNote('yesterday'),
        throwsA(isA<NotebookException>()),
      );
    });

    test('searchNotes ranks recent notes and matches skills', () async {
      await service.appendNote('Buy more coffee and tea', date: '2026-12-29');
      await service.appendNote('Coffee beans are running low');
      await service.saveSkill(
        name: 'coffee-guide',
        description: 'How to brew coffee',
        body: 'Use 18g coffee for 300ml water.',
      );

      final matches = await service.searchNotes('coffee');
      expect(matches.length, 3);
      expect(matches.first.file, 'notes/2026-12-30.md');
      expect(matches.first.text, contains('Coffee beans'));
      expect(matches[1].file, 'notes/2026-12-29.md');
      expect(matches[2].file, 'skill/coffee-guide');
    });
  });

  group('NotebookService skills', () {
    test('saves, lists, loads and deletes a Markdown skill', () async {
      final saved = await service.saveSkill(
        name: 'Plant Check',
        description: 'Inspect tent conditions before advising.',
        body: '# Plant Check\n\nRead the sensors first.',
      );
      expect(saved.slug, 'plant-check');

      final file = File('${tempDir.path}/notebook/skills/plant-check/SKILL.md');
      expect(await file.exists(), isTrue);
      final raw = await file.readAsString();
      expect(raw, startsWith('---\nname: Plant Check\n'));
      expect(raw, contains('description: Inspect tent conditions'));

      final skills = await service.listSkills();
      expect(skills.single.name, 'Plant Check');
      expect(
        skills.single.description,
        'Inspect tent conditions before advising.',
      );

      final loaded = await service.loadSkill('Plant Check');
      expect(loaded?.body, contains('Read the sensors first.'));
      expect(loaded?.slug, 'plant-check');

      await service.deleteSkill('plant-check');
      expect(await service.listSkills(), isEmpty);
      expect(await service.loadSkill('Plant Check'), isNull);
    });

    test('loads by slug and builds the on-demand catalog prompt', () async {
      await service.saveSkill(
        name: 'Meeting Notes',
        description: 'Turn scratchpad text into decisions.',
        body: 'Extract summary and action items.',
      );
      final loaded = await service.loadSkill('meeting-notes');
      expect(loaded?.name, 'Meeting Notes');

      final catalog = await service.skillCatalogPrompt();
      expect(catalog, contains('## Skills (on demand)'));
      expect(
        catalog,
        contains('- Meeting Notes: Turn scratchpad text into decisions.'),
      );
    });

    test('validates skill fields and rejects path traversal', () async {
      expect(
        () => service.saveSkill(name: ' ', description: 'desc', body: 'body'),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.saveSkill(
          name: 'name',
          description: 'x' * (maxSkillDescriptionChars + 1),
          body: 'body',
        ),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.saveSkill(
          name: 'name',
          description: 'desc',
          body: 'x' * (maxSkillBodyChars + 1),
        ),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.deleteSkill('../notes'),
        throwsA(isA<NotebookException>()),
      );
    });

    test('parses folded YAML frontmatter blocks', () {
      final parsed = parseNotebookSkill(
        '---\n'
        'name: "Quoted Name"\n'
        'description: >\n'
        '  A long description\n'
        '  folded onto one line.\n'
        '---\n'
        '\n'
        'Body here.',
        fallbackName: 'quoted-name',
      );
      expect(parsed?.name, 'Quoted Name');
      expect(parsed?.description, 'A long description folded onto one line.');
      expect(parsed?.body, 'Body here.');
    });

    test('starter templates are valid and loadable', () async {
      for (final template in starterNotebookSkills) {
        await service.saveSkill(
          slug: template.slug,
          name: template.name,
          description: template.description,
          body: template.body,
        );
      }
      expect((await service.listSkills()).length, starterNotebookSkills.length);
      expect(starterNotebookSkills.length, greaterThanOrEqualTo(8));
      expect(
        (await service.loadSkill('meeting-notes'))?.body,
        contains('Summary'),
      );
      expect(await service.loadSkill('research-brief'), isNotNull);
      expect(await service.loadSkill('trip-planner'), isNotNull);
    });
  });

  group('NotebookService reflections', () {
    test(
      'appendNoteSection keeps earlier entries and adds a heading',
      () async {
        await service.appendNote('Earlier thought');
        final result = await service.appendNoteSection(
          'Reflection',
          lines: const [
            '- Covered the release plan',
            '- Decided to ship Friday',
          ],
          at: DateTime(2026, 12, 30, 18, 45),
        );

        expect(result.file, 'notes/2026-12-30.md');
        expect(result.entry, '## Reflection — 18:45');
        final doc = await service.readNote('today');
        expect(doc.content, contains('- [14:05] Earlier thought'));
        expect(doc.content, contains('## Reflection — 18:45'));
        expect(doc.content, contains('- Decided to ship Friday'));
      },
    );

    test('appendNoteSection rejects empty heading or empty lines', () async {
      expect(
        () => service.appendNoteSection('   ', lines: const ['- one']),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.appendNoteSection('Reflection', lines: const ['  ']),
        throwsA(isA<NotebookException>()),
      );
    });
  });

  group('NotebookService reminders', () {
    test('appends structured and free-form reminders', () async {
      await service.appendReminder('Call the supplier');
      await service.appendReminder('Send invoice', due: '@2026-12-30 15:00');
      await service.appendReminder('Book flight', due: 'next week');

      final raw = await service.readRemindersDocument();
      expect(raw, contains('- [ ] Call the supplier'));
      expect(raw, contains('- [ ] Send invoice @2026-12-30 15:00'));
      expect(raw, contains('- [ ] Book flight (due: next week)'));

      final reminders = await service.listReminders();
      expect(reminders.length, 3);
      expect(reminders.first.task, 'Send invoice');
      expect(reminders.first.dueAt, DateTime(2026, 12, 30, 15));
      expect(reminders.last.dueLabel, 'next week');
      expect(reminders.last.dueAt, isNull);
    });

    test('rejects empty or invalid reminder input', () async {
      expect(
        () => service.appendReminder('   '),
        throwsA(isA<NotebookException>()),
      );
      expect(
        () => service.appendReminder('Thing', due: '2026-02-30 10:00'),
        throwsA(isA<NotebookException>()),
      );
    });

    test(
      'completes, reopens, refuses ambiguous matches, clears done',
      () async {
        await service.appendReminder('Water plants');
        await service.appendReminder('Water outdoor plants');

        final ambiguous = await service.setReminderCompleted('Water');
        expect(ambiguous.status, ReminderMutationStatus.ambiguous);
        expect(ambiguous.matches.length, 2);

        final done = await service.setReminderCompleted('Water plants');
        expect(done.status, ReminderMutationStatus.updated);
        expect(done.entry, contains('- [x] Water plants'));

        final unchanged = await service.setReminderCompleted('Water plants');
        expect(unchanged.status, ReminderMutationStatus.unchanged);

        final missing = await service.setReminderCompleted('Nothing here');
        expect(missing.status, ReminderMutationStatus.notFound);

        final reopened = await service.setReminderCompleted(
          'Water plants',
          done: false,
        );
        expect(reopened.status, ReminderMutationStatus.updated);
        expect(reopened.entry, contains('- [ ] Water plants'));

        await service.setReminderCompleted('Water plants');
        final cleared = await service.clearCompletedReminders();
        expect(cleared, 1);
        expect((await service.listReminders()).length, 1);
      },
    );

    test('snoozes an overdue reminder from now and caps minutes', () async {
      await service.appendReminder('Pay bill', due: '2026-12-30 09:00');

      final snoozed = await service.snoozeReminder(
        'Pay bill',
        minutes: 15,
        now: fixedNow,
      );
      expect(snoozed.status, ReminderMutationStatus.snoozed);
      expect(snoozed.dueLabel, '2026-12-30 14:20');
      expect(snoozed.entry, contains('@2026-12-30 14:20'));

      final capped = await service.snoozeReminder(
        'Pay bill',
        minutes: 100000,
        now: fixedNow,
      );
      expect(capped.status, ReminderMutationStatus.snoozed);
      expect(capped.dueLabel, '2027-01-06 14:20');
      expect(await service.dueReminders(fixedNow), isEmpty);
    });

    test('removes a reminder and refuses ambiguous removal', () async {
      await service.appendReminder('Buy milk');
      await service.appendReminder('Buy milk and bread');

      final ambiguous = await service.removeReminder('milk');
      expect(ambiguous.status, ReminderMutationStatus.ambiguous);
      expect(ambiguous.matches.length, 2);

      final removed = await service.removeReminder('Buy milk and bread');
      expect(removed.status, ReminderMutationStatus.removed);
      expect((await service.listReminders()).length, 1);
      expect((await service.listReminders()).single.task, 'Buy milk');
    });

    test('tracks due reminders once and builds prompt context', () async {
      await service.appendReminder('Overdue task', due: '2026-12-30 09:00');
      await service.appendReminder('Later task', due: '2026-12-30 18:00');
      await service.appendReminder('Someday task');

      final first = await service.takeNewlyDueReminders(fixedNow);
      expect(first.map((r) => r.task), ['Overdue task']);
      final second = await service.takeNewlyDueReminders(fixedNow);
      expect(second, isEmpty);

      final prompt = await service.remindersPrompt(now: fixedNow);
      expect(prompt, contains('## Reminders (REMINDERS.md)'));
      expect(prompt, contains('Overdue task'));
      expect(prompt, contains('overdue'));
      expect(prompt, contains('Later task'));
      expect(prompt, isNot(contains('Someday task (')));

      final results = await service.searchNotes('overdue');
      expect(results.any((m) => m.file == 'REMINDERS.md'), isTrue);
      expect(results.first.line, greaterThan(0));
    });

    test('remindersPrompt is empty when no active reminders exist', () async {
      await service.appendReminder('Done task');
      await service.setReminderCompleted('Done task');
      expect(await service.remindersPrompt(now: fixedNow), isEmpty);
    });
  });
}
