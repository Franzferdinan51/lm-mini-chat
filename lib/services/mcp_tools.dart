import 'dart:convert';

import 'mcp_client.dart';

/// A tool call the model asked for in a fenced ```mcp block.
class McpToolCall {
  const McpToolCall({
    required this.serverId,
    required this.toolName,
    required this.arguments,
  });

  final String serverId;
  final String toolName;
  final Map<String, dynamic> arguments;
}

/// Instructions appended to the system prompt when at least one MCP connector
/// is enabled. Works with any local model (no server-side tool-calling API).
/// Above this many connector tools, [buildMcpToolsPrompt] lists compact
/// names/descriptions and hides input schemas behind the builtin
/// `search_tools` tool so large connectors do not eat the local context.
const int maxInlineMcpTools = 24;

String buildMcpToolsPrompt(List<McpTool> tools) {
  if (tools.isEmpty) return '';
  final connectorCount = tools
      .where((tool) => tool.serverId != 'builtin')
      .length;
  final compact = connectorCount > maxInlineMcpTools;
  final buffer = StringBuffer()
    ..writeln('You can use external MCP tools (connectors) to answer the user.')
    ..writeln('Available tools:');
  for (final tool in tools) {
    final description = tool.description.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact && tool.serverId != 'builtin') {
      final shortDescription = description.length > 140
          ? '${description.substring(0, 137).trimRight()}…'
          : description;
      buffer.writeln(
        '- server="${tool.serverId}" tool="${tool.name}": '
        '${shortDescription.isEmpty ? 'No description.' : shortDescription}',
      );
      continue;
    }
    final schema = jsonEncode(tool.inputSchema);
    buffer.writeln(
      '- server="${tool.serverId}" tool="${tool.name}": '
      '${description.isEmpty ? 'No description.' : description} '
      'input schema: ${schema.length > 700 ? '${schema.substring(0, 700)}…' : schema}',
    );
  }
  if (compact) {
    buffer.writeln();
    buffer.writeln(
      'Connector tool input schemas are omitted to save context. Before '
      'calling a connector tool whose arguments are unclear, call the '
      'builtin `search_tools` tool with a query describing the task or tool '
      '(for example "create a github issue"). It returns matching tool '
      'descriptions and full input schemas. Then call the connector tool.',
    );
  }
  buffer.writeln();
  buffer.writeln(
    'When a tool is needed, respond with ONLY one fenced block like this:',
  );
  buffer.writeln('```mcp');
  buffer.writeln(
    '{"server":"<server id>","tool":"<tool name>","arguments":{"key":"value"}}',
  );
  buffer.writeln('```');
  buffer.writeln(
    'Do not invent tool results. The app will execute the tool and send you '
    'the result, then you must answer the user. Put every tool argument '
    'inside "arguments", and use exactly the server id and tool name listed '
    'above. Call at most one tool per reply and never repeat the exact same '
    'call. After a tool result, if you still need another tool, call it '
    'immediately in a fenced mcp block instead of writing a progress '
    'message. If a tool fails, explain the failure or try a different tool. '
    'Only use a tool if it is listed above. Do not mention this internal '
    'block format to the user.',
  );
  return buffer.toString().trim();
}

