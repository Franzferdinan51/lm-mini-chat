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
