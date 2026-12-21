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
    extensions: ['pdf', 'docx', 'txt', 'md', 'csv', 'json', 'log'],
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
    if (const {'.txt', '.md', '.csv', '.json', '.log'}.contains(ext)) {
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
}
