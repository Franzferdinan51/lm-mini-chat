import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/inference_engine.dart';

void main() {
  group('ChatRoleWire', () {
    test('round-trips every role', () {
      for (final role in ChatRole.values) {
        expect(ChatRoleWire.fromWire(role.wireName), role);
      }
    });

    test('unknown wire value falls back to user', () {
      expect(ChatRoleWire.fromWire('tool'), ChatRole.user);
      expect(ChatRoleWire.fromWire(''), ChatRole.user);
    });
  });

  group('ChatMessage', () {
    test('toJson carries role and content', () {
      const m = ChatMessage(role: ChatRole.assistant, content: 'hello');
      expect(m.toJson(), {'role': 'assistant', 'content': 'hello'});
    });

    test('fromJson tolerates missing fields', () {
      final m = ChatMessage.fromJson(const {});
      expect(m.role, ChatRole.user);
      expect(m.content, '');
    });

    test('copyWith replaces content only', () {
      const m = ChatMessage(role: ChatRole.system, content: 'a');
      final copy = m.copyWith(content: 'b');
      expect(copy.role, ChatRole.system);
      expect(copy.content, 'b');
    });
  });

  group('GenerationParams', () {
    test('defaults are sensible', () {
      const p = GenerationParams();
      expect(p.temperature, 0.7);
      expect(p.topK, 40);
      expect(p.topP, 0.95);
      expect(p.maxTokens, 2048);
    });

    test('round-trips through JSON', () {
      const p = GenerationParams(
        temperature: 1.25,
        topK: 80,
        topP: 0.5,
        maxTokens: 4096,
      );
      final decoded = GenerationParams.fromJson(p.toJson());
      expect(decoded.temperature, 1.25);
      expect(decoded.topK, 80);
      expect(decoded.topP, 0.5);
      expect(decoded.maxTokens, 4096);
    });

    test('fromJson fills defaults for corrupt / missing values', () {
      final decoded = GenerationParams.fromJson(const {
        'temperature': 'hot',
        'topK': null,
      });
      expect(decoded.temperature, 0.7);
      expect(decoded.topK, 40);
      expect(decoded.topP, 0.95);
      expect(decoded.maxTokens, 2048);
    });

    test('copyWith changes one field at a time', () {
      const p = GenerationParams();
      final q = p.copyWith(maxTokens: 2048);
      expect(q.maxTokens, 2048);
      expect(q.temperature, p.temperature);
      expect(q.topK, p.topK);
      expect(q.topP, p.topP);
    });
  });

  group('InferenceException', () {
    test('toString includes the message and keeps cause', () {
      final cause = StateError('boom');
      final e = InferenceException('failed', cause: cause);
      expect(e.toString(), contains('failed'));
      expect(e.cause, cause);
    });
  });
}
