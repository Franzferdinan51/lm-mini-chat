import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/voice_service.dart';

/// Records calls instead of touching the platform plugins.
class FakeVoiceService implements VoiceService {
  bool listening = false;
  bool speaking = false;
  final List<String> spoken = [];
  void Function(String words, bool isFinal)? _onResult;

  @override
  bool get isListening => listening;

  @override
  bool get isSpeaking => speaking;

  @override
  Future<bool> startDictation({
    required void Function(String words, bool isFinal) onResult,
    void Function()? onDone,
  }) async {
    listening = true;
    _onResult = onResult;
    return true;
  }

  void emitWords(String words, {bool isFinal = false}) =>
      _onResult?.call(words, isFinal);

  @override
  Future<void> stopDictation() async => listening = false;

  @override
  Future<void> speak(String text) async {
    speaking = true;
    spoken.add(text);
  }

  @override
  Future<void> stopSpeaking() async => speaking = false;
}

void main() {
  group('F12 speechTextFor', () {
    test('code fences collapse and inline code keeps its words', () {
      final out = speechTextFor(
        'Run this:\n```dart\nprint("hi");\n```\nThen check `main.dart`.',
      );
      expect(out, contains('code block omitted'));
      expect(out, isNot(contains('print')));
      expect(out, contains('main.dart'));
      expect(out, isNot(contains('`')));
    });

    test('links keep their label and bare URLs are dropped', () {
      final out = speechTextFor(
        'See [the docs](https://example.com/docs) or https://x.dev/raw for more.',
      );
      expect(out, contains('the docs'));
      expect(out, isNot(contains('example.com')));
      expect(out, isNot(contains('x.dev')));
    });

    test('markdown structure markers are stripped', () {
      final out = speechTextFor(
        '## Title\n\n**Bold** and _italic_\n\n- one\n- two\n\n| a | b |',
      );
      expect(out, contains('Title'));
      expect(out, contains('Bold and italic'));
      expect(out, isNot(contains('#')));
      expect(out, isNot(contains('*')));
      expect(out, isNot(contains('|')));
    });

    test('plain text passes through trimmed', () {
      expect(speechTextFor('  just words  '), 'just words');
    });
  });

  group('F12 VoiceService contract (fake)', () {
    test('dictation results flow and speaking is recorded', () async {
      final voice = FakeVoiceService();
      final heard = <String>[];
      final started = await voice.startDictation(
        onResult: (words, isFinal) => heard.add(words),
      );
      expect(started, isTrue);
      voice.emitWords('hello');
      voice.emitWords('hello world', isFinal: true);
      expect(heard, ['hello', 'hello world']);
      await voice.stopDictation();
      expect(voice.isListening, isFalse);

      await voice.speak(speechTextFor('**hello** world'));
      expect(voice.spoken, ['hello world']);
      await voice.stopSpeaking();
      expect(voice.isSpeaking, isFalse);
    });
  });
}