/// Removes textual tool-call markup from text that is about to be shown to
/// the user (live streaming, stop, or a malformed/unparsed final reply).
///
/// Models sometimes emit native token syntax like
/// `<|start|>assistant to=mcp<|message|>{...}` as part of their visible
/// stream. While a reply is streaming (or when the user stops mid-call),
/// that syntax must never fill the chat bubble. With [streaming] set, a
/// trailing partial opener is also held back so a chunk boundary cannot
/// flash `<|start` before the rest arrives.
String stripToolCallMarkup(String content, {bool streaming = false}) {
  if (content.isEmpty) return content;
  var text = content;

  // Complete fenced/tagged tool blocks anywhere in the text.
  text = text.replaceAll(
    RegExp(r'```mcp\s*[\s\S]*?```', caseSensitive: false),
    '',
  );
  text = text.replaceAll(
    RegExp(r'<tool_call>[\s\S]*?</tool_call>', caseSensitive: false),
    '',
  );
  text = text.replaceAll(
    RegExp(
      r'<\|tool_call\|>[\s\S]*?(?:<\|/tool_call\|>|<\|tool_call_end\|>)',
      caseSensitive: false,
    ),
    '',
  );
  text = text.replaceAll(
    RegExp(
      r'<atem:function_calls>[\s\S]*?</atem:function_calls>',
      caseSensitive: false,
    ),
    '',
  );

  // Any dangling native/built-in opener (complete or still streaming) is
  // dropped along with everything after it: it is protocol, not prose.
  const openers = <String>[
    '<|start|>assistant to=',
    '<|start|>',
    'assistant to=mcp<|message|>',
    'assistant to=builtin<|message|>',
    '<atem:function_calls>',
    '<tool_call>',
    '<|tool_call|>',
    '```mcp',
  ];
  final lower = text.toLowerCase();
  var cut = text.length;
  for (final opener in openers) {
    final idx = lower.indexOf(opener.toLowerCase());
    if (idx >= 0 && idx < cut) cut = idx;
  }
  if (cut < text.length) {
    text = text.substring(0, cut);
  }

  if (streaming) {
    // Hold back a suffix that may be the first half of an opener.
    final trimmed = text.trimRight();
    for (final opener in openers) {
      if (opener.isEmpty || (opener[0] != '<' && opener[0] != '`')) {
        continue;
      }
      for (var len = opener.length - 1; len >= 2; len--) {
        if (trimmed.length >= len &&
            trimmed.toLowerCase().endsWith(
              opener.substring(0, len).toLowerCase(),
            )) {
          text = trimmed.substring(0, trimmed.length - len);
          return text.trimRight();
        }
      }
    }
  }

  return text
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// Parses an MCP/built-in tool call in the forms local models emit:
///
/// 1. The fenced block documented in the system prompt:
///    ```mcp
///    {"server":"github","tool":"search_repos","arguments":{"q":"flutter"}}
///    ```
/// 2. Native assistant tool-token syntax:
///    `<|start|>assistant to=mcp<|message|>{"server":...}`
/// 3. Native built-in/server spelling with the tool name before the payload:
///    `<|start|>assistant to=builtin<|message|>web_search<|message|>{"query":"..."}`
/// 4. Atem-style function-call XML used by Muse Glimmer and similar models:
///    `<|start|>assistant to=builtin<|message|><atem:function_calls>`
///    `<atem:invoke name="builtin.web_search">...</atem:invoke>`
///
/// Returns null when [content] is a normal assistant reply, or when the
/// attempted call is malformed (the caller can keep displaying the text).
McpToolCall? parseMcpToolCall(String content) {
  final legacyFunction = _parseLegacyFunctionCall(content);
  if (legacyFunction != null) return legacyFunction;

  // 1. Fenced blocks. Models sometimes label the block json/tool instead of
  // mcp; accept those only when the payload actually looks like a tool call.
  final fencedBlocks = RegExp(
    r'```([A-Za-z0-9_-]*)\s*([\s\S]*?)```',
    caseSensitive: false,
  ).allMatches(content);
  for (final match in fencedBlocks) {
    final language = (match.group(1) ?? '').toLowerCase();
    final raw = (match.group(2) ?? '').trim();
    if (language == 'genui' || language == 'genui-json') continue;
    if (language != 'mcp' && !_looksLikeToolPayload(raw)) continue;
    final call = _toolCallFromPayload(raw);
    if (call != null) return call;
  }

  // 2. Tagged tool-call payloads: <tool_call>{...}</tool_call>,
  // <|tool_call|>{...}<|/tool_call|> or <|tool_call_end|>.
  final taggedPatterns = <RegExp>[
    RegExp(r'<tool_call>\s*([\s\S]*?)\s*</tool_call>', caseSensitive: false),
    RegExp(
      r'<\|tool_call\|>\s*([\s\S]*?)\s*(?:<\|/tool_call\|>|<\|tool_call_end\|>)',
      caseSensitive: false,
    ),
  ];
  for (final pattern in taggedPatterns) {
    final match = pattern.firstMatch(content);
    if (match == null) continue;
    final call = _toolCallFromPayload(match.group(1)!.trim());
    if (call != null) return call;
  }

  // 3. Native syntax with an arbitrary target (`mcp`, `builtin`, `functions`,
  // or a server id). Some templates omit the start token or add whitespace.
  final native = RegExp(
    r'(?:<\|start\|>\s*)?assistant\s+to\s*=\s*([A-Za-z0-9_.-]+)\s*(?:<\|message\|>)?',
    caseSensitive: false,
  ).firstMatch(content);
  if (native == null) return null;
  final rawTarget = native.group(1)!.trim();
  final targetDot = rawTarget.lastIndexOf('.');
  final targetServer = targetDot > 0
      ? rawTarget.substring(0, targetDot)
      : rawTarget;
  final targetTool = targetDot > 0 ? rawTarget.substring(targetDot + 1) : null;
  final normalizedTarget = _normalizeServerId(targetServer);
  var cursor = native.end;
  while (cursor < content.length && content[cursor].trim().isEmpty) {
    cursor++;
  }

  // Atem function-call XML:
  // to=builtin<|message|><atem:function_calls><atem:invoke
  //   name="builtin.web_search"><atem:parameter name="query">...
  final atem = _parseAtemFunctionCall(
    content.substring(cursor),
    fallbackServer: normalizedTarget,
  );
  if (atem != null) return atem;

  // Function-call syntax:
  // to=builtin<|message|>web_search(query="...")
  final callExpression = _parseCallExpression(
    content.substring(cursor),
    fallbackServer: normalizedTarget,
  );
  if (callExpression != null) return callExpression;

  // Standard payload: to=mcp<|message|>{"server":...,"tool":...}
  // or to=builtin<|message|>{"server":...,"tool":...}
  if (cursor < content.length && content[cursor] == '{') {
    final jsonEnd = _matchingBrace(content, cursor);
    if (jsonEnd < 0) return null;
    return _toolCallFromPayload(
      content.substring(cursor, jsonEnd),
      fallbackServer: normalizedTarget,
      fallbackTool: targetTool,
    );
  }

  // Named-tool form used by the model's built-in template:
  // to=builtin<|message|>web_search<|message|>{"query":"..."}
  final rest = content.substring(cursor);
  final named = RegExp(r'^([A-Za-z0-9_.-]+)\s*(?:<\|message\|>)?\s*')
      .firstMatch(rest);
  if (named == null) return null;
  final toolName = named.group(1)!;
  final jsonStart = content.indexOf('{', cursor + named.end);
  if (jsonStart < 0) return null;
  final jsonEnd = _matchingBrace(content, jsonStart);
  if (jsonEnd < 0) return null;
  return _toolCallFromPayload(
    content.substring(jsonStart, jsonEnd),
    fallbackServer: normalizedTarget,
    fallbackTool: targetTool ?? toolName,
  );
}

/// Parses the `<function name="server">=... tool="...">` form emitted by some
/// local chat templates. The function name is a server label; the tool
/// attribute identifies the callable tool.
McpToolCall? _parseLegacyFunctionCall(String content) {
  final function = RegExp(
    r'''<function\b[^>]*>\s*'''
    r'''=\s*["']([^"']+)["']\s*'''
    r'''tool\s*=\s*["']([A-Za-z0-9_.-]+)["']\s*>\s*'''
    r'''<arg_key>\s*query\s*</arg_key>\s*'''
    r'''<parameter_1>([\s\S]*?)</parameter_1>\s*</function>''',
    caseSensitive: false,
  ).firstMatch(content);
  if (function == null) return null;

  final rawArguments = function.group(3)!.trim();
  dynamic decoded;
  try {
    decoded = jsonDecode(rawArguments);
  } on FormatException {
    decoded = rawArguments;
  }
  final arguments = decoded is Map<String, dynamic>
      ? Map<String, dynamic>.from(decoded)
      : <String, dynamic>{'query': decoded};

  return McpToolCall(
    serverId: _normalizeServerId(function.group(1)),
    toolName: function.group(2)!,
    arguments: arguments,
  );
}

/// Parses `web_search(query="...")` / `github.search_repos(q="...")` emitted
/// after a native `assistant to=<target>` token.
McpToolCall? _parseCallExpression(
  String input, {
  required String fallbackServer,
}) {
  final match = RegExp(r'^\s*([A-Za-z0-9_.-]+)\s*\(').firstMatch(input);
  if (match == null) return null;
  final rawName = match.group(1)!.trim();
  final open = match.end - 1;
  final close = _matchingParen(input, open);
  if (close < 0) return null;
  final args = _parseCallArguments(input.substring(open + 1, close));
  if (args == null) return null;

  var serverId = fallbackServer == 'mcp' || fallbackServer == 'functions'
      ? 'builtin'
      : fallbackServer;
  var toolName = rawName;
  final dot = rawName.lastIndexOf('.');
  if (dot > 0 && dot < rawName.length - 1) {
    serverId = rawName.substring(0, dot);
    toolName = rawName.substring(dot + 1);
  }
  if (rawName.startsWith('mcp__')) {
    final parts = rawName.split('__');
    if (parts.length >= 3) {
      serverId = parts[1];
      toolName = parts.sublist(2).join('__');
    }
  }
  serverId = _normalizeServerId(serverId);
  if (serverId.trim().isEmpty || toolName.trim().isEmpty) return null;
  return McpToolCall(
    serverId: serverId.trim(),
    toolName: toolName.trim(),
    arguments: args,
  );
}

int _matchingParen(String input, int openIndex) {
  var depth = 0;
  var inString = false;
  var quote = '';
  var escaped = false;
  for (var i = openIndex; i < input.length; i++) {
    final char = input[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == quote) {
        inString = false;
      }
      continue;
    }
    if (char == '"' || char == "'") {
      inString = true;
      quote = char;
    } else if (char == '(') {
      depth++;
    } else if (char == ')') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

Map<String, dynamic>? _parseCallArguments(String input) {
  final args = <String, dynamic>{};
  var i = 0;
  var positional = 0;
  while (i < input.length) {
    while (i < input.length && (input[i].trim().isEmpty || input[i] == ',')) {
      i++;
    }
    if (i >= input.length) break;

    String? key;
    final keyMatch = RegExp(r'[A-Za-z_][A-Za-z0-9_.-]*')
        .matchAsPrefix(input, i);
    if (keyMatch != null) {
      var afterKey = keyMatch.end;
      while (afterKey < input.length && input[afterKey].trim().isEmpty) {
        afterKey++;
      }
      if (afterKey < input.length && input[afterKey] == '=') {
        key = keyMatch.group(0)!;
        i = afterKey + 1;
        while (i < input.length && input[i].trim().isEmpty) {
          i++;
        }
      }
    }

    final parsed = _readCallValue(input, i);
    if (parsed == null) return null;
    i = parsed.next;
    if (key == null) {
      key = positional == 0 ? 'query' : 'arg$positional';
    }
    args[key] = parsed.value;
    positional++;

    while (i < input.length && input[i].trim().isEmpty) {
      i++;
    }
    if (i < input.length && input[i] == ',') {
      i++;
    }
  }
  return args;
}

_CallValue? _readCallValue(String input, int start) {
  if (start >= input.length) return null;
  final first = input[start];
  if (first == '"' || first == "'") return _readCallString(input, start);
  if (first == '{') {
    final end = _matchingBrace(input, start);
    if (end < 0) return null;
    final raw = input.substring(start, end);
    try {
      return _CallValue(jsonDecode(raw), end);
    } catch (_) {
      return null;
    }
  }
  if (first == '[') {
    final end = _matchingDelimiter(input, start, '[', ']');
    if (end < 0) return null;
    final raw = input.substring(start, end);
    try {
      return _CallValue(jsonDecode(raw), end);
    } catch (_) {
      return null;
    }
  }
  var end = input.indexOf(',', start);
  if (end < 0) end = input.length;
  final raw = input.substring(start, end).trim();
  if (raw.isEmpty) return null;
  return _CallValue(_parseScalar(raw), end);
}

_CallValue? _readCallString(String input, int start) {
  final quote = input[start];
  final buffer = StringBuffer();
  var i = start + 1;
  while (i < input.length) {
    final char = input[i++];
    if (char == r'\' && i < input.length) {
      final next = input[i++];
      switch (next) {
        case 'n':
          buffer.write('\n');
        case 'r':
          buffer.write('\r');
        case 't':
          buffer.write('\t');
        default:
          buffer.write(next);
      }
      continue;
    }
    if (char == quote) {
      // Treat a quote as the closing quote only when it is followed by the
      // end of the argument list or a comma. This tolerates models emitting
      // unescaped quotes inside a query, e.g. query="foo "bar" baz".
      var lookahead = i;
      while (lookahead < input.length && input[lookahead].trim().isEmpty) {
        lookahead++;
      }
      if (lookahead >= input.length || input[lookahead] == ',') {
        return _CallValue(buffer.toString(), i);
      }
    }
    buffer.write(char);
  }
  return null;
}

dynamic _parseScalar(String raw) {
  if (raw == 'true') return true;
  if (raw == 'false') return false;
  if (raw == 'null') return null;
  final asInt = int.tryParse(raw);
  if (asInt != null) return asInt;
  final asDouble = double.tryParse(raw);
  if (asDouble != null) return asDouble;
  return raw;
}

int _matchingDelimiter(String input, int start, String open, String close) {
  var depth = 0;
  var inString = false;
  var quote = '';
  var escaped = false;
  for (var i = start; i < input.length; i++) {
    final char = input[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == quote) {
        inString = false;
      }
      continue;
    }
    if (char == '"' || char == "'") {
      inString = true;
      quote = char;
    } else if (char == open) {
      depth++;
    } else if (char == close) {
      depth--;
      if (depth == 0) return i + 1;
    }
  }
  return -1;
}

class _CallValue {
  const _CallValue(this.value, this.next);
  final dynamic value;
  final int next;
}

/// Parses `<atem:function_calls><atem:invoke name="server.tool">
/// <atem:parameter name="...">value</atem:parameter></atem:invoke>...`
/// (also without the `atem:` namespace). Returns null unless the block contains
/// a complete invoke/parameter structure.
McpToolCall? _parseAtemFunctionCall(
  String input, {
  required String fallbackServer,
}) {
  final callBlock = RegExp(
    r'<\s*(?:[A-Za-z0-9_]+:)?function_calls\b',
    caseSensitive: false,
  ).firstMatch(input);
  if (callBlock == null) return null;

  final invoke = RegExp(
    r'''<\s*(?:[A-Za-z0-9_]+:)?invoke\b[^>]*\bname\s*=\s*["']([^"']+)["'][^>]*>''',
    caseSensitive: false,
  ).firstMatch(input.substring(callBlock.start));
  if (invoke == null) return null;

  final rawName = invoke.group(1)!.trim();
  if (rawName.isEmpty) return null;
  var serverId = fallbackServer == 'mcp' || fallbackServer == 'functions'
      ? 'builtin'
      : fallbackServer;
  var toolName = rawName;
  final dot = rawName.lastIndexOf('.');
  if (dot > 0 && dot < rawName.length - 1) {
    serverId = rawName.substring(0, dot);
    toolName = rawName.substring(dot + 1);
  }
  if (rawName.startsWith('mcp__')) {
    final parts = rawName.split('__');
    if (parts.length >= 3) {
      serverId = parts[1];
      toolName = parts.sublist(2).join('__');
    }
  }
  serverId = _normalizeServerId(serverId);
  if (serverId.trim().isEmpty || toolName.trim().isEmpty) return null;

  final bodyStart = callBlock.start + invoke.end;
  final close = RegExp(
    r'<\s*/\s*(?:[A-Za-z0-9_]+:)?invoke\s*>',
    caseSensitive: false,
  ).firstMatch(input.substring(bodyStart));
  final bodyEnd = close == null ? input.length : bodyStart + close.start;
  final body = input.substring(bodyStart, bodyEnd);
  final parameters = RegExp(
    r'''<\s*(?:[A-Za-z0-9_]+:)?parameter\b[^>]*\bname\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)<\s*/\s*(?:[A-Za-z0-9_]+:)?parameter\s*>''',
    caseSensitive: false,
  );
  final arguments = <String, dynamic>{};
  for (final match in parameters.allMatches(body)) {
    final name = match.group(1)!.trim();
    if (name.isEmpty) continue;
    arguments[name] = _parseAtemParameterValue(match.group(2) ?? '');
  }
  return McpToolCall(
    serverId: serverId.trim(),
    toolName: toolName.trim(),
    arguments: arguments,
  );
}

dynamic _parseAtemParameterValue(String raw) {
  final value = _decodeXmlEntities(raw).trim();
  if (value == 'true') return true;
  if (value == 'false') return false;
  if (value == 'null') return null;
  final asInt = int.tryParse(value);
  if (asInt != null) return asInt;
  final asDouble = double.tryParse(value);
  if (asDouble != null) return asDouble;
  if ((value.startsWith('{') && value.endsWith('}')) ||
      (value.startsWith('[') && value.endsWith(']'))) {
    try {
      return jsonDecode(value);
    } catch (_) {}
  }
  return value;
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
  // Decode ampersands last so "&amp;lt;" becomes the literal "&lt;".
  return out.replaceAll('&amp;', '&');
}

bool _isValidCodePoint(int code) =>
    code >= 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF);

