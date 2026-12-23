import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/features/chat/chat_controller.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'dart:io';

import 'package:lm_mini_chat/features/chat/chat_screen.dart';
import 'package:lm_mini_chat/services/attachment_service.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/web_search_service.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/system_profiles.dart';
import 'package:lm_mini_chat/state/providers.dart';

import '../helpers.dart';
import '../widget_helpers.dart';

class _NoopPicker implements AttachmentPicker {
  @override
  Future<List<XFile>> pickImages() async => const [];
  @override
  Future<XFile?> pickCameraImage() async => null;
  @override
  Future<XFile?> pickVideo() async => null;
}

class _FakeAttachmentService extends AttachmentService {
  _FakeAttachmentService({this.images = const []})
      : super(
          picker: _NoopPicker(),
          directoryProvider: () async => Directory.systemTemp,
        );

  final List<ChatAttachment> images;

  @override
  Future<List<ChatAttachment>> pickImages() async => images;

  @override
  Future<ChatAttachment?> pickCameraImage() async =>
      images.isEmpty ? null : images.first;

  @override
  Future<ChatAttachment?> pickVideo() async => null;

  final List<ChatAttachment> deleted = [];

  @override
  Future<void> deleteFile(ChatAttachment attachment) async {
    deleted.add(attachment);
  }
}

