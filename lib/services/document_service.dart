import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:read_pdf_text/read_pdf_text.dart';

class ExtractedDocument {
  const ExtractedDocument({required this.name, required this.text});
  final String name;
  final String text;
}

/// Picks a PDF/DOCX/text document and extracts its text so it can be added
/// to the next message. PDF uses the native read_pdf_text plugin; DOCX is
/// unzipped and its word/document.xml text runs are collected; plain text
/// formats are read directly.
class DocumentService {
  /// File-picker filter shared by every platform. iOS ignores `extensions`
  /// and requires `uniformTypeIdentifiers`; Android needs MIME types or
  /// extensions. Supplying all three keeps the picker usable on both.
  static const XTypeGroup documentTypeGroup = XTypeGroup(
    label: 'Documents',
    extensions: [
      'pdf', 'docx', 'txt', 'md', 'csv', 'json', 'log',
      // Code files (F14): read as plain text, chunked like any document.
      'dart', 'py', 'js', 'ts', 'jsx', 'tsx', 'swift', 'kt', 'java', 'c',
      'h', 'cpp', 'cc', 'rs', 'go', 'rb', 'php', 'sh', 'yaml', 'yml',
      'toml', 'xml', 'html', 'css', 'sql',
    ],
    mimeTypes: [
      'application/pdf',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'text/plain',
      'text/markdown',
      'text/csv',
      'application/json',
    ],
    uniformTypeIdentifiers: [
      'com.adobe.pdf',
      'org.openxmlformats.wordprocessingml.document',
      'public.plain-text',
      'public.utf8-plain-text',
      'public.json',
      'net.daringfireball.markdown',
    ],
  );

  Future<ExtractedDocument?> pickAndExtract() async {
    final picked = await openFile(
      acceptedTypeGroups: const [documentTypeGroup],
    );
    if (picked == null) return null;
    final path = picked.path;
    if (path.trim().isEmpty) return null;
    final ext = p.extension(picked.name).toLowerCase();
    final String text;
    if (const {
      '.txt', '.md', '.csv', '.json', '.log',
      '.dart', '.py', '.js', '.ts', '.jsx', '.tsx', '.swift', '.kt',
      '.java', '.c', '.h', '.cpp', '.cc', '.rs', '.go', '.rb', '.php',
      '.sh', '.yaml', '.yml', '.toml', '.xml', '.html', '.css', '.sql',
    }.contains(ext)) {
      text = await File(path).readAsString();
    } else if (ext == '.pdf') {
      text = await ReadPdfText.getPDFtext(path);
    } else if (ext == '.docx') {
      text = await _extractDocx(path);
    } else {
      text = await File(path).readAsString();
    }
    return ExtractedDocument(name: picked.name, text: text.trim());
  }

  Future<String> _extractDocx(String path) async {
    final bytes = await File(path).readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    final entry =
        archive.files.where((f) => f.name == 'word/document.xml').firstOrNull;
    if (entry == null) return '';
    final raw = utf8.decode(entry.content as List<int>, allowMalformed: true);
    final matches = RegExp(r'<w:t[^>]*>([^<]*)</w:t>').allMatches(raw);
    final buffer = StringBuffer();
    for (final match in matches) {
      final chunk = match.group(1) ?? '';
      buffer.write(_decodeXmlEntities(chunk));
      buffer.write(' ');
    }
    return buffer.toString();
  }

  String _decodeXmlEntities(String input) {
    var out = input
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'");
    out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      if (code == null || !_isValidCodePoint(code)) return m.group(0)!;
      return String.fromCharCode(code);
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      if (code == null || !_isValidCodePoint(code)) return m.group(0)!;
      return String.fromCharCode(code);
    });
    // Ampersands last so "&amp;lt;" becomes the literal "&lt;".
    return out.replaceAll('&amp;', '&');
  }

  static bool _isValidCodePoint(int code) =>
      code >= 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF);

  /// F14: split extracted document text into chunks of at most [maxChars]
  /// characters, preferring paragraph boundaries. A single paragraph
  /// longer than [maxChars] is hard-split at the last space before the
  /// limit (or exactly at the limit when there is no space). Chunking
  /// keeps the context block structured (see [formatDocumentContext])
  /// and lets a future retrieval pass address parts of a document.
  static List<String> chunkText(String text, {int maxChars = 1500}) {
    final normalized = text.trim();
    if (normalized.isEmpty) return const [];
    final chunks = <String>[];
    var current = StringBuffer();
    void flush() {
      final value = current.toString().trim();
      if (value.isNotEmpty) chunks.add(value);
      current = StringBuffer();
    }

    for (final paragraph in normalized.split(RegExp(r'\n\s*\n'))) {
      final para = paragraph.trim();
      if (para.isEmpty) continue;
      if (para.length > maxChars) {
        flush();
        var rest = para;
        while (rest.length > maxChars) {
          var cut = rest.lastIndexOf(' ', maxChars);
          if (cut < maxChars ~/ 2) cut = maxChars;
          chunks.add(rest.substring(0, cut).trim());
          rest = rest.substring(cut).trim();
        }
        if (rest.isNotEmpty) current.write(rest);
        continue;
      }
      if (current.length > 0 && current.length + para.length + 2 > maxChars) {
        flush();
      }
      if (current.length > 0) current.write('\n\n');
      current.write(para);
    }
    flush();
    return chunks;
  }

  /// F14: render a chunked document as the context block prepended to
  /// the outgoing message. Chunks are included in order until
  /// [maxTotalChars] would be exceeded; when that happens the block says
  /// so explicitly — a truncated document is never presented as whole.
  static String formatDocumentContext(
    String name,
    List<String> chunks, {
    int maxTotalChars = 12000,
  }) {
    final buffer = StringBuffer()
      ..writeln('[Document: $name - ${chunks.length} chunk(s)]');
    var used = buffer.length;
    var included = 0;
    for (var i = 0; i < chunks.length; i++) {
      final header = '--- chunk ${i + 1}/${chunks.length} ---\n';
      final cost = header.length + chunks[i].length + 1;
      if (included > 0 && used + cost > maxTotalChars) break;
      buffer
        ..write(header)
        ..writeln(chunks[i]);
      used += cost;
      included++;
    }
    if (included < chunks.length) {
      buffer.writeln(
        '[Document truncated: $included of ${chunks.length} chunks '
        'included to fit the context budget.]',
      );
    }
    return buffer.toString().trim();
  }
}
