import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/attachment_service.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/moa_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MoaPreset', () {
    test(
      'normalizes reference model ids: trim, dedupe, drop empties, cap 4',
      () {
        final preset = MoaPreset(
          id: 'p1',
          name: 'Mix',
          referenceModelIds: const [
            ' model-a ',
            '',
            '   ',
            'model-b',
            'model-a',
            'model-c',
            'model-d',
            'model-e',
          ],
        );
        expect(preset.referenceModelIds, [
          'model-a',
          'model-b',
          'model-c',
          'model-d',
        ]);
        expect(
          () => preset.referenceModelIds.add('model-z'),
          throwsUnsupportedError,
        );
      },
    );

    test('copyWith updates, clears aggregator and temperature', () {
      final base = MoaPreset(
        id: 'p1',
        name: 'Mix',
        referenceModelIds: const ['a'],
        aggregatorModelId: 'agg',
        referenceTemperature: 0.2,
      );
      final updated = base.copyWith(
        name: 'Better mix',
        referenceModelIds: const ['x', 'x', 'y'],
        referenceTemperature: 0.5,
      );
      expect(updated.id, 'p1');
      expect(updated.name, 'Better mix');
      expect(updated.referenceModelIds, ['x', 'y']);
      expect(updated.aggregatorModelId, 'agg');
      expect(updated.referenceTemperature, 0.5);

      final cleared = base.copyWith(
        clearAggregator: true,
        clearReferenceTemperature: true,
      );
      expect(cleared.aggregatorModelId, isNull);
      expect(cleared.referenceTemperature, isNull);
      expect(cleared.name, 'Mix');
    });

    test('toJson/fromJson round-trip and tolerance for malformed maps', () {
      final preset = MoaPreset(
        id: 'p1',
        name: 'Mix',
        referenceModelIds: const ['a', 'b'],
        aggregatorModelId: 'agg',
        referenceTemperature: 0.3,
      );
      final json = preset.toJson();
      expect(json['id'], 'p1');
      expect(json['name'], 'Mix');
      expect(json['referenceModelIds'], ['a', 'b']);

      final round = MoaPreset.fromJson(json)!;
      expect(round.id, 'p1');
      expect(round.name, 'Mix');
      expect(round.referenceModelIds, ['a', 'b']);
      expect(round.aggregatorModelId, 'agg');
      expect(round.referenceTemperature, 0.3);

      final noModels = MoaPreset.fromJson({'id': 'x', 'name': 'N'})!;
      expect(noModels.referenceModelIds, isEmpty);
      expect(noModels.aggregatorModelId, isNull);
      expect(noModels.referenceTemperature, isNull);

      final messy = MoaPreset.fromJson({
        'id': ' x ',
        'name': ' N ',
        'referenceModelIds': ['a', 7, ' a ', '', 'b', 'c', 'd', 'e'],
        'aggregatorModelId': '   ',
        'referenceTemperature': 'hot',
      })!;
      expect(messy.id, 'x');
      expect(messy.name, 'N');
      expect(messy.referenceModelIds, ['a', 'b', 'c', 'd']);
      expect(messy.aggregatorModelId, isNull);
      expect(messy.referenceTemperature, isNull);

      expect(MoaPreset.fromJson({}), isNull);
      expect(MoaPreset.fromJson({'id': 'x'}), isNull);
      expect(MoaPreset.fromJson({'name': 'N'}), isNull);
      expect(MoaPreset.fromJson({'id': ' ', 'name': 'N'}), isNull);
    });
  });

  group('MoaPresetStore inMemory', () {
    test('saves, lists in order, and upserts by id', () async {
      final store = MoaPresetStore(inMemory: true);
      expect(await store.list(), isEmpty);

      await store.save(
        MoaPreset(id: 'p1', name: 'First', referenceModelIds: const ['a', 'b']),
      );
      await store.save(
        MoaPreset(
          id: 'p2',
          name: 'Second',
          referenceModelIds: const ['c'],
          aggregatorModelId: 'agg',
          referenceTemperature: 0.1,
        ),
      );

      var presets = await store.list();
      expect(presets.map((p) => p.id), ['p1', 'p2']);
      expect(presets.last.aggregatorModelId, 'agg');
      expect(presets.last.referenceTemperature, 0.1);

      await store.save(
        MoaPreset(
          id: 'p1',
          name: 'First updated',
          referenceModelIds: const ['z'],
        ),
      );
      presets = await store.list();
      expect(presets, hasLength(2));
      expect(presets.first.id, 'p1');
      expect(presets.first.name, 'First updated');
      expect(presets.first.referenceModelIds, ['z']);
    });

    test('save with empty id generates a stored id', () async {
      final store = MoaPresetStore(inMemory: true);
      await store.save(
        MoaPreset(id: '  ', name: 'No id', referenceModelIds: const ['a']),
      );
      await store.save(
        MoaPreset(id: '', name: 'Also no id', referenceModelIds: const ['b']),
      );
      final presets = await store.list();
      expect(presets, hasLength(2));
      expect(presets.every((p) => p.id.trim().isNotEmpty), isTrue);
      expect(presets[0].id == presets[1].id, isFalse);
    });

    test('active preset id reads, writes, clears on empty or null', () async {
      final store = MoaPresetStore(inMemory: true);
      expect(await store.readActivePresetId(), isNull);

      await store.writeActivePresetId('p1');
      expect(await store.readActivePresetId(), 'p1');

      await store.writeActivePresetId('  ');
      expect(await store.readActivePresetId(), isNull);

      await store.writeActivePresetId('p2');
      await store.writeActivePresetId(null);
      expect(await store.readActivePresetId(), isNull);
    });

    test('delete removes preset and clears matching active id only', () async {
      final store = MoaPresetStore(inMemory: true);
      await store.save(
        MoaPreset(id: 'p1', name: 'One', referenceModelIds: const ['a']),
      );
      await store.save(
        MoaPreset(id: 'p2', name: 'Two', referenceModelIds: const ['b']),
      );
      await store.writeActivePresetId('p1');

      await store.delete('p2');
      expect((await store.list()).map((p) => p.id), ['p1']);
      expect(await store.readActivePresetId(), 'p1');

      await store.delete('p1');
      expect(await store.list(), isEmpty);
      expect(await store.readActivePresetId(), isNull);

      await store.delete('missing');
      expect(await store.list(), isEmpty);
    });

    test('inMemory stores do not leak state across instances', () async {
      final first = MoaPresetStore(inMemory: true);
      await first.save(
        MoaPreset(id: 'p1', name: 'One', referenceModelIds: const ['a']),
      );
      expect(await first.list(), hasLength(1));

      final second = MoaPresetStore(inMemory: true);
      expect(await second.list(), isEmpty);
      expect(await second.readActivePresetId(), isNull);
    });
  });

  group('MoaPresetStore secure storage', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
    });

    test('persists presets and active id across store instances', () async {
      final store = MoaPresetStore();
      await store.save(
        MoaPreset(
          id: 'p1',
          name: 'Persisted',
          referenceModelIds: const ['a', 'b'],
          aggregatorModelId: 'agg',
          referenceTemperature: 0.4,
        ),
      );
      await store.writeActivePresetId('p1');

      final fresh = MoaPresetStore();
      final presets = await fresh.list();
      expect(presets, hasLength(1));
      expect(presets.single.id, 'p1');
      expect(presets.single.referenceModelIds, ['a', 'b']);
      expect(presets.single.aggregatorModelId, 'agg');
      expect(presets.single.referenceTemperature, 0.4);
      expect(await fresh.readActivePresetId(), 'p1');

      const storage = FlutterSecureStorage();
      expect(await storage.read(key: MoaPresetStore.presetsKey), isNotNull);
      expect(await storage.read(key: MoaPresetStore.activePresetKey), 'p1');

      await fresh.writeActivePresetId(null);
      expect(await storage.read(key: MoaPresetStore.activePresetKey), isNull);
    });

    test('corrupt stored JSON is tolerated as an empty list', () async {
      FlutterSecureStorage.setMockInitialValues({
        MoaPresetStore.presetsKey: 'not json',
        MoaPresetStore.activePresetKey: '   ',
      });
      final store = MoaPresetStore();
      expect(await store.list(), isEmpty);
      expect(await store.readActivePresetId(), isNull);

      FlutterSecureStorage.setMockInitialValues({
        MoaPresetStore.presetsKey: '{"not": "a list"}',
      });
      expect(await MoaPresetStore().list(), isEmpty);
    });

    test('bad entries inside the stored list are skipped', () async {
      FlutterSecureStorage.setMockInitialValues({
        MoaPresetStore.presetsKey:
            '[{"id":"ok","name":"Good","referenceModelIds":["a"]},'
            '"oops",{"id":"","name":"Bad"},{"name":"No id"}]',
      });
      final presets = await MoaPresetStore().list();
      expect(presets, hasLength(1));
      expect(presets.single.id, 'ok');
      expect(presets.single.referenceModelIds, ['a']);
    });
  });

  group('filterConversationForMoa', () {
    const attachment = ChatAttachment(
      path: '/tmp/image.png',
      kind: AttachmentKind.image,
      mimeType: 'image/png',
      name: 'image.png',
    );

    test('keeps only user and assistant turns and strips attachments', () {
      final messages = [
        const ChatMessage(role: ChatRole.system, content: 'You are helpful.'),
        const ChatMessage(
          role: ChatRole.user,
          content: '  Hello there',
          attachments: [attachment],
        ),
        const ChatMessage(
          role: ChatRole.assistant,
          content: 'Hi!',
          attachments: [attachment],
        ),
      ];
      final filtered = filterConversationForMoa(messages);
      expect(filtered, hasLength(2));
      expect(filtered[0].role, ChatRole.user);
      expect(filtered[0].content, '  Hello there');
      expect(filtered[0].attachments, isEmpty);
      expect(filtered[1].role, ChatRole.assistant);
      expect(filtered[1].content, 'Hi!');
      expect(filtered[1].attachments, isEmpty);
      expect(filtered.any((m) => m.role == ChatRole.system), isFalse);
    });

    test('drops MCP pseudo-tool messages but keeps normal mentions', () {
      final messages = [
        const ChatMessage(
          role: ChatRole.user,
          content: 'MCP tool result for server: {"ok":true}',
        ),
        const ChatMessage(
          role: ChatRole.assistant,
          content: 'mcp tool call search {"q":"x"}',
        ),
        const ChatMessage(
          role: ChatRole.assistant,
          content: '  MCP Tool Call uppercase prefix',
        ),
        const ChatMessage(
          role: ChatRole.user,
          content: 'This mentions MCP tool call mid-sentence and stays.',
        ),
        const ChatMessage(role: ChatRole.assistant, content: 'Normal reply'),
      ];
      final filtered = filterConversationForMoa(messages);
      expect(filtered.map((m) => m.content), [
        'This mentions MCP tool call mid-sentence and stays.',
        'Normal reply',
      ]);
      expect(filterConversationForMoa(const []), isEmpty);
    });
  });

  group('buildMoaReferenceMessages', () {
    test('filters history, appends advisor pass prompt, no system message', () {
      final conversation = [
        const ChatMessage(role: ChatRole.system, content: 'system rules'),
        const ChatMessage(role: ChatRole.user, content: 'Question one'),
        const ChatMessage(role: ChatRole.assistant, content: 'Answer one'),
        const ChatMessage(
          role: ChatRole.user,
          content: 'MCP tool result for x: y',
        ),
      ];
      final result = buildMoaReferenceMessages(
        conversation: conversation,
        userPrompt: 'What now?',
      );
      expect(result, hasLength(3));
      expect(result[0].content, 'Question one');
      expect(result[1].content, 'Answer one');
      expect(result[2].role, ChatRole.user);
      expect(
        result[2].content,
        'What now?\n\n(Independent advisor pass: give your own careful '
        'analysis, surface pitfalls and concrete recommendations. Do not ask '
        'clarifying questions; provide your best direct analysis.)',
      );
      expect(result.any((m) => m.role == ChatRole.system), isFalse);
      expect(conversation, hasLength(4));
    });

    test('works with empty history', () {
      final result = buildMoaReferenceMessages(
        conversation: const [],
        userPrompt: 'Only prompt',
      );
      expect(result, hasLength(1));
      expect(result.single.role, ChatRole.user);
      expect(result.single.content, startsWith('Only prompt\n\n(Independent'));
    });
  });

  group('buildMoaAdvisorContext', () {
    test('returns empty string when no outputs or all outputs blank', () {
      expect(
        buildMoaAdvisorContext(userPrompt: 'Q', referenceOutputs: const {}),
        isEmpty,
      );
      expect(
        buildMoaAdvisorContext(
          userPrompt: 'Q',
          referenceOutputs: const {'a': '', 'b': '   \n'},
        ),
        isEmpty,
      );
    });

    test('renders heading, instruction, and advisor sections in order', () {
      final context = buildMoaAdvisorContext(
        userPrompt: 'Should we ship?',
        referenceOutputs: const {
          'model-a': 'Ship it.',
          'model-b': '',
          'model-c': 'Wait for tests.',
        },
      );
      expect(context, startsWith('## Independent advisor perspectives\n\n'));
      expect(context, contains('consulted in parallel'));
      expect(context, contains('Weigh their perspectives critically'));
      expect(context, contains('synthesize one strong answer'));
      expect(context, contains('Do not merely list the advisor outputs'));
      expect(context, contains('Should we ship?'));
      expect(context, contains('### Advisor: model-a\nShip it.'));
      expect(context, contains('### Advisor: model-c\nWait for tests.'));
      expect(context, isNot(contains('### Advisor: model-b')));
      expect(
        context.indexOf('### Advisor: model-a'),
        lessThan(context.indexOf('### Advisor: model-c')),
      );
      expect(
        context,
        contains('### Advisor: model-a\nShip it.\n\n### Advisor: model-c'),
      );
    });
  });
}
