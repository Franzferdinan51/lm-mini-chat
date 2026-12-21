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

/// Parses the first ```mcp tool call block in [content], or null when the
/// assistant replied normally.
McpToolCall? parseMcpToolCall(String content) {
  final match = RegExp(r'```mcp\s*([\s\S]*?)```', caseSensitive: false)
      .firstMatch(content);
  if (match == null) return null;
  try {
    final decoded = jsonDecode(match.group(1)!.trim());
    if (decoded is! Map) return null;
    final server = decoded['server'] ?? decoded['serverId'];
    final tool = decoded['tool'] ?? decoded['name'];
    if (server is! String || tool is! String) return null;
    var arguments = decoded['arguments'];
    if (arguments is String) {
      arguments = jsonDecode(arguments);
    }
    return McpToolCall(
      serverId: server,
      toolName: tool,
      arguments: arguments is Map
          ? Map<String, dynamic>.from(arguments)
          : <String, dynamic>{},
    );
  } catch (_) {
    return null;
  }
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