String _normalizeServerId(String? raw) {
  final server = (raw ?? '').trim();
  if (server.isEmpty || server == 'mcp' || server == 'functions') {
    return 'builtin';
  }
  if (server.startsWith('mcp.')) return server.substring(4);
  if (server.startsWith('functions.')) return server.substring(10);
  return server;
}

bool _looksLikeToolPayload(String raw) {
  try {
    Object? decoded = jsonDecode(raw);
    if (decoded is List && decoded.isNotEmpty) decoded = decoded.first;
    if (decoded is! Map) return false;
    if (decoded.containsKey('server') ||
        decoded.containsKey('serverId') ||
        decoded.containsKey('tool') ||
        decoded.containsKey('arguments') ||
        decoded.containsKey('args') ||
        decoded.containsKey('parameters') ||
        decoded['function'] is Map) {
      return true;
    }
    final name = decoded['name'];
    return name is String &&
        const {
          'web_search',
          'fetch',
          'current_time',
          'calculator',
          'search_chat_history',
        }.contains(name);
  } catch (_) {
    return false;
  }
}

McpToolCall? _toolCallFromPayload(
  String raw, {
  String? fallbackServer,
  String? fallbackTool,
}) {
  try {
    Object? decoded = jsonDecode(raw);
    if (decoded is List && decoded.isNotEmpty) decoded = decoded.first;
    if (decoded is! Map) return null;

    // Named-tool form: the tool name came from the syntax before the JSON
    // payload, so the whole object is arguments — even when an argument is
    // itself called `name`, `tool`, or `server`.
    if (fallbackServer != null && fallbackTool != null) {
      final server = _normalizeServerId(fallbackServer);
      final tool = fallbackTool.trim();
      if (server.isEmpty || tool.isEmpty) return null;
      return McpToolCall(
        serverId: server,
        toolName: tool,
        arguments: Map<String, dynamic>.from(decoded),
      );
    }

    Map<dynamic, dynamic> payload = decoded;
    if (payload['function'] is Map) {
      final fn = payload['function'] as Map;
      if (fn['name'] is String && (fn['name'] as String).trim().isNotEmpty) {
        payload = fn;
      }
    }

    final hasServerKey =
        payload.containsKey('server') || payload.containsKey('serverId');
    String? server;
    if (hasServerKey) {
      final rawServer = payload['server'] ?? payload['serverId'];
      if (rawServer is! String || rawServer.trim().isEmpty) return null;
      server = rawServer.trim();
    }

    var tool = payload['tool'] ?? payload['name'] ?? fallbackTool;
    if (tool is! String || tool.trim().isEmpty) return null;
    tool = tool.trim();
    server ??= fallbackServer;

    if (tool.startsWith('mcp__')) {
      final parts = tool.split('__');
      if (parts.length >= 3) {
        server = parts[1];
        tool = parts.sublist(2).join('__');
      }
    } else if (server == null || server.trim().isEmpty) {
      final dot = tool.lastIndexOf('.');
      if (dot > 0 && dot < tool.length - 1) {
        server = tool.substring(0, dot);
        tool = tool.substring(dot + 1);
      }
    } else {
      final normalized = _normalizeServerId(server);
      if (tool.startsWith('$normalized.')) {
        tool = tool.substring(normalized.length + 1);
      }
      server = normalized;
    }

    server = _normalizeServerId(server);
    if (server.isEmpty || tool.isEmpty) return null;

    Object? rawArguments =
        payload['arguments'] ??
        payload['args'] ??
        payload['parameters'] ??
        payload['input'];
    if (rawArguments is String) {
      rawArguments = jsonDecode(rawArguments);
    }
    Map<String, dynamic> arguments;
    if (rawArguments is Map) {
      arguments = Map<String, dynamic>.from(rawArguments);
    } else if (rawArguments == null) {
      // Some models put the arguments beside server/tool at the top level.
      const reserved = {
        'server',
        'serverId',
        'tool',
        'name',
        'arguments',
        'args',
        'parameters',
        'input',
        'function',
        'type',
        'id',
      };
      arguments = {
        for (final entry in payload.entries)
          if (!reserved.contains(entry.key.toString()))
            entry.key.toString(): entry.value,
      };
    } else {
      return null;
    }
    return McpToolCall(serverId: server, toolName: tool, arguments: arguments);
  } catch (_) {
    return null;
  }
}

