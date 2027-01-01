import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/data/chat_db.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/model_service.dart';
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/conversation_extras.dart';
import 'package:lm_mini_chat/services/moa_service.dart';
import 'package:lm_mini_chat/services/routine_service.dart';
import 'package:lm_mini_chat/state/providers.dart';

/// Scriptable [InferenceEngine] used by controller and widget tests.
class FakeEngine implements InferenceEngine {
  final List<ChatRequest> requests = [];
  final List<ModelInfo> loadedModels = [];

  StreamController<EngineEvent>? _controller;

  /// When set, [loadModel] throws this instead of succeeding.
  Object? loadModelError;

  /// When set, [generate] throws synchronously instead of returning a stream.
  Object? generateError;

  int cancelCount = 0;

  @override
  String get displayName => 'Fake engine';

  @override
  ModelInfo? currentModel;

  @override
  Future<void> loadModel(ModelInfo model) async {
    if (loadModelError != null) throw loadModelError!;
    currentModel = model;
    loadedModels.add(model);
  }

  @override
  Stream<EngineEvent> generate(ChatRequest request) {
    if (generateError != null) throw generateError!;
    requests.add(request);
    final controller = StreamController<EngineEvent>(
      onCancel: () {
        cancelCount++;
      },
    );
    _controller = controller;
    return controller.stream;
  }

  void emitContent(String text) => _controller?.add(ContentEvent(text));

  void emitUsage({
    int? promptTokens,
    int? completionTokens,
    int? totalTokens,
  }) => _controller?.add(
    UsageEvent(
      promptTokens: promptTokens,
      completionTokens: completionTokens,
      totalTokens: totalTokens,
    ),
  );

  void emitReasoning(String text) => _controller?.add(ReasoningEvent(text));

  void emitError(Object error) => _controller?.addError(error);

  Future<void> finish() async {
    final c = _controller;
    if (c != null && !c.isClosed) await c.close();
  }

  @override
  Future<void> unload() async {
    currentModel = null;
  }

  void dispose() {
    final c = _controller;
    if (c != null && !c.isClosed) c.close();
  }
}

/// [ServerModelsController] stand-in with an in-memory initial state.
class FakeModelsController extends ServerModelsController {
  FakeModelsController(
    Ref ref, {
    ServerModelsState initial = const ServerModelsState(),
  }) : super(ref) {
    state = initial;
  }

  int selectCount = 0;
  int refreshCount = 0;
  bool loadAccepted = false;

  /// Lets a test change the active model mid-conversation (e.g. to simulate
  /// the model disappearing before a queued message drains).
  void setModelsForTest(ServerModelsState next) => state = next;

  @override
  Future<void> refresh() async {
    refreshCount++;
  }

  @override
  Future<void> select(ServerModel model) async {
    selectCount++;
    state = state.copyWith(activeModelId: model.id);
  }

  @override
  Future<bool> requestLoad(ServerModel model) async => loadAccepted;

  LoadOptions? lastLoadOptions;

  @override
  Future<LoadResult> requestLoadWithOptions(
    ServerModel model,
    LoadOptions options,
  ) async {
    lastLoadOptions = options;
    return LoadResult(
      accepted: loadAccepted,
      appliedConfig: options.isEmpty ? null : options,
    );
  }

  int unloadCount = 0;
  bool unloadAccepted = true;
  final List<ServerModel> unloaded = [];

  @override
  Future<bool> unload(ServerModel model) async {
    unloadCount++;
    if (unloadAccepted) {
      unloaded.add(model);
      final next = Map<String, List<String>>.from(state.loadedInstances)
        ..remove(model.id);
      state = state.copyWith(loadedInstances: next);
    }
    return unloadAccepted;
  }

  @override
  Future<void> refreshLoaded() async {}
}

/// In-memory [ChatDb] for tests.
ChatDb memoryDb() => ChatDb.forTesting(NativeDatabase.memory());

const defaultTestModels = ServerModelsState(
  models: [ServerModel(id: 'test-model', ownedBy: 'test')],
  activeModelId: 'test-model',
);

/// Notebook service that fails fast in widget tests so the chat controller
/// never waits on a platform directory lookup.
NotebookService testNotebookService() => NotebookService(
  directoryProvider: () async => throw StateError('no notebook directory'),
);

/// [ProviderContainer] wired with an in-memory DB, [FakeEngine] and a
/// [FakeModelsController] holding [models].
ProviderContainer testContainer({
  required InferenceEngine engine,
  required ChatDb db,
  ServerModelsState models = defaultTestModels,
  List<Override> overrides = const [],
}) {
  return ProviderContainer(
    overrides: [
      chatDbProvider.overrideWithValue(db),
      engineProvider.overrideWithValue(engine),
      serverModelsProvider.overrideWith(
        (ref) => FakeModelsController(ref, initial: models),
      ),
      notebookServiceProvider.overrideWithValue(testNotebookService()),
      conversationExtrasProvider.overrideWithValue(
        ConversationExtrasStore(inMemory: true),
      ),
      routineServiceProvider.overrideWithValue(RoutineService(inMemory: true)),
      moaPresetStoreProvider.overrideWithValue(MoaPresetStore(inMemory: true)),
      ...overrides,
    ],
  );
}

/// HTTP client whose `send` delegates to [respond] and records requests.
class StubHttpClient extends http.BaseClient {
  StubHttpClient(this.respond);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  respond;
  final List<http.BaseRequest> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return respond(request);
  }

  @override
  void close() {}
}

http.StreamedResponse streamedResponse(
  List<List<int>> chunks, {
  int statusCode = 200,
  Map<String, String> headers = const {'content-type': 'text/event-stream'},
}) {
  final controller = StreamController<List<int>>();
  Future<void>.microtask(() async {
    for (final chunk in chunks) {
      controller.add(chunk);
      await Future<void>.delayed(Duration.zero);
    }
    await controller.close();
  });
  return http.StreamedResponse(controller.stream, statusCode, headers: headers);
}

/// A `data: {...}` SSE payload line terminating an event.
String sseLine(Map<String, dynamic> payload) =>
    'data: ${payload.toString().replaceAll("'", '"')}\n';
