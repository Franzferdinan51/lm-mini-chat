import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'mcp_client.dart';
import 'web_search_service.dart';

/// Built-in tools the app can hand to any model without an MCP server.
///
/// They are executed locally by the app, but follow the exact same tool-call
/// prompt/approval/trace path as MCP connector tools, so the user sees them
/// in the "Tool used" card and can allow or deny them.
const String builtinServerId = 'builtin';

class BuiltinToolException implements Exception {
  const BuiltinToolException(this.message, {this.rateLimited = false});

  final String message;
  final bool rateLimited;

  @override
  String toString() => message;
}

/// Tools offered to the model. `web_search` is only advertised when a search
/// provider is configured, because otherwise it cannot succeed.
List<McpTool> builtinTools({
  required bool webSearchEnabled,
  bool memoryEnabled = false,
  bool notebookEnabled = false,
  bool searchToolsEnabled = false,
  bool delegationEnabled = false,
}) => [
  if (delegationEnabled)
    const McpTool(
      serverId: builtinServerId,
      name: 'delegate_task',
      description:
          'Delegate a focused subtask to a fresh isolated model that cannot '
          'see this chat or use tools. Give it all needed context in the task; '
          'it returns a concise report. Use for a separable research, analysis, '
          'or drafting job, not for simple chatter or tasks needing connectors.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'task': {
            'type': 'string',
            'description': 'The specific subtask to complete.',
          },
          'context': {
            'type': 'string',
            'description':
                'Relevant facts, excerpts, constraints, or desired format.',
          },
          'model': {
            'type': 'string',
            'description':
                'Optional server model id to run this subagent on (e.g. a '
                'larger or specialist model from the model list). Omit to '
                'use the current chat model.',
          },
        },
        'required': ['task'],
      },
    ),
  const McpTool(
    serverId: builtinServerId,
    name: 'todo',
    description:
        'Maintain a visible task plan for multi-step work. Use set at the '
        'start of a complex task to list concrete steps, and update to mark '
        'items in_progress or completed as you progress. The user sees a '
        'live checklist card above the chat composer. Skip for simple '
        'one-step questions.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'action': {
          'type': 'string',
          'enum': ['set', 'update', 'view', 'clear'],
          'description': 'Defaults to set when items are provided.',
        },
        'items': {
          'type': 'array',
          'description':
              'Steps for set: plain strings or {"content": "...", "status": '
              '"pending|in_progress|completed|cancelled"} objects.',
          'items': <String, dynamic>{},
        },
        'index': {
          'type': 'integer',
          'description': '1-based step number for a single update.',
        },
        'status': {
          'type': 'string',
          'enum': ['pending', 'in_progress', 'completed', 'cancelled'],
          'description': 'New status for update.',
        },
        'content': {
          'type': 'string',
          'description': 'Optional revised step text for update.',
        },
      },
    },
  ),
  if (searchToolsEnabled)
    const McpTool(
      serverId: builtinServerId,
      name: 'search_tools',
      description:
          'Search the connected connector tools and return matching tool '
          'descriptions and full input schemas. Use before calling a '
          'connector tool when its input arguments are unclear; this reads '
          'the tool catalog only and never runs a connector tool.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'description': 'What you want to do, or a tool name.',
          },
          'limit': {
            'type': 'integer',
            'description': 'Maximum matches, 1-10 (default 6).',
          },
        },
        'required': ['query'],
      },
    ),
  const McpTool(
    serverId: builtinServerId,
    name: 'fetch',
    description:
        'Fetch a public http(s) URL and return its readable text. '
        'Use for documentation, articles, release notes, or any page '
        'the user asks you to read.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'url': {'type': 'string', 'description': 'Full http(s) URL.'},
        'max_chars': {
          'type': 'integer',
          'description': 'Maximum characters to return (default 12000).',
        },
      },
      'required': ['url'],
    },
  ),
  if (webSearchEnabled)
    const McpTool(
      serverId: builtinServerId,
      name: 'web_search',
      description:
          'Search the web with the provider configured in Settings and '
          'return ranked results (title, URL, snippet). Use when the '
          'answer depends on current or external information.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
          'limit': {
            'type': 'integer',
            'description': 'Number of results, 1-10 (default 5).',
          },
        },
        'required': ['query'],
      },
    ),
  const McpTool(
    serverId: builtinServerId,
    name: 'current_time',
    description:
        'Return the current date/time on this device. Optionally pass '
        'timezone="utc" to get UTC.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'timezone': {
          'type': 'string',
          'description': 'Either "local" (default) or "utc".',
        },
      },
    },
  ),
  const McpTool(
    serverId: builtinServerId,
    name: 'search_chat_history',
    description:
        'Search the user saved chat history for messages containing '
        'the query. Use when the user refers to something from an '
        'earlier conversation.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'query': {'type': 'string'},
        'limit': {
          'type': 'integer',
          'description': 'Maximum matches, 1-20 (default 8).',
        },
      },
      'required': ['query'],
    },
  ),
  if (memoryEnabled)
    const McpTool(
      serverId: builtinServerId,
      name: 'memory',
      description:
          'Read or update persistent memory carried across future chats. '
          'Use only for durable facts: the user\'s preferences, role, '
          'ongoing projects, or stable environment details. Never store '
          'passwords, API keys, or temporary task state. Actions: view '
          'returns both stores; add appends a new paragraph; patch '
          'replaces old_text with content; remove deletes the paragraph '
          'containing old_text. target '
          'defaults to "memory" (your notes); use "user" for who the '
          'user is.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': ['view', 'add', 'patch', 'remove'],
          },
          'target': {
            'type': 'string',
            'enum': ['memory', 'user'],
          },
          'content': {
            'type': 'string',
            'description': 'New text for add or patch.',
          },
          'old_text': {
            'type': 'string',
            'description': 'Existing text to replace or remove.',
          },
        },
        'required': ['action'],
      },
    ),
  if (notebookEnabled) ...const [
    McpTool(
      serverId: builtinServerId,
      name: 'skill_manage',
      description:
          'Hermes-style skill self-management for the local skills catalog. '
          'Use create after working out a non-trivial reusable workflow, '
          'patch after the user corrects your approach or you hit a pitfall '
          'worth preventing next time, and delete only for a skill the user '
          'asks to remove. Write lessons, not logs: imperative steps with the '
          'reason each pitfall happens, never session narration, PR/issue '
          'numbers, or dates. Use load_skill first to read exact text before '
          'patching.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': ['create', 'patch', 'delete', 'view'],
          },
          'name': {'type': 'string'},
          'description': {
            'type': 'string',
            'description':
                'One-line trigger description (under 200 chars) for create.',
          },
          'instructions': {
            'type': 'string',
            'description':
                'Full step-by-step instructions for create, or replacement '
                'body when patching without old_text (requires overwrite).',
          },
          'old_text': {
            'type': 'string',
            'description': 'Exact unique substring to replace for patch.',
          },
          'new_text': {
            'type': 'string',
            'description': 'Replacement text for patch.',
          },
          'overwrite': {'type': 'boolean'},
        },
        'required': ['action', 'name'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'jot_note',
      description:
          'Append a timestamped entry to the local daily notebook '
          '(notes/YYYY-MM-DD.md). Use for journal entries, meeting notes, '
          'and things the user wants to keep. Durable personal facts still '
          'belong in the memory tool.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'text': {'type': 'string', 'description': 'The note text to save.'},
          'date': {
            'type': 'string',
            'description': 'Optional date YYYY-MM-DD; defaults to today.',
          },
        },
        'required': ['text'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'read_notes',
      description:
          'Read a local daily notebook note or the reminders list. target is '
          '"today" (default), "reminders", or a YYYY-MM-DD date.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'target': {
            'type': 'string',
            'description':
                '"today", "reminders", or YYYY-MM-DD (default today).',
          },
        },
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'list_notes',
      description:
          'List recent local daily notebook notes, newest first, with '
          'short previews.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'limit': {
            'type': 'integer',
            'description': 'Number of notes to list, 1-60 (default 14).',
          },
        },
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'search_notes',
      description:
          'Keyword search across local daily notes, REMINDERS.md, and saved '
          'skills. Use search_chat_history for earlier chat messages.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string'},
          'limit': {
            'type': 'integer',
            'description': 'Maximum matches, 1-50 (default 30).',
          },
        },
        'required': ['query'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'load_skill',
      description:
          'Load the full Markdown instructions for a saved skill. The '
          'system prompt lists available skill names and descriptions; '
          'call this only when the current task matches one.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'name': {
            'type': 'string',
            'description': 'Skill name from the Skills catalog.',
          },
        },
        'required': ['name'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'save_skill',
      description:
          'Create or improve a reusable on-demand skill saved on this device. '
          'Use only when the user asks to remember a procedure, or after '
          'solving a recurring task whose steps would help next time. Do not '
          'use for one-off facts (memory tool) or daily notes (jot_note). '
          'The body is Markdown step-by-step instructions. If the skill name '
          'already exists, pass overwrite=true to replace it.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'name': {
            'type': 'string',
            'description': 'Short skill name, e.g. "release checklist".',
          },
          'description': {
            'type': 'string',
            'description': 'One-line description, 200 characters or fewer.',
          },
          'instructions': {
            'type': 'string',
            'description':
                'Markdown body with when to use it and the steps to follow.',
          },
          'overwrite': {
            'type': 'boolean',
            'description':
                'True to replace an existing skill with the same name.',
          },
        },
        'required': ['name', 'description', 'instructions'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'add_reminder',
      description:
          'Add a checklist reminder to local REMINDERS.md. Include a due time '
          'when the user asks to be reminded at a specific time; reminders '
          'with a due time trigger a local due alert in the app.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'task': {'type': 'string', 'description': 'Reminder task.'},
          'due': {
            'type': 'string',
            'description':
                'Optional "YYYY-MM-DD HH:MM" due time, or a short label.',
          },
        },
        'required': ['task'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'complete_reminder',
      description:
          'Mark one local REMINDERS.md item done or undone. If multiple '
          'reminders match, ask the user which one instead of guessing.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'description': 'Unique reminder text match.',
          },
          'done': {
            'type': 'boolean',
            'description': 'True for done (default), false to reopen.',
          },
        },
        'required': ['query'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'snooze_reminder',
      description:
          'Snooze one active local reminder forward from now or its due time. '
          'If multiple reminders match, ask the user which one.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'description': 'Unique reminder text match.',
          },
          'minutes': {
            'type': 'number',
            'description': 'Minutes to snooze, 1-10080 (default 15).',
          },
        },
        'required': ['query'],
      },
    ),
    McpTool(
      serverId: builtinServerId,
      name: 'remove_reminder',
      description:
          'Remove a uniquely matched item from local REMINDERS.md. If '
          'multiple reminders match, ask the user which one.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': 'Reminder text match.'},
        },
        'required': ['query'],
      },
    ),
  ],
  const McpTool(
    serverId: builtinServerId,
    name: 'calculator',
    description:
        'Evaluate an arithmetic expression exactly. Use for calculations '
        'instead of doing mental math. Supports + - * / % ^, parentheses, '
        'sqrt, abs, round, floor, ceil, sin, cos, tan, log and ln.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'expression': {
          'type': 'string',
          'description': 'e.g. "(12.5 * 4) / 3 + sqrt(2)"',
        },
      },
      'required': ['expression'],
    },
  ),
];

