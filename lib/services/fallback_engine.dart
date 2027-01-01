import 'dart:async';

import 'inference_engine.dart';
import 'remote_engine.dart';

/// One alternate server that can take over when the primary endpoint fails
/// before it has produced any text.
class FallbackCandidate {
  const FallbackCandidate({
    required this.name,
    required this.baseUrl,
    this.apiKey,
  });

  final String name;
  final String baseUrl;
  final String? apiKey;
}

typedef FallbackEngineFactory = InferenceEngine Function(
  FallbackCandidate candidate,
);

InferenceEngine _defaultEngineFactory(FallbackCandidate candidate) =>
    RemoteEngine(baseUrl: candidate.baseUrl, apiKey: candidate.apiKey);

/// Wraps the primary engine and retries the request on saved fallback servers.
/// A fallback is only used when the previous attempt failed before emitting
/// any content, so text is never duplicated or interleaved.
class FallbackEngine implements InferenceEngine {
  FallbackEngine({
    required this.primary,
    required this.candidates,
    FallbackEngineFactory? engineFactory,
  }) : _engineFactory = engineFactory ?? _defaultEngineFactory;

  final InferenceEngine primary;

  /// Read fresh on every generation so Settings edits apply immediately.
  final List<FallbackCandidate> Function() candidates;
  final FallbackEngineFactory _engineFactory;

  ModelInfo? _model;

  @override
  String get displayName => 'Fallback(${primary.displayName})';

  @override
  ModelInfo? get currentModel => _model ?? primary.currentModel;

  @override
  Future<void> loadModel(ModelInfo model) async {
    _model = model;
    await primary.loadModel(model);
  }

  @override
  Future<void> unload() async {
    _model = null;
    await primary.unload();
  }

  @override
  Stream<EngineEvent> generate(ChatRequest request) async* {
    var emitted = false;
    Object? lastError;
    StackTrace? lastStack;

    try {
      await for (final event in primary.generate(request)) {
        if (event is ContentEvent || event is ReasoningEvent) emitted = true;
        yield event;
      }
      return;
    } catch (error, stackTrace) {
      if (emitted) rethrow;
      lastError = error;
      lastStack = stackTrace;
    }

    for (final candidate in candidates()) {
      final engine = _engineFactory(candidate);
      var got = false;
      try {
        final model = _model;
        if (model != null) await engine.loadModel(model);
        await for (final event in engine.generate(request)) {
          if (event is ContentEvent || event is ReasoningEvent) got = true;
          yield event;
        }
        return;
      } catch (error, stackTrace) {
        if (got) rethrow;
        lastError = error;
        lastStack = stackTrace;
      } finally {
        if (engine is RemoteEngine) engine.dispose();
      }
    }

    if (lastError != null && lastStack != null) {
      Error.throwWithStackTrace(lastError, lastStack);
    }
  }
}
