import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/document_service.dart';

void main() {
  group('F14 DocumentService.chunkText', () {
    test('short text is a single chunk', () {
      expect(DocumentService.chunkText('hello world'), ['hello world']);
    });

    test('empty text yields no chunks', () {
      expect(DocumentService.chunkText('   \n\n '), isEmpty);
    });

    test('paragraphs pack up to the limit and never exceed it', () {
      final para = 'a' * 100;
      final text = List.filled(10, para).join('\n\n');
      final chunks = DocumentService.chunkText(text, maxChars: 250);
      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(250));
      }
      // No content is lost: every paragraph survives in some chunk.
      final rejoined = chunks.join('\n\n');
      for (var i = 0; i < 10; i++) {
        expect(rejoined.contains(para), isTrue);
      }
    });

    test('an over-long paragraph is hard-split at a space', () {
      final text = List.filled(40, 'word').join(' '); // 199 chars
      final chunks = DocumentService.chunkText(text, maxChars: 60);
      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(60));
        expect(chunk.split(' ').every((w) => w == 'word'), isTrue);
      }
    });
  });

  group('F14 DocumentService.formatDocumentContext', () {
    test('renders header and chunk markers', () {
      final out = DocumentService.formatDocumentContext(
        'notes.md',
        ['first part', 'second part'],
      );
      expect(out, contains('[Document: notes.md - 2 chunk(s)]'));
      expect(out, contains('--- chunk 1/2 ---'));
      expect(out, contains('first part'));
      expect(out, contains('--- chunk 2/2 ---'));
      expect(out, contains('second part'));
      expect(out, isNot(contains('truncated')));
    });

    test('caps total size and says so when chunks are dropped', () {
      final chunks = List.filled(5, 'x' * 100);
      final out = DocumentService.formatDocumentContext(
        'big.txt',
        chunks,
        maxTotalChars: 260,
      );
      expect(out, contains('truncated'));
      expect(out, contains('of 5 chunks'));
      // At least the first chunk is always included.
      expect(out, contains('--- chunk 1/5 ---'));
    });
  });

  group('F14 picker filter', () {
    test('code files are pickable', () {
      expect(
        DocumentService.documentTypeGroup.extensions,
        containsAll(['dart', 'py', 'swift', 'rs', 'yaml']),
      );
    });
  });
}