/// Executes the built-in tools. Kept separate from [McpController] so unit
/// tests can inject a fake HTTP client/search service.
class BuiltinToolExecutor {
  BuiltinToolExecutor({http.Client? client, WebSearchService? searchService})
    : _client = client ?? http.Client(),
      _ownsClient = client == null,
      _search = searchService ?? WebSearchService(),
      _ownsSearch = searchService == null;

  final http.Client _client;
  final bool _ownsClient;
  final WebSearchService _search;
  final bool _ownsSearch;

  static const Duration _timeout = Duration(seconds: 20);
  static const int _defaultMaxChars = 12000;
  static const int _maxFetchBytes = 2 * 1024 * 1024;

  Future<String> execute({
    required String name,
    required Map<String, dynamic> arguments,
    required WebSearchProvider searchProvider,
    required String searxngUrl,
    String? searchApiKey,
  }) async {
    switch (name) {
      case 'fetch':
        return _fetch(arguments);
      case 'web_search':
        return _webSearch(
          arguments,
          provider: searchProvider,
          searxngUrl: searxngUrl,
          apiKey: searchApiKey,
        );
      case 'current_time':
        return _currentTime(arguments);
      case 'calculator':
        return _calculate(arguments);
      default:
        throw BuiltinToolException('Unknown built-in tool "$name".');
    }
  }