void main() {
  setUp(enableSecureStorageMock);

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  group('empty state', () {
    testWidgets('shows welcome copy, model name, and suggestions',
        (tester) async {
      await pumpChatScreen(tester);
      expect(find.text('How can I help?'), findsOneWidget);
      expect(find.textContaining('test-model'), findsWidgets);
      expect(find.text('Explain a tricky concept simply'), findsOneWidget);
      expect(
        find.text('Private by design · chats stay on this device'),
        findsOneWidget,
      );
      expect(find.byTooltip('Send'), findsOneWidget);
    });

    testWidgets('empty chat survives a tiny landscape viewport with keyboard',
        (tester) async {
      tester.view.physicalSize = const Size(900, 360);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewInsets = const FakeViewPadding(bottom: 120);
      addTearDown(tester.view.reset);

      await pumpChatScreen(tester, engine: FakeEngine());
      await settle(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a suggestion fills the composer', (tester) async {
      await pumpChatScreen(tester);
      await tester.tap(find.text('Explain a tricky concept simply'));
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'Explain a tricky concept simply');
    });

    testWidgets('no active model shows the connect CTA and opens the picker',
        (tester) async {
      await pumpChatScreen(
        tester,
        models: const ServerModelsState(
          models: [
            ServerModel(id: 'alpha'),
            ServerModel(id: 'beta'),
          ],
        ),
      );
      expect(find.text('Connect to your own model'), findsOneWidget);
      await tester.tap(find.text('Choose a model'));
      await tester.pumpAndSettle();
      expect(find.text('Select model'), findsNWidgets(2));
      await tester.tap(find.text('beta'));
      await tester.pumpAndSettle();
    });
  });

  group('sending and streaming', () {
    testWidgets('send button is disabled until text is typed', (tester) async {
      await pumpChatScreen(tester);
      var button = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.arrow_upward_rounded));
      expect(button.onPressed, isNull);

      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();
      button = tester.widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.arrow_upward_rounded));
      expect(button.onPressed, isNotNull);
    });

    testWidgets('sending shows the user bubble and streams the reply',
        (tester) async {
      final engine = FakeEngine();
      final container = await pumpChatScreen(tester, engine: engine);

      await tester.enterText(find.byType(TextField), 'Hello there');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      expect(engine.requests, hasLength(1));
      expect(find.text('Hello there'), findsOneWidget);
      expect(find.byTooltip('Stop generating'), findsOneWidget);
      expect(
          find.text('Generating — new messages queue and send next; '
              'tap stop to keep the partial reply'),
          findsOneWidget);

      engine.emitContent('Hi!');
      await settle(tester);
      expect(find.textContaining('Hi!'), findsOneWidget);

      await engine.finish();
      await settle(tester);
      await settle(tester);

      expect(find.byTooltip('Stop generating'), findsNothing);
      expect(find.byTooltip('Send'), findsOneWidget);
      expect(find.byTooltip('Copy reply'), findsOneWidget);
      final state = container.read(chatControllerProvider);
      expect(state.messages.last.content, 'Hi!');
      expect(state.messages.last.isStreaming, isFalse);
    });

    testWidgets('stop button cancels and keeps the partial reply',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'Count');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      engine.emitContent('Partial');
      await settle(tester);
      await tester.tap(find.byTooltip('Stop generating'));
      await settle(tester);

      expect(engine.cancelCount, greaterThanOrEqualTo(1));
      expect(find.textContaining('Partial'), findsOneWidget);
      expect(find.byTooltip('Stop generating'), findsNothing);
    });

    testWidgets('reasoning streams live, then collapses into a Thinking tile',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'Think');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      engine.emitReasoning('step one');
      await settle(tester);
      expect(find.text('Thinking…'), findsOneWidget);
      expect(find.text('step one'), findsOneWidget);

      engine.emitContent('Done');
      await settle(tester);
      expect(find.text('Thinking'), findsOneWidget);
      // Reasoning is collapsed once the reply starts.
      expect(find.text('step one'), findsNothing);

      await tester.tap(find.text('Thinking'));
      await settle(tester);
      expect(find.text('step one'), findsOneWidget);

      await engine.finish();
      await settle(tester);
    });

    testWidgets('reasoning-only reply retries, then shows a clear error',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'Hard question');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      engine.emitReasoning('Long chain of thought with no answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);

      // First reasoning-only finish triggers a retry with a bigger budget.
      expect(engine.requests, hasLength(2));
      expect(find.byTooltip('Stop generating'), findsOneWidget);

      // Retry is also reasoning-only: keep thinking visible and explain why.
      engine.emitReasoning('Long chain of thought with no answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);

      // The thinking is not hidden behind a collapsed tile when there is no
      // reply text — otherwise the chat looks stuck.
      expect(find.text('Long chain of thought with no answer'), findsOneWidget);
      expect(find.textContaining('tokens thinking'), findsOneWidget);
      expect(find.byTooltip('Stop generating'), findsNothing);
    });

    testWidgets('markdown reply renders formatted text', (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'md');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitContent('**bold** and `code`');
      await engine.finish();
      await settle(tester);
      await settle(tester);
      expect(find.textContaining('bold'), findsWidgets);
    });

    testWidgets('copy reply shows a confirmation snackbar', (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'copy me');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitContent('reply text');
      await engine.finish();
      await settle(tester);
      await settle(tester);

      await tester.tap(find.byTooltip('Copy reply'));
      await settle(tester);
      expect(find.text('Copied to clipboard'), findsOneWidget);
      // Let the snackbar's auto-dismiss timer elapse.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });

  group('errors', () {
    testWidgets('send without a model shows the banner and keeps the draft',
        (tester) async {
      await pumpChatScreen(tester, models: const ServerModelsState());
      await tester.enterText(find.byType(TextField), 'draft text');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      expect(find.textContaining('No server model selected'), findsOneWidget);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'draft text');

      await tester.tap(find.byTooltip('Dismiss'));
      await settle(tester);
      expect(find.textContaining('No server model selected'), findsNothing);
    });

    testWidgets('stream error shows the real message', (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'hi');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitError(const InferenceException('server went away'));
      await engine.finish();
      await settle(tester);
      await settle(tester);

      expect(find.text('server went away'), findsOneWidget);
    });

    testWidgets('stream error offers Retry and resends the last message',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'hi');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitError(const InferenceException('server went away'));
      await engine.finish();
      await settle(tester);
      await settle(tester);

      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(engine.requests, hasLength(2));

      engine.emitContent('recovered');
      await engine.finish();
      await settle(tester);
      expect(find.text('recovered'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });
  });

  group('system prompt sheet', () {
    testWidgets('editing the prompt applies it to the next request',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);

      await tester.tap(find.byTooltip('System prompt'));
      await tester.pumpAndSettle();
      expect(find.text('System prompt'), findsOneWidget);

      await tester.enterText(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(TextField),
        ),
        'Be terse.',
      );
      await tester.pump();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      // Let the system-prompt debounce write land.
      await tester.pump(const Duration(milliseconds: 400));

      await tester.enterText(find.byType(TextField), 'hi');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      expect(engine.requests.single.messages.first.role, ChatRole.system);
      final systemPrompt = engine.requests.single.messages.first.content;
      expect(systemPrompt, startsWith('Be terse.'));
      expect(systemPrompt, contains('```genui'));
      expect(systemPrompt, contains('Current date and time'));
    });

    testWidgets('Reset restores the active profile prompt', (tester) async {
      final engine = FakeEngine();
      final container = await pumpChatScreen(tester, engine: engine);
      await tester.tap(find.byTooltip('System prompt'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(TextField),
        ),
        'temp',
      );
      await tester.pump();
      await tester.tap(find.text('Reset to profile'));
      await tester.pump();
      expect(
        container.read(chatControllerProvider).systemPrompt,
        duckBotSystemPrompt,
      );
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('profiles can be created and selected as the active prompt',
        (tester) async {
      final engine = FakeEngine();
      final container = await pumpChatScreen(tester, engine: engine);
      await tester.tap(find.byTooltip('System prompt'));
      await tester.pumpAndSettle();
      expect(find.text('DuckBot'), findsWidgets);

      await tester.tap(find.text('Manage profiles'));
      await tester.pumpAndSettle();
      expect(find.text('Prompt profiles'), findsOneWidget);

      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), 'Reviewer');
      await tester.enterText(fields.at(1), 'Review code for bugs first.');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(
        container.read(systemProfilesProvider).active.name,
        'Reviewer',
      );
      expect(
        container.read(chatControllerProvider).systemPrompt,
        'Review code for bugs first.',
      );
      expect(find.text('Reviewer'), findsWidgets);
    });
  });

  group('model picker', () {
    testWidgets('tapping the model chip opens the picker and switches model',
        (tester) async {
      final container = await pumpChatScreen(
        tester,
        models: const ServerModelsState(
          models: [
            ServerModel(id: 'alpha'),
            ServerModel(id: 'beta'),
          ],
          activeModelId: 'alpha',
        ),
      );
      final fake = container.read(serverModelsProvider.notifier);
      expect(fake, isA<FakeModelsController>());

      await tester.tap(find.text('alpha'));
      await tester.pumpAndSettle();
      expect(find.text('Select model'), findsOneWidget);
      expect(find.text('beta'), findsOneWidget);

      await tester.tap(find.text('beta'));
      await tester.pumpAndSettle();
      expect(container.read(serverModelsProvider).activeModelId, 'beta');
      expect((fake as FakeModelsController).selectCount, 1);
    });

    testWidgets('picker shows an error state with retry', (tester) async {
      await pumpChatScreen(
        tester,
        models: const ServerModelsState(
          error: 'connection refused',
        ),
      );
      await tester.tap(find.text('Select model'));
      await tester.pumpAndSettle();
      expect(find.text('Could not reach your server'), findsOneWidget);
      expect(find.text('connection refused'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
    });
  });

  group('history and search', () {
    late ChatDb db;
    late int convId;

    Future<void> seed() async {
      db = memoryDb();
      convId = await db.insertConversation(title: 'Saved chat');
      await db.insertMessage(
        conversationId: convId,
        role: 'user',
        content: 'first question about widgets',
      );
      await db.insertMessage(
        conversationId: convId,
        role: 'assistant',
        content: 'answer about Flutter',
      );
    }

    testWidgets('empty chat lists recent chats and tapping reopens one',
        (tester) async {
      await seed();
      await pumpChatScreen(tester, db: db);
      await tester.pumpAndSettle();

      expect(find.text('Recent chats'), findsOneWidget);
      expect(find.text('Saved chat'), findsOneWidget);
      await tester.tap(find.text('Saved chat').last);
      await tester.pumpAndSettle();

      expect(find.text('first question about widgets'), findsOneWidget);
      expect(find.textContaining('answer about Flutter'), findsOneWidget);
      expect(find.text('Recent chats'), findsNothing);
    });

    testWidgets('history lists conversations and opens one', (tester) async {
      await seed();
      await pumpChatScreen(tester, db: db);

      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      expect(find.text('History'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Saved chat'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Saved chat').last);
      await tester.pumpAndSettle();
      expect(find.text('first question about widgets'), findsOneWidget);
      expect(find.textContaining('answer about Flutter'), findsOneWidget);
    });

    testWidgets('deleting asks for confirmation and can be cancelled',
        (tester) async {
      await seed();
      await pumpChatScreen(tester, db: db);

      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Conversation actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(find.text('Delete conversation?'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await db.getConversation(convId), isNotNull);

      await tester.tap(find.byTooltip('Conversation actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(await db.getConversation(convId), isNull);
      // Close the sheet so its drift stream subscription is torn down, and
      // let the snackbar's auto-dismiss timer elapse.
      await tester.tapAt(const Offset(400, 20));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('search finds messages and opens their conversation',
        (tester) async {
      await seed();
      await pumpChatScreen(tester, db: db);

      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Flutter');
      // Debounce is 250ms; wait for the query and results.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(find.textContaining('answer about Flutter'), findsOneWidget);
      await tester.tap(find.textContaining('answer about Flutter'));
      await tester.pumpAndSettle();
      expect(find.text('first question about widgets'), findsOneWidget);
    });

    testWidgets('search with no matches shows an empty message',
        (tester) async {
      await seed();
      await pumpChatScreen(tester, db: db);
      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'zzzzzz');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('No matches'), findsOneWidget);
    });

    testWidgets('history filters conversations by folder and tag',
        (tester) async {
      await seed();
      await db.setConversationFolder(convId, 'Work');
      final garden = await db.insertConversation(title: 'Garden chat');
      await db.setConversationTags(garden, ['plants', 'urgent']);
      await pumpChatScreen(tester, db: db);

      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      expect(find.text('All'), findsOneWidget);
      expect(find.text('Work'), findsWidgets);
      expect(find.text('#plants'), findsOneWidget);
      expect(find.text('#urgent'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('history-filter-folder:Work')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Saved chat'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Garden chat'),
        ),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('history-filter-tag:plants')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Garden chat'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Saved chat'),
        ),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('history-filter-all')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Saved chat'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Garden chat'),
        ),
        findsOneWidget,
      );

      await tester.tapAt(const Offset(400, 20));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });

  group('composer drafts', () {
    testWidgets('keeps a separate unsent draft per conversation',
        (tester) async {
      final db = memoryDb();
      final cid = await db.insertConversation(title: 'Saved chat');
      await db.insertMessage(
        conversationId: cid,
        role: 'user',
        content: 'first question',
      );
      await pumpChatScreen(tester, db: db);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'new chat draft');
      await tester.pump();

      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved chat').last);
      await tester.pumpAndSettle();
      var field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);

      await tester.enterText(find.byType(TextField), 'saved chat draft');
      await tester.pump();

      await tester.tap(find.byTooltip('New chat'));
      await tester.pumpAndSettle();
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'new chat draft');

      // New chat again on the blank unsaved chat starts it empty.
      await tester.tap(find.byTooltip('New chat'));
      await tester.pumpAndSettle();
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);

      await tester.tap(find.byTooltip('History & search'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved chat').last);
      await tester.pumpAndSettle();
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'saved chat draft');
    });

    testWidgets('sending from a new chat does not resurrect the sent text',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'Hello there');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      await engine.finish();
      await settle(tester);

      await tester.tap(find.byTooltip('New chat'));
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
    });
  });

  group('new chat', () {
    testWidgets('clears the current conversation', (tester) async {
      final engine = FakeEngine();
      final container = await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitContent('reply');
      await engine.finish();
      await settle(tester);
      await settle(tester);
      expect(container.read(chatControllerProvider).messages, hasLength(2));

      await tester.tap(find.byTooltip('New chat'));
      await settle(tester);
      expect(container.read(chatControllerProvider).messages, isEmpty);
      expect(find.text('How can I help?'), findsOneWidget);
    });
  });

  group('reply actions and tools', () {
    testWidgets('incognito chat can edit and regenerate from messages',
        (tester) async {
      final engine = FakeEngine();
      final container = await pumpChatScreen(tester, engine: engine);
      await tester.tap(find.byTooltip('Incognito chat'));
      await settle(tester);
      expect(container.read(chatControllerProvider).incognito, isTrue);
      await tester.enterText(find.byType(TextField), 'secret question');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(container.read(chatControllerProvider).messages, hasLength(2));
      engine.emitContent('private answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);
      expect(container.read(chatControllerProvider).messages, hasLength(2));

      expect(find.byTooltip('Edit message'), findsOneWidget);
      expect(find.byTooltip('Regenerate from here'), findsOneWidget);
      await tester.tap(find.byTooltip('Edit message'));
      await tester.pumpAndSettle();
      expect(find.text('Edit message'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('Regenerate reply replaces the last answer', (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitContent('First answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);

      expect(find.text('First answer'), findsOneWidget);
      expect(find.byTooltip('Regenerate reply'), findsOneWidget);

      await tester.tap(find.byTooltip('Regenerate reply'));
      await settle(tester);
      expect(engine.requests, hasLength(2));
      expect(find.text('Hello'), findsOneWidget); // user message not duplicated
      expect(find.text('First answer'), findsNothing);

      engine.emitContent('Second answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);
      expect(find.text('Second answer'), findsOneWidget);
    });

    testWidgets('shows a web search status while results are fetched',
        (tester) async {
      final response = Completer<http.StreamedResponse>();
      final stub = StubHttpClient((request) {
        return response.future;
      });
      final engine = FakeEngine();
      final container = await pumpChatScreen(
        tester,
        engine: engine,
        extra: [
          webSearchServiceProvider.overrideWithValue(
            WebSearchService(client: stub),
          ),
        ],
      );
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setSearchProvider(WebSearchProvider.searxng);
      await container.read(settingsProvider.notifier).setWebSearchAsTool(false);
      await notifier.setSearxngUrl('http://searx.local');
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'Latest news');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);

      expect(find.text('Searching the web…'), findsOneWidget);
      expect(engine.requests, isEmpty);

      response.complete(streamedResponse(
        [
          utf8.encode(jsonEncode({
            'results': [
              {
                'title': 'Headline',
                'url': 'https://news.example',
                'content': 'Something happened.',
              },
            ],
          })),
        ],
        headers: const {'content-type': 'application/json'},
      ));
      await settle(tester);
      expect(engine.requests, hasLength(1));
      expect(engine.requests.single.messages.first.content,
          contains('https://news.example'));
      engine.emitContent('Here is the news.');
      await settle(tester);
      await engine.finish();
      await settle(tester);
      expect(find.text('Here is the news.'), findsOneWidget);
    });

    testWidgets('history sheet copies a conversation as Markdown',
        (tester) async {
      final clipboard = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') clipboard.add(call);
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final engine = FakeEngine();
      final db = memoryDb();
      // Drift uses real async I/O; seed rows outside the fake-async zone.
      await tester.runAsync(() async {
        final cid = await db.insertConversation(
          title: 'Trip plan',
          systemPrompt: null,
          modelId: 'test-model',
        );
        await db.insertMessage(
          conversationId: cid,
          role: 'user',
          content: 'Where should I go?',
        );
        await db.insertMessage(
          conversationId: cid,
          role: 'assistant',
          content: 'Kyoto in spring.',
        );
      });
      await pumpChatScreen(tester, engine: engine, db: db);
      await tester.tap(find.byTooltip('History & search'));
      await settle(tester);

      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Trip plan'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Conversation actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy as Markdown').last);
      await settle(tester);
      expect(clipboard, hasLength(1));
      final text = (clipboard.single.arguments as Map)['text'] as String;
      expect(text, contains('# Trip plan'));
      expect(text, contains('**You:**'));
      expect(text, contains('Where should I go?'));
      expect(text, contains('Kyoto in spring.'));

      // Close the sheet so its drift stream subscription is torn down, and
      // let the snackbar's auto-dismiss timer elapse.
      await tester.tapAt(const Offset(400, 20));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });

  group('attachments and edit in UI', () {
    const image = ChatAttachment(
      path: '/tmp/lmmc-missing-preview.png',
      kind: AttachmentKind.image,
      mimeType: 'image/png',
      name: 'photo.png',
    );

    testWidgets('picked image is staged, shown, sent and cleared',
        (tester) async {
      final engine = FakeEngine();
      final service = _FakeAttachmentService(images: const [image]);
      await pumpChatScreen(
        tester,
        engine: engine,
        extra: [attachmentServiceProvider.overrideWithValue(service)],
      );

      await tester.tap(find.byTooltip('Attach image or video'));
      await settle(tester);
      await tester.tap(find.text('Photo library'));
      await settle(tester);

      expect(find.byType(AttachmentStrip), findsOneWidget);
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(engine.requests, hasLength(1));
      expect(engine.requests.single.messages.last.attachments.single.path,
          image.path);
      // Sending the first message in a new chat must NOT delete the staged
      // file when conversationId changes (the regression seen on iPhone).
      expect(service.deleted, isEmpty);
      // Staged strip cleared; the sent bubble shows the attachment.
      expect(find.byType(AttachmentStrip), findsOneWidget);

      engine.emitContent('It is a photo.');
      await settle(tester);
      await engine.finish();
      await settle(tester);
      expect(find.text('It is a photo.'), findsOneWidget);
    });

    testWidgets('removing a staged attachment disables send for empty text',
        (tester) async {
      final engine = FakeEngine();
      final service = _FakeAttachmentService(images: const [image]);
      await pumpChatScreen(
        tester,
        engine: engine,
        extra: [attachmentServiceProvider.overrideWithValue(service)],
      );
      await tester.tap(find.byTooltip('Attach image or video'));
      await settle(tester);
      await tester.tap(find.text('Photo library'));
      await settle(tester);
      expect(find.byType(AttachmentStrip), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close_rounded));
      await settle(tester);
      expect(find.byType(AttachmentStrip), findsNothing);

      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(engine.requests, isEmpty);
    });

    testWidgets('staged attachments are cleared when starting a new chat',
        (tester) async {
      final engine = FakeEngine();
      final service = _FakeAttachmentService(images: const [image]);
      await pumpChatScreen(
        tester,
        engine: engine,
        extra: [attachmentServiceProvider.overrideWithValue(service)],
      );
      await tester.tap(find.byTooltip('Attach image or video'));
      await settle(tester);
      await tester.tap(find.text('Photo library'));
      await settle(tester);
      expect(find.byType(AttachmentStrip), findsOneWidget);

      await tester.tap(find.byTooltip('New chat'));
      await settle(tester);
      expect(find.byType(AttachmentStrip), findsNothing);

      await tester.enterText(find.byType(TextField), 'plain message');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(engine.requests.single.messages.last.attachments, isEmpty);
      await engine.finish();
    });

    testWidgets('history sheet renames a conversation', (tester) async {
      final db = memoryDb();
      await tester.runAsync(() async {
        await db.insertConversation(
          title: 'Old title',
          systemPrompt: null,
          modelId: 'test-model',
        );
      });
      await pumpChatScreen(tester, db: db);
      await tester.tap(find.byTooltip('History & search'));
      await settle(tester);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Old title'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Conversation actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename').last);
      await settle(tester);
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'New title');
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('New title'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Old title'),
        ),
        findsNothing,
      );

      await tester.tapAt(const Offset(400, 20));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('attachment sheet scrolls in a short landscape viewport',
        (tester) async {
      tester.view.physicalSize = const Size(900, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpChatScreen(tester);
      await tester.tap(find.byTooltip('Attach image or video'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Photo library'), findsOneWidget);
      expect(find.text('Video'), findsOneWidget);
    });

    testWidgets('editing a user message resends and replaces later messages',
        (tester) async {
      final engine = FakeEngine();
      await pumpChatScreen(tester, engine: engine);
      await tester.enterText(find.byType(TextField), 'Original question');
      await tester.pump();
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      engine.emitContent('Original answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);

      expect(find.byTooltip('Edit message'), findsOneWidget);
      await tester.tap(find.byTooltip('Edit message'));
      await settle(tester);
      final dialogField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(dialogField, 'Edited question');
      await tester.tap(find.text('Send'));
      // Let the dialog's exit animation finish so only the chat remains.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);

      expect(engine.requests, hasLength(2));
      expect(engine.requests.last.messages.last.content, 'Edited question');
      expect(find.text('Edited question'), findsOneWidget);
      expect(find.text('Original answer'), findsNothing);

      engine.emitContent('Edited answer');
      await settle(tester);
      await engine.finish();
      await settle(tester);
      expect(find.text('Edited answer'), findsOneWidget);
    });
  });

  group('portrait and landscape', () {
    testWidgets('chat empty state + attachment sheet fit portrait',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpChatScreen(tester);
      await settle(tester);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Attach image or video'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Photo library'), findsOneWidget);
      expect(find.text('Camera'), findsOneWidget);
      expect(find.text('Video'), findsOneWidget);
    });

    testWidgets('chat empty state + attachment sheet fit landscape',
        (tester) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpChatScreen(tester);
      await settle(tester);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Attach image or video'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Photo library'), findsOneWidget);
    });

    testWidgets(
        'conversation with an attachment bubble fits portrait and landscape',
        (tester) async {
      const image = ChatAttachment(
        path: '/tmp/lmmc-missing-preview.png',
        kind: AttachmentKind.image,
        mimeType: 'image/png',
        name: 'photo.png',
      );
      for (final size in const [Size(360, 800), Size(844, 390)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final engine = FakeEngine();
        final service = _FakeAttachmentService(images: const [image]);
        await pumpChatScreen(
          tester,
          engine: engine,
          extra: [attachmentServiceProvider.overrideWithValue(service)],
        );
        await tester.tap(find.byTooltip('Attach image or video'));
        await settle(tester);
        await tester.tap(find.text('Photo library'));
        await settle(tester);
        await tester.tap(find.byTooltip('Send'));
        await settle(tester);
        engine.emitContent('Nice photo');
        await settle(tester);
        await engine.finish();
        await settle(tester);
        expect(tester.takeException(), isNull);
      }
    });
  });
}
