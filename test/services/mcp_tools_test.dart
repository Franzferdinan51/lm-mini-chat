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

  test('parses native assistant to=mcp tool-token syntax', () {
    final call = parseMcpToolCall(
      'Checking the Hub first. <|start|>assistant to=mcp<|message|>'
      '{"server":"huggingface","tool":"hf_fs","arguments":'
      '{"operations":[{"cmd":"search","args":["hf://models","Mistral"]}]}}',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'huggingface');
    expect(call.toolName, 'hf_fs');
    final operations = call.arguments['operations'] as List<dynamic>;
    expect(operations, hasLength(1));
    expect((operations.first as Map)['cmd'], 'search');
  });

  test('parses native syntax with braces inside quoted arguments', () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=mcp<|message|>'
      '{"server":"notes","tool":"search","arguments":'
      '{"query":"a } not a brace","nested":{"ok":true}}}',
    );
    expect(call, isNotNull);
    expect(call!.arguments['query'], 'a } not a brace');
    expect((call.arguments['nested'] as Map)['ok'], isTrue);
  });

  test('parses builtin named-tool syntax with tool name and payload', () {
    final call = parseMcpToolCall(
      'Checking GitHub and the Hub deep — looking for Inco\'s Muse Glimmer '
      '1.5 and any new commits.<|start|>assistant to=builtin<|message|>'
      'web_search<|message|>'
      '{"query":"incoai Muse Glimmer 1.5 Splash GitHub"}',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'web_search');
    expect(call.arguments['query'], 'incoai Muse Glimmer 1.5 Splash GitHub');
  });

  test('parses builtin named-tool syntax for fetch with nested arguments', () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=builtin<|message|>fetch<|message|>'
      '{"url":"https://example.com","max_chars":4000}',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'fetch');
    expect(call.arguments['url'], 'https://example.com');
    expect(call.arguments['max_chars'], 4000);
  });

  test('named-tool payload keeps arguments whose key is name', () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=builtin<|message|>create_issue<|message|>'
      '{"name":"Crash on launch","title":"Fix it"}',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'create_issue');
    expect(call.arguments['name'], 'Crash on launch');
    expect(call.arguments['title'], 'Fix it');
  });

  test('maps generic mcp target to builtin for built-in tools', () {
    final named = parseMcpToolCall(
      '<|start|>assistant to=mcp<|message|>web_search<|message|>'
      '{"query":"flutter"}',
    );
    expect(named, isNotNull);
    expect(named!.serverId, 'builtin');
    expect(named.toolName, 'web_search');

    final dotted = parseMcpToolCall(
      '<|start|>assistant to=mcp<|message|>mcp.web_search(query="flutter")',
    );
    expect(dotted, isNotNull);
    expect(dotted!.serverId, 'builtin');
    expect(dotted.toolName, 'web_search');
  });

  test('parses atem function_calls XML with builtin.web_search', () {
    final call = parseMcpToolCall(
      'Hub list shows no NemoChonk — now searching the full Hub and GitHub '
      'for any Mistral 5 / NemoChonk Splash entry.'
      '<|start|>assistant to=builtin<|message|><atem:function_calls>'
      '<atem:invoke name="builtin.web_search">'
      '<atem:parameter name="query">incoai splash NemoChonk Mistral 5 '
      'Muse Glimmer 1.5</atem:parameter>'
      '<atem:parameter name="limit">10</atem:parameter>'
      '</atem:invoke></atem:function_calls>',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'web_search');
    expect(call.arguments['query'],
        'incoai splash NemoChonk Mistral 5 Muse Glimmer 1.5');
    expect(call.arguments['limit'], 10);
  });

  test('parses atem XML without namespace and decodes entities', () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=builtin<|message|>'
      '<function_calls><invoke name="builtin.fetch">'
      '<parameter name="url">https://example.com/?a=1&amp;b=2</parameter>'
      '<parameter name="max_chars">2500</parameter>'
      '</invoke></function_calls>',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'fetch');
    expect(call.arguments['url'], 'https://example.com/?a=1&b=2');
    expect(call.arguments['max_chars'], 2500);
  });

  test('atem XML decodes escaped entities once and ignores bad code points',
      () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=builtin<|message|>'
      '<function_calls><invoke name="builtin.fetch">'
      '<parameter name="query">&amp;lt; &#999999999;</parameter>'
      '</invoke></function_calls>',
    );
    expect(call, isNotNull);
    expect(call!.arguments['query'], '&lt; &#999999999;');
  });

  test('parses builtin function-call syntax with quoted query', () {
    final call = parseMcpToolCall(
      'Searching GitHub directly for Splash support, Muse Glimmer 1.5, and '
      'any Mistral 5 / NemoChonk PRs.'
      r'''<|start|>assistant to=builtin<|message|>web_search(query="incoai splash \"Muse Glimmer 1.5\" OR NemoChonk OR \"Mistral 5\"")''',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'web_search');
    expect(
      call.arguments['query'],
      'incoai splash "Muse Glimmer 1.5" OR NemoChonk OR "Mistral 5"',
    );
  });

  test('parses unescaped inner quotes in a function-call query', () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=builtin<|message|>'
      'web_search(query="incoai splash "Muse Glimmer 1.5" OR NemoChonk '
      'OR "Mistral 5"")',
    );
    expect(call, isNotNull);
    expect(call!.toolName, 'web_search');
    expect(
      call.arguments['query'],
      'incoai splash "Muse Glimmer 1.5" OR NemoChonk OR "Mistral 5"',
    );
  });

  test('parses function-call syntax with multiple arguments', () {
    final call = parseMcpToolCall(
      '<|start|>assistant to=builtin<|message|>'
      'web_search(query="latest news", limit=10)',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'web_search');
    expect(call.arguments['query'], 'latest news');
    expect(call.arguments['limit'], 10);
  });

  test('malformed or unterminated native tool calls are ignored', () {
    expect(
      parseMcpToolCall('<|start|>assistant to=mcp<|message|>{"server":"hf"'),
      isNull,
    );
    expect(
      parseMcpToolCall('<|start|>assistant to=mcp<|message|>not json'),
      isNull,
    );
    expect(
      parseMcpToolCall(
        '<|start|>assistant to=mcp<|message|>{"server":"","tool":"x"}',
      ),
      isNull,
    );
  });

  test('normal replies do not look like tool calls', () {
    expect(parseMcpToolCall('Just a normal answer.'), isNull);
    expect(parseMcpToolCall('```mcp\nnot json\n```'), isNull);
  });
}