  String _currentTime(Map<String, dynamic> arguments) {
    final tz = (arguments['timezone'] ?? 'local')
        .toString()
        .trim()
        .toLowerCase();
    final now = DateTime.now();
    if (tz == 'utc') {
      return 'Current UTC time: ${now.toUtc().toIso8601String()}';
    }
    final offset = now.timeZoneOffset;
    final sign = offset.isNegative ? '-' : '+';
    final absolute = offset.abs();
    final hours = absolute.inHours.toString().padLeft(2, '0');
    final minutes = (absolute.inMinutes % 60).toString().padLeft(2, '0');
    return 'Current local time: ${now.toIso8601String()}'
        '$sign$hours:$minutes (${now.timeZoneName})';
  }

  String _calculate(Map<String, dynamic> arguments) {
    final expression = (arguments['expression'] ?? '').toString().trim();
    if (expression.isEmpty) {
      throw const BuiltinToolException('calculator needs an expression.');
    }
    try {
      final value = _ExpressionParser(expression).parse();
      if (!value.isFinite) {
        throw const BuiltinToolException('The result is not a finite number.');
      }
      final formatted = value == value.roundToDouble()
          ? value.toInt().toString()
          : value
                .toStringAsFixed(10)
                .replaceFirst(RegExp(r'0+$'), '')
                .replaceFirst(RegExp(r'\.$'), '');
      return '$expression = $formatted';
    } on BuiltinToolException {
      rethrow;
    } catch (e) {
      throw BuiltinToolException('Could not calculate "$expression": $e');
    }
  }