/// Index of the `}` that closes the object starting at [start], respecting
/// JSON strings and escapes. Returns -1 when the object is unterminated.
int _matchingBrace(String input, int start) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = start; i < input.length; i++) {
    final char = input[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == '"') {
        inString = false;
      }
      continue;
    }
    if (char == '"') {
      inString = true;
    } else if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
      if (depth == 0) return i + 1;
    }
  }
  return -1;
}

/// One executed (or denied) MCP tool call, kept with the assistant message
/// so the UI can show a collapsible tool-used card. Persisted in
/// messages.tool_calls (schema v4).
class McpToolTrace {
  const McpToolTrace({
    required this.serverId,
    required this.toolName,
    required this.arguments,
    this.result,
    this.error,
  });

  final String serverId;
  final String toolName;
  final Map<String, dynamic> arguments;
  final String? result;
  final String? error;

  bool get failed => error != null;

  Map<String, dynamic> toJson() => {
    'server': serverId,
    'tool': toolName,
    'arguments': arguments,
    if (result != null) 'result': result,
    if (error != null) 'error': error,
  };

  static McpToolTrace? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final server = raw['server'];
    final tool = raw['tool'];
    if (server is! String || tool is! String) return null;
    final args = raw['arguments'];
    final result = raw['result'];
    final error = raw['error'];
    return McpToolTrace(
      serverId: server,
      toolName: tool,
      arguments: args is Map ? Map<String, dynamic>.from(args) : const {},
      result: result is String ? result : null,
      error: error is String ? error : null,
    );
  }

  static List<McpToolTrace> listFromJson(String? encoded) {
    if (encoded == null || encoded.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! List) return const [];
      return decoded
          .map(McpToolTrace.fromJson)
          .whereType<McpToolTrace>()
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<McpToolTrace> traces) =>
      jsonEncode(traces.map((t) => t.toJson()).toList());
}

/// Request shown to the user before a tool is executed.
class McpToolApprovalRequest {
  const McpToolApprovalRequest({
    required this.serverId,
    required this.toolName,
    required this.arguments,
  });

  final String serverId;
  final String toolName;
  final Map<String, dynamic> arguments;
}
