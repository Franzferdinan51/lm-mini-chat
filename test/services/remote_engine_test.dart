import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/inference_engine.dart';
import 'package:lm_mini_chat/services/remote_engine.dart';

import '../helpers.dart';

String event(String json) => 'data: $json\n\n';

void main() {
  group('RemoteEngine', () {
    test('reports display name and normalizes the base URL', () async {
      final stub = StubHttpClient((request) async {
        return streamedResponse([
          utf8.encode(event('{"choices":[{"delta":{"content":"hi"}}]}')),
          utf8.encode(event('[DONE]')),
        ]);
      });
      final engine =
          RemoteEngine(baseUrl: 'http://host:1234/v1/', client: stub);
      expect(engine.displayName, contains('OpenAI'));
      await engine.loadModel(const ModelInfo(id: 'm1', name: 'm1'));

      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hello')],
          ))
          .toList();
      expect(events, hasLength(1));
      expect((events.single as ContentEvent).text, 'hi');
      expect(stub.requests.single.url.toString(),
          'http://host:1234/v1/chat/completions');
    });

    test('streams content and reasoning separately, including finish_reason',
        () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event(
                '{"choices":[{"delta":{"reasoning_content":"think "}}]}')),
            utf8.encode(event('{"choices":[{"delta":{"content":"Hel"}}]}')),
            utf8.encode(event(
                '{"choices":[{"delta":{"content":"lo","reasoning_content":"ing"}}]}')),
            utf8.encode(
                event('{"choices":[{"delta":{},"finish_reason":"stop"}]}')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();

      final content =
          events.whereType<ContentEvent>().map((e) => e.text).join();
      final reasoning =
          events.whereType<ReasoningEvent>().map((e) => e.text).join();
      expect(content, 'Hello');
      expect(reasoning, 'think ing');
    });

    test('accepts alternate reasoning field names and plain text deltas',
        () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('{"choices":[{"delta":{"reasoning":"r1"}}]}')),
            utf8.encode(
                event('{"choices":[{"delta":{"reasoning_text":"r2"}}]}')),
            utf8.encode(event('{"choices":[{"text":"plain"}]}')),
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      expect(
          events.whereType<ReasoningEvent>().map((e) => e.text).join(), 'r1r2');
      expect(
          events.whereType<ContentEvent>().map((e) => e.text).join(), 'plain');
    });

    test('sends model, history, params and bearer token in the request body',
        () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(
        baseUrl: 'http://host:1234/v1',
        apiKey: 'secret-token',
        client: stub,
      );
      await engine.loadModel(const ModelInfo(id: 'local/model', name: 'x'));
      const request = ChatRequest(
        messages: [
          ChatMessage(role: ChatRole.system, content: 'be brief'),
          ChatMessage(role: ChatRole.user, content: 'hello'),
        ],
        params: GenerationParams(
          temperature: 0.2,
          topK: 12,
          topP: 0.8,
          maxTokens: 256,
        ),
      );
      await engine.generate(request).toList();

      final sent = stub.requests.single as http.Request;
      expect(sent.headers['Authorization'], 'Bearer secret-token');
      expect(sent.headers['Content-Type'], 'application/json');
      expect(sent.headers['Accept'], 'text/event-stream');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['model'], 'local/model');
      expect(body['stream'], true);
      expect(body['temperature'], 0.2);
      expect(body['top_k'], 12);
      expect(body['top_p'], 0.8);
      expect(body['max_tokens'], 256);
      expect(body['messages'], [
        {'role': 'system', 'content': 'be brief'},
        {'role': 'user', 'content': 'hello'},
      ]);
    });

    test('omits Authorization header when no API key is configured', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      expect((stub.requests.single as http.Request).headers['Authorization'],
          isNull);
    });

    test('handles a payload split across multiple data: lines and UTF-8 bytes',
        () async {
      final payload = '{"choices":[{"delta":{"content":"héllo 🚀"}}]}';
      final line = utf8.encode('data: $payload\n\n');
      // Split in the middle of a multi-byte character to prove decoding
      // reassembles the bytes across stream chunks.
      final split = line.length ~/ 2;
      final stub = StubHttpClient((_) async => streamedResponse([
            line.sublist(0, split),
            line.sublist(split),
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      expect(events.whereType<ContentEvent>().map((e) => e.text).join(),
          'héllo 🚀');
    });

    test('multi-line data payloads are joined with a newline', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode('data: {"choices":[\n'
                'data: {"delta":{"content":"joined"}}]}\n\n'),
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      expect(
          events.whereType<ContentEvent>().map((e) => e.text).join(), 'joined');
    });

    test('skips malformed chunks and still delivers the rest', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('not json')),
            utf8.encode(event('{"choices":[]}')),
            utf8.encode(event('{"choices":[{"delta":{"content":"ok"}}]}')),
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      expect(events.whereType<ContentEvent>().map((e) => e.text).join(), 'ok');
    });

    test('surfaces in-band server errors as InferenceException', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('{"error":{"message":"context too long"}}')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));

      await expectLater(
        engine
            .generate(const ChatRequest(
              messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
            ))
            .toList(),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('context too long'),
          ),
        ),
      );
    });

    test('surfaces string in-band server errors', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('{"error":"overloaded"}')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      await expectLater(
        engine
            .generate(const ChatRequest(
              messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
            ))
            .toList(),
        throwsA(isA<InferenceException>()),
      );
    });

    test('throws when the model is missing', () async {
      final engine = RemoteEngine(
          baseUrl: 'http://host/v1',
          client: StubHttpClient((_) async {
            throw StateError('should not be called');
          }));
      await expectLater(
        engine
            .generate(const ChatRequest(
              messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
            ))
            .toList(),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('No model selected'),
          ),
        ),
      );
    });

    test('non-200 responses include status code and a trimmed body', () async {
      final stub = StubHttpClient((_) async => streamedResponse(
            [utf8.encode('  {"error": "bad key"}  ')],
            statusCode: 401,
          ));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      await expectLater(
        engine
            .generate(const ChatRequest(
              messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
            ))
            .toList(),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            allOf(contains('HTTP 401'), contains('bad key')),
          ),
        ),
      );
    });

    test('network failures become a friendly InferenceException', () async {
      final stub =
          StubHttpClient((_) async => throw StateError('socket closed'));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      await expectLater(
        engine
            .generate(const ChatRequest(
              messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
            ))
            .toList(),
        throwsA(
          isA<InferenceException>().having(
            (e) => e.message,
            'message',
            contains('Could not reach the server'),
          ),
        ),
      );
    });

    test('stream closing without [DONE] or finish_reason is an error',
        () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('{"choices":[{"delta":{"content":"cut"}}]}')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = <EngineEvent>[];
      Object? error;
      await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .handleError((Object e) => error = e)
          .forEach(events.add);
      expect(error, isA<InferenceException>());
      expect(
          (error as InferenceException).message, contains('closed the stream'));
      expect(events.whereType<ContentEvent>().map((e) => e.text).join(), 'cut');
    });

    test('flushes a trailing event without a blank-line terminator', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(
                'data: {"choices":[{"delta":{"content":"tail"},"finish_reason":"stop"}]}'),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      final events = await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      expect(
          events.whereType<ContentEvent>().map((e) => e.text).join(), 'tail');
    });

    test('cancelling the subscription stops the stream', () async {
      final controller = StreamController<List<int>>();
      final stub = StubHttpClient(
          (_) async => http.StreamedResponse(controller.stream, 200));
      final engine = RemoteEngine(baseUrl: 'http://host/v1', client: stub);
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));

      final received = <EngineEvent>[];
      final sub = engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .listen(received.add);

      controller
          .add(utf8.encode(event('{"choices":[{"delta":{"content":"a"}}]}')));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      controller
          .add(utf8.encode(event('{"choices":[{"delta":{"content":"b"}}]}')));
      await controller.close();
      await Future<void>.delayed(Duration.zero);

      expect(received.whereType<ContentEvent>().map((e) => e.text).join(), 'a');
    });

    test('configure updates the endpoint used by the next request', () async {
      final stub = StubHttpClient((_) async => streamedResponse([
            utf8.encode(event('[DONE]')),
          ]));
      final engine = RemoteEngine(baseUrl: 'http://one/v1', client: stub);
      engine.configure(baseUrl: 'http://two/v1/', apiKey: 'k');
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      await engine
          .generate(const ChatRequest(
            messages: [ChatMessage(role: ChatRole.user, content: 'hi')],
          ))
          .toList();
      final sent = stub.requests.single as http.Request;
      expect(sent.url.toString(), 'http://two/v1/chat/completions');
      expect(sent.headers['Authorization'], 'Bearer k');
    });

    test('unload clears current model', () async {
      final engine = RemoteEngine(
          baseUrl: 'http://host/v1',
          client: StubHttpClient((_) async {
            throw StateError('unused');
          }));
      await engine.loadModel(const ModelInfo(id: 'm', name: 'm'));
      expect(engine.currentModel?.id, 'm');
      await engine.unload();
      expect(engine.currentModel, isNull);
    });
  });
}