  Future<String> _webSearch(
    Map<String, dynamic> arguments, {
    required WebSearchProvider provider,
    required String searxngUrl,
    String? apiKey,
  }) async {
    final query = (arguments['query'] ?? '').toString().trim();
    if (query.isEmpty) {
      throw const BuiltinToolException('web_search needs a query.');
    }
    if (provider == WebSearchProvider.off) {
      throw const BuiltinToolException(
        'Web search is off. Choose a provider in Settings → Web search.',
      );
    }
    final rawLimit = arguments['limit'];
    final limit = switch (rawLimit) {
      int value => value.clamp(1, 10),
      num value => value.toInt().clamp(1, 10),
      String value => int.tryParse(value.trim())?.clamp(1, 10) ?? 5,
      _ => 5,
    };
    try {
      final results = await _search.search(
        provider: provider,
        query: query,
        searxngUrl: searxngUrl,
        apiKey: apiKey,
        limit: limit,
      );
      if (results.isEmpty) return 'No web results for "$query".';
      final buffer = StringBuffer('Web results for "$query":\n\n');
      for (var i = 0; i < results.length; i++) {
        final result = results[i];
        buffer
          ..writeln('${i + 1}. ${result.title}')
          ..writeln(result.url);
        if (result.snippet.trim().isNotEmpty) {
          buffer
            ..writeln(result.snippet.trim())
            ..writeln();
        } else {
          buffer.writeln();
        }
      }
      return buffer.toString().trim();
    } on WebSearchRateLimitException catch (e) {
      throw BuiltinToolException(e.message, rateLimited: true);
    } on WebSearchException catch (e) {
      throw BuiltinToolException(e.message);
    } catch (e) {
      throw BuiltinToolException('Web search failed: $e');
    }
  }

  Future<String> _fetch(Map<String, dynamic> arguments) async {
    final rawUrl = (arguments['url'] ?? '').toString().trim();
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const BuiltinToolException(
        'fetch needs a valid http:// or https:// URL.',
      );
    }
    final rawMax = arguments['max_chars'];
    final maxChars = switch (rawMax) {
      int value => value.clamp(1000, 30000),
      num value => value.toInt().clamp(1000, 30000),
      String value =>
        int.tryParse(value.trim())?.clamp(1000, 30000) ?? _defaultMaxChars,
      _ => _defaultMaxChars,
    };

