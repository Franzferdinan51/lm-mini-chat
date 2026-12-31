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

  test(
    'buildMcpToolsPrompt hides schemas behind search_tools for big catalogs',
    () {
      final tools = [
        for (var i = 0; i < maxInlineMcpTools + 1; i++)
          McpTool(
            serverId: 'big',
            name: 'tool_$i',
            description: 'Does thing $i in a very long description.',
            inputSchema: const {
              'type': 'object',
              'properties': {
                'q': {'type': 'string'},
              },
            },
          ),
        const McpTool(
          serverId: 'builtin',
          name: 'search_tools',
          description: 'Search connector tools',
          inputSchema: {
            'type': 'object',
            'properties': {
              'query': {'type': 'string'},
            },
          },
        ),
      ];
      final prompt = buildMcpToolsPrompt(tools);
      expect(prompt, contains('tool="tool_0"'));
      expect(prompt, contains('Connector tool input schemas are omitted'));
      expect(prompt, contains('search_tools'));
      expect(
        prompt,
        isNot(
          contains('Does thing 0 in a very long description. input schema:'),
        ),
      );
    },
  );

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

  test('parses fetch call after a prose progress line', () {
    final call = parseMcpToolCall(
      'No active alerts right now. I\'ll pull tonight\'s hourly forecast to '
      'check for storms, wind, or severe risk.'
      '<|start|>assistant to=mcp<|message|>'
      '{"server":"builtin","tool":"fetch","arguments":'
      '{"url":"https://api.weather.gov/gridpoints/ILN/44,69/forecast/hourly",'
      '"max_chars":12000}}',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'fetch');
    expect(call.arguments['max_chars'], 12000);
  });

  test('stripToolCallMarkup removes leaked native markup and keeps prose', () {
    const raw =
        'No active alerts right now. I\'ll pull tonight\'s hourly '
        'forecast to check for storms, wind, or severe risk.'
        '<|start|>assistant to=mcp<|message|>'
        '{"server":"builtin","tool":"fetch","arguments":'
        '{"url":"https://api.weather.gov/gridpoints/ILN/44,69/forecast/hourly",'
        '"max_chars":12000}}';
    final cleaned = stripToolCallMarkup(raw);
    expect(
      cleaned,
      'No active alerts right now. I\'ll pull tonight\'s hourly forecast to '
      'check for storms, wind, or severe risk.',
    );
    expect(cleaned.contains('<|'), isFalse);
    expect(cleaned.contains('max_chars'), isFalse);
  });

  test('stripToolCallMarkup holds back a split opener while streaming', () {
    expect(stripToolCallMarkup('Checking <|sta', streaming: true), 'Checking');
    expect(
      stripToolCallMarkup(
        'Checking <|start|>assistant to=mcp<|me',
        streaming: true,
      ),
      'Checking',
    );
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
    expect(
      call.arguments['query'],
      'incoai splash NemoChonk Mistral 5 Muse Glimmer 1.5',
    );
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

  test(
    'atem XML decodes escaped entities once and ignores bad code points',
    () {
      final call = parseMcpToolCall(
        '<|start|>assistant to=builtin<|message|>'
        '<function_calls><invoke name="builtin.fetch">'
        '<parameter name="query">&amp;lt; &#999999999;</parameter>'
        '</invoke></function_calls>',
      );
      expect(call, isNotNull);
      expect(call!.arguments['query'], '&lt; &#999999999;');
    },
  );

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

  test('parses fenced JSON with name and arguments as builtin', () {
    final call = parseMcpToolCall(
      '```json\n'
      '{"name":"web_search","arguments":{"query":"flutter docs"}}\n'
      '```',
    );
    expect(call, isNotNull);
    expect(call!.serverId, 'builtin');
    expect(call.toolName, 'web_search');
    expect(call.arguments['query'], 'flutter docs');

    final bare = parseMcpToolCall(
      '```\n'
      '{"server":"builtin","tool":"fetch","arguments":'
      '{"url":"https://example.com"}}\n'
      '```',
    );
    expect(bare, isNotNull);
    expect(bare!.serverId, 'builtin');
    expect(bare.toolName, 'fetch');
    expect(bare.arguments['url'], 'https://example.com');
  });

  test('parses fenced MCP with name only and top-level arguments', () {
    final named = parseMcpToolCall(
      '```mcp\n{"name":"current_time","timezone":"utc"}\n```',
    );
    expect(named, isNotNull);
    expect(named!.serverId, 'builtin');
    expect(named.toolName, 'current_time');
    expect(named.arguments['timezone'], 'utc');

    final topLevel = parseMcpToolCall(
      '```mcp\n{"server":"gh","tool":"search_repos","q":"flutter"}\n```',
    );
    expect(topLevel, isNotNull);
    expect(topLevel!.serverId, 'gh');
    expect(topLevel.toolName, 'search_repos');
    expect(topLevel.arguments['q'], 'flutter');
  });

  test('parses tagged tool_call payloads', () {
    final xml = parseMcpToolCall(
      '<tool_call>\n'
      '{"name":"calculator","arguments":{"expression":"2+2"}}\n'
      '</tool_call>',
    );
    expect(xml, isNotNull);
    expect(xml!.serverId, 'builtin');
    expect(xml.toolName, 'calculator');
    expect(xml.arguments['expression'], '2+2');

    final special = parseMcpToolCall(
      '<|tool_call|>'
      '{"name":"fetch","arguments":"{\\"url\\":\\"https://example.com\\"}"}'
      '<|/tool_call|>',
    );
    expect(special, isNotNull);
    expect(special!.toolName, 'fetch');
    expect(special.arguments['url'], 'https://example.com');
  });

  test('parses functions and dotted builtin native targets', () {
    final functions = parseMcpToolCall(
      '<|start|>assistant to=functions.web_search<|message|>'
      '{"query":"flutter"}',
    );
    expect(functions, isNotNull);
    expect(functions!.serverId, 'builtin');
    expect(functions.toolName, 'web_search');
    expect(functions.arguments['query'], 'flutter');

    final dotted = parseMcpToolCall(
      '<|start|>assistant to=builtin.fetch<|message|>'
      '{"url":"https://example.com"}',
    );
    expect(dotted, isNotNull);
    expect(dotted!.serverId, 'builtin');
    expect(dotted.toolName, 'fetch');
    expect(dotted.arguments['url'], 'https://example.com');
  });

  test('parses OpenAI-style function payloads and mcp__ tool names', () {
    final nested = parseMcpToolCall(
      '```json\n'
      '{"type":"function","function":{"name":"web_search",'
      '"arguments":"{\\"query\\":\\"nested\\"}"}}\n'
      '```',
    );
    expect(nested, isNotNull);
    expect(nested!.serverId, 'builtin');
    expect(nested.toolName, 'web_search');
    expect(nested.arguments['query'], 'nested');

    final prefixed = parseMcpToolCall(
      '<tool_call>'
      '{"name":"mcp__github__search_repos","arguments":{"q":"flutter"}}'
      '</tool_call>',
    );
    expect(prefixed, isNotNull);
    expect(prefixed!.serverId, 'github');
    expect(prefixed.toolName, 'search_repos');
    expect(prefixed.arguments['q'], 'flutter');
  });
}
