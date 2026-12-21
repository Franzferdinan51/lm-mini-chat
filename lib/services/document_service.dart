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
  Future<ExtractedDocument?> pickAndExtract() async {
    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Documents',
          extensions: ['pdf', 'docx', 'txt', 'md', 'csv', 'json', 'log'],
        ),
      ],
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

  String _decodeXmlEntities(String input) => input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");
}