    http.StreamedResponse response;
    try {
      final request = http.Request('GET', uri)
        ..headers.addAll(const {
          'Accept': 'text/html,application/json,text/plain;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9',
          'User-Agent':
              'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
        });
      response = await _client.send(request).timeout(_timeout);
    } on TimeoutException {
      throw BuiltinToolException(
        'Fetch timed out after ${_timeout.inSeconds}s.',
      );
    } catch (e) {
      throw BuiltinToolException('Could not fetch $rawUrl: $e');
    }
    if (response.statusCode == 429) {
      await response.stream.drain<void>().catchError((_) {});
      final retry = response.headers['retry-after']?.trim() ?? '';
      final seconds = int.tryParse(retry);
      throw BuiltinToolException(
        'Fetch was rate limited (HTTP 429) for $rawUrl. '
        '${seconds == null ? 'Try again shortly.' : 'Try again in $seconds seconds.'}',
        rateLimited: true,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>().catchError((_) {});
      throw BuiltinToolException(
        'Fetch failed: HTTP ${response.statusCode} for $rawUrl.',
      );
    }

    final List<int> bodyBytes;
    try {
      bodyBytes = await _readLimited(response.stream, _maxFetchBytes);
    } on TimeoutException {
      throw BuiltinToolException(
        'Fetch timed out after ${_timeout.inSeconds}s.',
      );
    } catch (e) {
      throw BuiltinToolException('Could not read $rawUrl: $e');
    }
    final contentType = response.headers['content-type'] ?? '';
    final prefix = utf8
        .decode(bodyBytes.take(256).toList(), allowMalformed: true)
        .toLowerCase();
    final isHtml =
        contentType.toLowerCase().contains('html') ||
        prefix.contains('<html') ||
        prefix.contains('<!doctype html');
    var text = utf8.decode(bodyBytes, allowMalformed: true);
    if (isHtml) text = _htmlToText(text);
    text = text.trim();
    final truncated = text.length > maxChars;
    if (truncated) {
      text =
          '${text.substring(0, maxChars)}\n\n[truncated at $maxChars characters]';
    }
    return 'URL: $rawUrl\nStatus: ${response.statusCode}\n\n$text';
  }

  /// Minimal readable-text extraction without pulling in a heavy HTML parser.
  /// Script/style/svg contents are dropped; tags become spaces; common
  /// entities are decoded.
  String _htmlToText(String html) {
    var text = html
        .replaceAll(
          RegExp(r'<script[\s\S]*?</script>', caseSensitive: false),
          ' ',
        )
        .replaceAll(
          RegExp(r'<style[\s\S]*?</style>', caseSensitive: false),
          ' ',
        )
        .replaceAll(
          RegExp(r'<noscript[\s\S]*?</noscript>', caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'<[^>]+>'), ' ');
    const entities = <String, String>{
      '&nbsp;': ' ',
      '&lt;': '<',
      '&gt;': '>',
      '&quot;': '"',
      '&#39;': "'",
      '&apos;': "'",
      '&mdash;': '—',
      '&ndash;': '–',
    };
    entities.forEach((from, to) => text = text.replaceAll(from, to));
    text = text.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      if (code == null || !_isValidCodePoint(code)) return m.group(0)!;
      return String.fromCharCode(code);
    });
    text = text.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      if (code == null || !_isValidCodePoint(code)) return m.group(0)!;
      return String.fromCharCode(code);
    });
    // Decode ampersands last so "&amp;lt;" becomes "&lt;" rather than "<".
    text = text.replaceAll('&amp;', '&');
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static bool _isValidCodePoint(int code) =>
      code >= 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF);

  Future<List<int>> _readLimited(Stream<List<int>> stream, int limit) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream.timeout(_timeout)) {
      final remaining = limit - builder.length;
      if (remaining <= 0) break;
      if (chunk.length <= remaining) {
        builder.add(chunk);
      } else {
        builder.add(chunk.sublist(0, remaining));
        break;
      }
    }
    return builder.takeBytes();
  }

  void dispose() {
    if (_ownsClient) _client.close();
    if (_ownsSearch) _search.dispose();
  }
}

/// Tiny safe arithmetic parser for the calculator tool. It is deliberately
/// not `eval`: only numbers, operators, parentheses and a short function list
/// are accepted.
class _ExpressionParser {
  _ExpressionParser(this._input);

  final String _input;
  int _pos = 0;

