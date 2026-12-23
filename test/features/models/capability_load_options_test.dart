import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/model_service.dart';

import '../../helpers.dart';

void main() {
  group('ServerModel.fromNativeJson (F6)', () {
    test('parses capabilities, limits, size and loaded context', () {
      final m = ServerModel.fromNativeJson(const {
        'key': 'qwen4-vision',
        'type': 'vlm',
        'format': 'gguf',
        'size_bytes': 12345678901,
        'params': '35B',
        'max_context_length': 262144,
        'quantization': {'name': 'Q4_K_M', 'bits': 4},
        'capabilities': {'vision': true, 'trained_for_tool_use': true},
        'loaded_instances': [
          {
            'id': 'inst-1',
            'config': {'context_length': 32768},
          },
        ],
      });
      expect(m.id, 'qwen4-vision');
      expect(m.type, 'vlm');
      expect(m.format, 'gguf');
      expect(m.quantName, 'Q4_K_M');
      expect(m.paramsLabel, '35B');
      expect(m.sizeBytes, 12345678901);
      expect(m.maxContextLength, 262144);
      expect(m.loadedContextLength, 32768);
      expect(m.vision, isTrue);
      expect(m.trainedForToolUse, isTrue);
      expect(m.isEmbedding, isFalse);
      expect(m.visionKnownUnsupported, isFalse);
    });

    test('vlm type implies vision even without a capabilities object', () {
      final m = ServerModel.fromNativeJson(const {'key': 'v', 'type': 'vlm'});
      expect(m.vision, isTrue);
    });

    test('reads vision, tool and reasoning capabilities from a list', () {
      final m = ServerModel.fromNativeJson(const {
        'key': 'qwen-vl',
        'type': 'llm',
        'capabilities': ['vision', 'tool_use', 'reasoning'],
      });
      expect(m.vision, isTrue);
      expect(m.trainedForToolUse, isTrue);
      expect(m.reasoning, isTrue);
    });

    test('capability names absent from a list stay unknown', () {
      final m = ServerModel.fromNativeJson(const {
        'key': 'txt',
        'type': 'llm',
        'capabilities': ['tool_use'],
      });
      expect(m.vision, isNull);
      expect(m.trainedForToolUse, isTrue);
      expect(m.reasoning, isNull);
    });

    test('explicit non-vision llm is known-unsupported for images', () {
      final m = ServerModel.fromNativeJson(const {
        'key': 'text-only',
        'type': 'llm',
        'capabilities': {'vision': false},
      });
      expect(m.vision, isFalse);
      expect(m.visionKnownUnsupported, isTrue);
    });

    test('unknown capabilities stay null and never disable attach', () {
      final m = ServerModel.fromNativeJson(const {'key': 'plain'});
      expect(m.vision, isNull);
      expect(m.visionKnownUnsupported, isFalse);
      expect(m.maxContextLength, isNull);
    });

    test('embedding type is detected from the native type', () {
      final m = ServerModel.fromNativeJson(
          const {'key': 'nomic-embed', 'type': 'embedding'});
      expect(m.isEmbedding, isTrue);
    });

    test('withDetails merges native fields, keeps OpenAI id/owner', () {
      const base = ServerModel(id: 'm', ownedBy: 'org');
      final merged = base.withDetails(ServerModel.fromNativeJson(const {
        'key': 'm',
        'type': 'llm',
        'max_context_length': 8192,
      }));
      expect(merged.id, 'm');
      expect(merged.ownedBy, 'org');
      expect(merged.maxContextLength, 8192);
    });
  });

  group('LoadOptions (F5)', () {
    test('serializes only set fields, never a ttl', () {
      const o = LoadOptions(contextLength: 4096, flashAttention: true);
      final json = o.toLoadConfigJson();
      expect(json, {'context_length': 4096, 'flash_attention': true});
      expect(json.containsKey('ttl'), isFalse);
      expect(const LoadOptions().isEmpty, isTrue);
      expect(o.isEmpty, isFalse);
    });

    test('parses an echoed applied config', () {
      final o = LoadOptions.fromLoadConfigJson(const {
        'context_length': 8192,
        'offload_kv_cache_to_gpu': false,
        'num_experts': 8,
      });
      expect(o.contextLength, 8192);
      expect(o.offloadKvCacheToGpu, isFalse);
      expect(o.numExperts, 8);
      expect(o.describe(), contains('context 8192'));
    });
  });

  group('ModelService load-with-options + details (F5/F6)', () {
    test('requestLoadWithOptions posts load_config and parses the echo',
        () async {
      late http.Request seen;
      final stub = StubHttpClient((req) async {
        seen = req as http.Request;
        return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'load_config': {'context_length': 4096, 'flash_attention': true},
          }))),
          200,
        );
      });
      final service = ModelService(client: stub);
      final result = await service.requestLoadWithOptions(
        baseUrl: 'http://host:1234/v1',
        modelId: 'm1',
        options: const LoadOptions(contextLength: 4096, flashAttention: true),
      );
      expect(result.accepted, isTrue);
      expect(result.appliedConfig?.contextLength, 4096);
      expect(seen.url.toString(), 'http://host:1234/api/v1/models/load');
      final body = jsonDecode(seen.body) as Map<String, dynamic>;
      expect(body['model'], 'm1');
      expect(body['load_config'],
          {'context_length': 4096, 'flash_attention': true});
    });

    test('fetchModelDetails parses the native list, keyed by model key',
        () async {
      final stub = StubHttpClient((_) async => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'models': [
                {
                  'key': 'a',
                  'type': 'llm',
                  'max_context_length': 4096,
                },
                {'key': 'b', 'type': 'embedding'},
                'junk',
              ],
            }))),
            200,
          ));
      final service = ModelService(client: stub);
      final details =
          await service.fetchModelDetails(baseUrl: 'http://host:1234/v1');
      expect(details.keys, containsAll(['a', 'b']));
      expect(details['a']!.maxContextLength, 4096);
      expect(details['b']!.isEmbedding, isTrue);
    });

    test('fetchModelDetails degrades to empty on HTTP error', () async {
      final stub = StubHttpClient((_) async =>
          http.StreamedResponse(Stream.value(utf8.encode('nope')), 404));
      final service = ModelService(client: stub);
      expect(
        await service.fetchModelDetails(baseUrl: 'http://host:1234/v1'),
        isEmpty,
      );
    });
  });
}
