import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/app_theme.dart';
import 'genui_block.dart';

/// One piece of an assistant message: either markdown text or a GenUI block.
sealed class MessageSegment {
  const MessageSegment();
}

class MarkdownSegment extends MessageSegment {
  const MarkdownSegment(this.text);
  final String text;
}

class GenUiSegment extends MessageSegment {
  const GenUiSegment(this.json);
  final String json;
}

/// Splits [markdown] into text and ```genui fenced blocks.
///
/// * A closed fence whose info string is `genui` (or `genui-json`) becomes a
///   [GenUiSegment] holding the raw JSON body.
/// * An unclosed `genui` fence (e.g. mid-stream) is left untouched so the
///   markdown renderer shows it as a code block instead of dropping content.
/// * Any other fenced code block stays part of the markdown segment.
List<MessageSegment> splitGenUiSegments(String markdown) {
  final segments = <MessageSegment>[];
  final buffer = StringBuffer();

  void flushText() {
    final text = buffer.toString().trim();
    buffer.clear();
    if (text.isNotEmpty) segments.add(MarkdownSegment(text));
  }

  final fenceOpen = RegExp(r'^\s{0,3}(`{3,}|~{3,})\s*([\w+-]*)\s*$');
  final lines = markdown.split('\n');
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final match = fenceOpen.firstMatch(line.trimRight());
    if (match != null) {
      final fence = match.group(1)!;
      final info = (match.group(2) ?? '').toLowerCase();
      if (info == 'genui' || info == 'genui-json') {
        final closing = RegExp(
          '^\\s{0,3}${RegExp.escape(fence[0])}{${fence.length},}\\s*\$',
        );
        var end = i + 1;
        while (
            end < lines.length && !closing.hasMatch(lines[end].trimRight())) {
          end++;
        }
        if (end < lines.length) {
          flushText();
          segments.add(
            GenUiSegment(lines.sublist(i + 1, end).join('\n').trim()),
          );
          i = end + 1;
          continue;
        }
      }
    }
    buffer.writeln(line);
    i++;
  }
  flushText();
  if (segments.isEmpty) segments.add(MarkdownSegment(markdown));
  return segments;
}

/// System-prompt snippet that teaches a model the ```genui block schema.
const String genUiSystemPrompt =
    'When a visual summary helps, you may include a fenced code block tagged '
    'genui containing one JSON object (no markdown inside values):\n'
    '```genui\n'
    '{"title":"...","subtitle":"...","sections":['
    '{"type":"stats","items":[{"label":"...","value":"...","delta":"+2%"}]},'
    '{"type":"progress","items":[{"label":"...","value":72,"max":100,"unit":"%"}]},'
    '{"type":"list","title":"...","items":["..."]},'
    '{"type":"chips","items":["..."]},'
    '{"type":"callout","tone":"info|success|warning|error","title":"...","text":"..."},'
    '{"type":"keyvalue","items":[{"key":"...","value":"..."}]},'
    '{"type":"table","headers":["A","B"],"rows":[["1","2"]]}'
    '],"actions":[{"label":"...","prompt":"..."}]}\n'
    '```\n'
    'Use it only when it clearly improves the answer; plain text is fine for '
    'simple replies.';

/// Opens a markdown link in the system browser (or the default mail app for
/// `mailto:`). Returns true when launch was requested.
Future<bool> openMarkdownLink(BuildContext context, String? rawHref) async {
  final href = (rawHref ?? '').trim();
  if (href.isEmpty) return false;
  var uri = Uri.tryParse(href);
  if (uri == null) return false;
  if (!uri.hasScheme) {
    uri = Uri.tryParse('https://$href');
  }
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https' && scheme != 'mailto') {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Cannot open this link: $href')),
      );
    }
    return false;
  }
  try {
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $href')),
      );
    }
    return launched;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $href')),
      );
    }
    return false;
  }
}

/// Renders assistant markdown, upgrading ```genui fences to live
/// [GenUiBlock] widgets while keeping everything else as rich markdown.
class RichMessageContent extends StatelessWidget {
  const RichMessageContent({
    super.key,
    required this.content,
    this.onAction,
    this.styleSheet,
  });

  final String content;
  final ValueChanged<String>? onAction;
  final MarkdownStyleSheet? styleSheet;

  @override
  Widget build(BuildContext context) {
    final style = styleSheet ?? AppTheme.markdownStyleSheet(context);
    final segments = splitGenUiSegments(content);
    if (segments.length == 1 && segments.single is MarkdownSegment) {
      return MarkdownBody(
        data: content,
        selectable: true,
        styleSheet: style,
        onTapLink: (text, href, title) {
          openMarkdownLink(context, href);
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final segment in segments)
          if (segment is MarkdownSegment)
            MarkdownBody(
              data: segment.text,
              selectable: true,
              styleSheet: style,
              onTapLink: (text, href, title) {
                openMarkdownLink(context, href);
              },
            )
          else if (segment is GenUiSegment)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: GenUiBlock(json: segment.json, onAction: onAction),
            ),
      ],
    );
  }
}