  double parse() {
    final value = _parseExpression();
    _skipWhitespace();
    if (_pos != _input.length) {
      throw const FormatException('Unexpected trailing input');
    }
    return value;
  }

  double _parseExpression() {
    var value = _parseTerm();
    while (true) {
      _skipWhitespace();
      if (_match('+')) {
        value += _parseTerm();
      } else if (_match('-')) {
        value -= _parseTerm();
      } else {
        return value;
      }
    }
  }

  double _parseTerm() {
    var value = _parsePower();
    while (true) {
      _skipWhitespace();
      if (_match('*')) {
        value *= _parsePower();
      } else if (_match('/')) {
        final divisor = _parsePower();
        if (divisor == 0) throw const FormatException('Division by zero');
        value /= divisor;
      } else if (_match('%')) {
        final divisor = _parsePower();
        if (divisor == 0) throw const FormatException('Division by zero');
        value %= divisor;
      } else {
        return value;
      }
    }
  }

  double _parsePower() {
    final base = _parseUnary();
    _skipWhitespace();
    if (_match('^')) return math.pow(base, _parsePower()).toDouble();
    return base;
  }

  double _parseUnary() {
    _skipWhitespace();
    if (_match('+')) return _parseUnary();
    if (_match('-')) return -_parseUnary();
    return _parsePrimary();
  }

  double _parsePrimary() {
    _skipWhitespace();
    if (_match('(')) {
      final value = _parseExpression();
      _skipWhitespace();
      if (!_match(')')) throw const FormatException('Missing )');
      return value;
    }
    if (_pos < _input.length &&
        (_isDigit(_input[_pos]) || _input[_pos] == '.')) {
      return _parseNumber();
    }
    final name = _parseIdentifier();
    if (name.isEmpty) throw const FormatException('Expected a number');
    final lower = name.toLowerCase();
    if (lower == 'pi') return math.pi;
    if (lower == 'e') return math.e;
    _skipWhitespace();
    if (!_match('(')) {
      throw FormatException('Expected ( after $name');
    }
    final args = <double>[];
    _skipWhitespace();
    if (!_match(')')) {
      while (true) {
        args.add(_parseExpression());
        _skipWhitespace();
        if (_match(')')) break;
        if (!_match(',')) throw const FormatException('Missing , or )');
      }
    }
    return _callFunction(lower, args);
  }

  double _callFunction(String name, List<double> args) {
    double one() {
      if (args.length != 1) throw FormatException('$name expects one argument');
      return args.first;
    }

    return switch (name) {
      'sqrt' => math.sqrt(one()),
      'abs' => one().abs(),
      'round' => one().roundToDouble(),
      'floor' => one().floorToDouble(),
      'ceil' => one().ceilToDouble(),
      'sin' => math.sin(one()),
      'cos' => math.cos(one()),
      'tan' => math.tan(one()),
      'log' =>
        one() > 0
            ? math.log(one()) / math.ln10
            : throw const FormatException('log needs a positive argument'),
      'ln' =>
        one() > 0
            ? math.log(one())
            : throw const FormatException('ln needs a positive argument'),
      _ => throw FormatException('Unknown function $name'),
    };
  }

  double _parseNumber() {
    final start = _pos;
    var dots = 0;
    while (_pos < _input.length) {
      final char = _input[_pos];
      if (char == '.') {
        dots++;
        if (dots > 1) break;
        _pos++;
      } else if (_isDigit(char)) {
        _pos++;
      } else {
        break;
      }
    }
    final value = double.tryParse(_input.substring(start, _pos));
    if (value == null) throw const FormatException('Invalid number');
    return value;
  }

  String _parseIdentifier() {
    final start = _pos;
    while (_pos < _input.length &&
        RegExp(r'[a-zA-Z_]').hasMatch(_input[_pos])) {
      _pos++;
    }
    return _input.substring(start, _pos);
  }

  bool _match(String char) {
    if (_pos < _input.length && _input[_pos] == char) {
      _pos++;
      return true;
    }
    return false;
  }

  void _skipWhitespace() {
    while (_pos < _input.length && _input[_pos].trim().isEmpty) {
      _pos++;
    }
  }

  bool _isDigit(String char) =>
      char.codeUnitAt(0) >= 48 && char.codeUnitAt(0) <= 57;
}
