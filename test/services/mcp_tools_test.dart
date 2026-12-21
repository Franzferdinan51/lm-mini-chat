import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';
import 'package:lm_mini_chat/services/mcp_tools.dart';

void main() {
  const tool = McpTool(
    serverId: 'github',
    name: 'search_repos',
    description: 'Search repositories',
    inputSchema: {'type': 'object'},
  );

  test('buildMcpToolsPrompt lists tools and the call format', () {
    final prompt = buildMcpToolsPrompt([tool]);
    expect(prompt, contains('server="github" tool="search_repos"'));
    expect(prompt, contains('```mcp'));
    expect(prompt, contains('Do not invent tool results'));
  });

  test('parseMcpToolCall parses the fenced block', () {
    final call = parseMcpToolCall(
      '```mcp\n'
      '{"server":"github","tool":"search_repos","arguments":{"q":"flutter"}}'
      '\n```',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'github');
    expect(call.toolName, 'search_repos');
    expect(call.arguments['q'], 'flutter');
  });

  test('normal replies do not look like tool calls', () {
    expect(parseMcpToolCall('Just a normal answer.'), isNull);
    expect(parseMcpToolCall('```mcp\nnot json\n```'), isNull);
  });
}
