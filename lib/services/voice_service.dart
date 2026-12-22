import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// F12: on-device voice — dictation + read-aloud.
///
/// LM Studio has NO audio endpoints, so both directions stay on the
/// device: dictation uses the platform speech recognizer
/// (speech_to_text) and read-aloud uses the platform TTS engine
/// (flutter_tts). Nothing audio-shaped ever reaches the server; the
/// server only ever sees the dictated text, exactly as if typed.
///
/// The interface exists so the chat screen can be tested with a fake;
/// [DeviceVoiceService] is the real plugin-backed implementation.

/// Strip markdown down to something a speech engine can read aloud
/// sensibly: code fences collapse to a spoken placeholder, links keep
/// their label, emphasis/heading markers and table pipes are dropped.
String speechTextFor(String markdown) {
  var text = markdown;
  // Fenced code blocks: reading raw code aloud is noise.
  text = text.replaceAll(
    RegExp(r'```[\s\S]*?```'),
    ' code block omitted. ',
  );
  // Inline code keeps its words, loses the backticks.
  text = text.replaceAll('`', '');
  // Links/images: keep the visible label, drop the URL.
  text = text.replaceAllMapped(
    RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // Bare URLs are unspeakable; drop them.
  text = text.replaceAll(RegExp(r'https?://\S+'), ' link ');
  // Emphasis, headings, blockquotes, table pipes, list bullets.
  text = text.replaceAll(RegExp(r'[*_#>|]'), '');
  text = text.replaceAll(RegExp(r'^\s*[-+]\s+', multiLine: true), '');
  // Collapse the whitespace the stripping left behind.
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text;
}

abstract class VoiceService {
  bool get isListening;
  bool get isSpeaking;

  /// Start dictation. Interim and final results arrive via [onResult]
  /// (final results have `isFinal` true). Returns false when the
  /// recognizer is unavailable or permission was denied.
  Future<bool> startDictation({
    required void Function(String words, bool isFinal) onResult,
    void Function()? onDone,
  });

  Future<void> stopDictation();

  /// Read [text] aloud (already stripped via [speechTextFor] by the
  /// caller, or raw plain text).
  Future<void> speak(String text);

  Future<void> stopSpeaking();
}

class DeviceVoiceService implements VoiceService {
  DeviceVoiceService({SpeechToText? speech, FlutterTts? tts})
      : _speech = speech ?? SpeechToText(),
        _tts = tts ?? FlutterTts() {
    _tts.setStartHandler(() => _speaking = true);
    _tts.setCompletionHandler(() => _speaking = false);
    _tts.setCancelHandler(() => _speaking = false);
    _tts.setErrorHandler((_) => _speaking = false);
  }

  final SpeechToText _speech;
  final FlutterTts _tts;
  bool _speaking = false;

  @override
  bool get isListening => _speech.isListening;

  @override
  bool get isSpeaking => _speaking;

  @override
  Future<bool> startDictation({
    required void Function(String words, bool isFinal) onResult,
    void Function()? onDone,
  }) async {
    final available = await _speech.initialize(
      onStatus: (status) {
        if (status == SpeechToText.doneStatus ||
            status == SpeechToText.notListeningStatus) {
          onDone?.call();
        }
      },
      onError: (_) => onDone?.call(),
    );
    if (!available) return false;
    await _speech.listen(
      onResult: (result) =>
          onResult(result.recognizedWords, result.finalResult),
      listenOptions: SpeechListenOptions(
        partialResults: true,
        cancelOnError: true,
      ),
    );
    return true;
  }

  @override
  Future<void> stopDictation() => _speech.stop();

  @override
  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    await _tts.stop();
    final result = await _tts.speak(text);
    // flutter_tts returns 1 on success on most platforms; when it
    // returns null (web/desktop), assume speech started — the
    // completion/cancel handlers still clear the flag.
    _speaking = result == 1 || result == null;
  }

  @override
  Future<void> stopSpeaking() async {
    await _tts.stop();
    _speaking = false;
  }
}
