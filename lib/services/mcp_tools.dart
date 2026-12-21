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
String buildMcpToolsPrompt(List<McpTool> tools) {
  if (tools.isEmpty) return '';
  final buffer = StringBuffer()
    ..writeln('You can use external MCP tools (connectors) to answer the user.')
    ..writeln('Available tools:');
  for (final tool in tools) {
    final schema = jsonEncode(tool.inputSchema);
    final description = tool.description.replaceAll(RegExp(r'\s+'), ' ').trim();
    buffer.writeln(
      '- server="${tool.serverId}" tool="${tool.name}": '
      '${description.isEmpty ? 'No description.' : description} '
      'input schema: ${schema.length > 700 ? '${schema.substring(0, 700)}…' : schema}',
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
    'the result, then you must answer the user. Call at most one tool per '
    'reply and never repeat the exact same call. Only use a tool if it is '
    'listed above. Do not mention this internal block format to the user.',
  );
  return buffer.toString().trim();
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
///
/// Returns null when [content] is a normal assistant reply, or when the
/// attempted call is malformed (the caller can keep displaying the text).
McpToolCall? parseMcpToolCall(String content) {
  final fenced = RegExp(r'```mcp\s*([\s\S]*?)```', caseSensitive: false)
      .firstMatch(content);
  if (fenced != null) {
    return _toolCallFromPayload(fenced.group(1)!.trim());
  }

  // Native syntax with an arbitrary target (`mcp`, `builtin`, or a server id).
  // Some templates omit the start token or add whitespace around `to=`.
  final native = RegExp(
    r'(?:<\|start\|>\s*)?assistant\s+to\s*=\s*([A-Za-z0-9_.-]+)\s*(?:<\|message\|>)?',
    caseSensitive: false,
  ).firstMatch(content);
  if (native == null) return null;
  final target = native.group(1)!.trim();
  var cursor = native.end;
  while (cursor < content.length && content[cursor].trim().isEmpty) {
    cursor++;
  }

  // Standard payload: to=mcp<|message|>{"server":...,"tool":...}
  // or to=builtin<|message|>{"server":...,"tool":...}
  if (cursor < content.length && content[cursor] == '{') {
    final jsonEnd = _matchingBrace(content, cursor);
    if (jsonEnd < 0) return null;
    return _toolCallFromPayload(
      content.substring(cursor, jsonEnd),
      fallbackServer: target,
    );
  }

  // Named-tool form used by the model's built-in template:
  // to=builtin<|message|>web_search<|message|>{"query":"..."}
  final rest = content.substring(cursor);
  final named =
      RegExp(r'^([A-Za-z0-9_.-]+)\s*(?:<\|message\|>)?\s*').firstMatch(rest);
  if (named == null) return null;
  final toolName = named.group(1)!;
  final jsonStart = content.indexOf('{', cursor + named.end);
  if (jsonStart < 0) return null;
  final jsonEnd = _matchingBrace(content, jsonStart);
  if (jsonEnd < 0) return null;
  return _toolCallFromPayload(
    content.substring(jsonStart, jsonEnd),
    fallbackServer: target,
    fallbackTool: toolName,
  );
}

McpToolCall? _toolCallFromPayload(
  String raw, {
  String? fallbackServer,
  String? fallbackTool,
}) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;

    // Named-tool form has no server/tool keys: the whole object is arguments.
    final hasEnvelope = decoded.containsKey('server') ||
        decoded.containsKey('serverId') ||
        decoded.containsKey('tool') ||
        decoded.containsKey('name');
    if (!hasEnvelope && fallbackServer != null && fallbackTool != null) {
      return McpToolCall(
        serverId: fallbackServer,
        toolName: fallbackTool,
        arguments: Map<String, dynamic>.from(decoded),
      );
    }

    final server = decoded['server'] ?? decoded['serverId'] ?? fallbackServer;
    final tool = decoded['tool'] ?? decoded['name'] ?? fallbackTool;
    if (server is! String || tool is! String) return null;
    if (server.trim().isEmpty || tool.trim().isEmpty) return null;
    var arguments = decoded['arguments'] ?? decoded['args'];
    if (arguments is String) {
      arguments = jsonDecode(arguments);
    }
    return McpToolCall(
      serverId: server.trim(),
      toolName: tool.trim(),
      arguments: arguments is Map
          ? Map<String, dynamic>.from(arguments)
          : <String, dynamic>{},
    );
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
