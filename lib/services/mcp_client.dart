import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// A remote MCP server the user has configured. Transport is Streamable HTTP
/// (JSON-RPC 2.0 over POST), which is what hosted servers such as GitHub,
/// Notion, Linear, Slack, Figma, Stripe and Sentry expose.
class McpServerConfig {
  const McpServerConfig({
    required this.id,
    required this.name,
    required this.url,
    this.token,
    this.enabled = true,
    this.presetId,
    this.oauthClientId,
    this.oauthClientSecret,
    this.oauthRefreshToken,
    this.oauthExpiresAt,
    this.oauthTokenEndpoint,
    this.oauthScope,
    this.oauthResource,
  });

  final String id;
  final String name;
  final String url;

  /// Bearer access token, personal access token, or API key. After an OAuth
  /// flow this holds the access token (refreshed automatically when expired).
  final String? token;
  final bool enabled;
  final String? presetId;

  /// OAuth state persisted in secure storage with the server config.
  final String? oauthClientId;
  final String? oauthClientSecret;
  final String? oauthRefreshToken;
  final int? oauthExpiresAt;
  final String? oauthTokenEndpoint;
  final String? oauthScope;
  final String? oauthResource;

  bool get hasOAuth =>
      (oauthRefreshToken != null && oauthRefreshToken!.isNotEmpty) ||
      (oauthClientId != null && oauthClientId!.isNotEmpty);

  bool get isOAuthTokenExpired {
    final expiresAt = oauthExpiresAt;
    if (expiresAt == null) return false;
    return DateTime.now().millisecondsSinceEpoch >= expiresAt - 60000;
  }

  McpServerConfig copyWith({
    String? name,
    String? url,
    String? token,
    bool clearToken = false,
    bool? enabled,
    String? presetId,
    String? oauthClientId,
    String? oauthClientSecret,
    String? oauthRefreshToken,
    int? oauthExpiresAt,
    bool clearOAuthRefreshToken = false,
    bool clearOAuthExpiresAt = false,
    String? oauthTokenEndpoint,
    String? oauthScope,
    String? oauthResource,
    bool clearOAuth = false,
  }) {
    return McpServerConfig(
      id: id,
      name: name ?? this.name,
      url: url ?? this.url,
      token: clearToken ? null : (token ?? this.token),
      enabled: enabled ?? this.enabled,
      presetId: presetId ?? this.presetId,
      oauthClientId: clearOAuth ? null : (oauthClientId ?? this.oauthClientId),
      oauthClientSecret:
          clearOAuth ? null : (oauthClientSecret ?? this.oauthClientSecret),
      oauthRefreshToken: clearOAuth
          ? null
          : (clearOAuthRefreshToken
              ? null
              : (oauthRefreshToken ?? this.oauthRefreshToken)),
      oauthExpiresAt: clearOAuth
          ? null
          : (clearOAuthExpiresAt
              ? null
              : (oauthExpiresAt ?? this.oauthExpiresAt)),
      oauthTokenEndpoint:
          clearOAuth ? null : (oauthTokenEndpoint ?? this.oauthTokenEndpoint),
      oauthScope: clearOAuth ? null : (oauthScope ?? this.oauthScope),
      oauthResource: clearOAuth ? null : (oauthResource ?? this.oauthResource),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        if (token != null && token!.isNotEmpty) 'token': token,
        'enabled': enabled,
        if (presetId != null) 'presetId': presetId,
        if (oauthClientId != null) 'oauthClientId': oauthClientId,
        if (oauthClientSecret != null) 'oauthClientSecret': oauthClientSecret,
        if (oauthRefreshToken != null) 'oauthRefreshToken': oauthRefreshToken,
        if (oauthExpiresAt != null) 'oauthExpiresAt': oauthExpiresAt,
        if (oauthTokenEndpoint != null)
          'oauthTokenEndpoint': oauthTokenEndpoint,
        if (oauthScope != null) 'oauthScope': oauthScope,
        if (oauthResource != null) 'oauthResource': oauthResource,
      };

  factory McpServerConfig.fromJson(Map<String, dynamic> json) {
    return McpServerConfig(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'MCP server',
      url: json['url'] as String? ?? '',
      token: json['token'] as String?,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      presetId: json['presetId'] as String?,
      oauthClientId: json['oauthClientId'] as String?,
      oauthClientSecret: json['oauthClientSecret'] as String?,
      oauthRefreshToken: json['oauthRefreshToken'] as String?,
      oauthExpiresAt:
          json['oauthExpiresAt'] is int ? json['oauthExpiresAt'] as int : null,
      oauthTokenEndpoint: json['oauthTokenEndpoint'] as String?,
      oauthScope: json['oauthScope'] as String?,
      oauthResource: json['oauthResource'] as String?,
    );
  }
}

/// One tool discovered from an MCP server's `tools/list` response.
class McpTool {
  const McpTool({
    required this.serverId,
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String serverId;
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  Map<String, dynamic> toJson() => {
        'serverId': serverId,
        'name': name,
        'description': description,
        'inputSchema': inputSchema,
      };

  factory McpTool.fromJson(Map<String, dynamic> json, String serverId) {
    final schema = json['inputSchema'];
    return McpTool(
      serverId: serverId,
      name: json['name'] as String? ?? '',
      description: json['description'] as String? ?? '',
      inputSchema: schema is Map
          ? Map<String, dynamic>.from(schema)
          : const <String, dynamic>{'type': 'object'},
    );
  }
}

class McpException implements Exception {
  const McpException(this.message);
  final String message;

  @override
  String toString() => 'McpException: $message';
}

/// Small Streamable-HTTP MCP client: initialize, tools/list, tools/call.
class McpClient {
  McpClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  static const Duration _timeout = Duration(seconds: 25);
  int _requestId = 0;

  Future<List<McpTool>> listTools(McpServerConfig server) async {
    final sessionId = await _initialize(server);
    final tools = <McpTool>[];
    String? cursor;
    for (var page = 0; page < 10; page++) {
      final result = await _request(
        server,
        'tools/list',
        <String, dynamic>{if (cursor != null) 'cursor': cursor},
        sessionId: sessionId,
      );
      final rawTools = result['tools'];
      if (rawTools is List) {
        for (final item in rawTools) {
          if (item is Map) {
            tools.add(
              McpTool.fromJson(Map<String, dynamic>.from(item), server.id),
            );
          }
        }
      }
      final next = result['nextCursor'];
      cursor = next is String && next.isNotEmpty ? next : null;
      if (cursor == null) break;
    }
    return tools;
  }

  Future<String> callTool(
    McpServerConfig server,
    String toolName,
    Map<String, dynamic> arguments,
  ) async {
    final sessionId = await _initialize(server);
    final result = await _request(
      server,
      'tools/call',
      <String, dynamic>{'name': toolName, 'arguments': arguments},
      sessionId: sessionId,
    );
    final text = _flattenResult(result);
    if (result['isError'] == true) {
      throw McpException(
        text.isEmpty ? '${server.name}/$toolName reported an error.' : text,
      );
    }
    return text;
  }

  Future<String?> _initialize(McpServerConfig server) async {
    final id = ++_requestId;
    final response = await _send(
      server,
      <String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'method': 'initialize',
        'params': <String, dynamic>{
          'protocolVersion': '2024-11-05',
          'capabilities': <String, dynamic>{},
          'clientInfo': <String, dynamic>{
            'name': 'lm-mini-chat',
            'version': '0.4.0',
          },
        },
      },
    );
    final message = _extractJson(response, id);
    final error = message['error'];
    if (error is Map) {
      throw McpException(_formatError(server, error));
    }
    final sessionId = response.headers['mcp-session-id'];
    // The initialized notification is required by the MCP spec. Some
    // stateless servers ignore it; never fail a connection over it.
    try {
      await _send(
        server,
        <String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'notifications/initialized',
          'params': <String, dynamic>{},
        },
        sessionId: sessionId,
        allowEmpty: true,
      );
    } catch (_) {
      // Best effort.
    }
    return sessionId;
  }

  Future<Map<String, dynamic>> _request(
    McpServerConfig server,
    String method,
    Map<String, dynamic> params, {
    String? sessionId,
  }) async {
    final id = ++_requestId;
    final response = await _send(
      server,
      <String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      },
      sessionId: sessionId,
    );
    final message = _extractJson(response, id);
    final error = message['error'];
    if (error is Map) {
      throw McpException(_formatError(server, error));
    }
    final result = message['result'];
    if (result is Map) return Map<String, dynamic>.from(result);
    return <String, dynamic>{};
  }

  Future<http.Response> _send(
    McpServerConfig server,
    Map<String, dynamic> payload, {
    String? sessionId,
    bool allowEmpty = false,
  }) async {
    final uri = Uri.tryParse(server.url.trim());
    final scheme = uri?.scheme.toLowerCase();
    if (uri == null ||
        (scheme != 'http' && scheme != 'https') ||
        uri.host.isEmpty) {
      throw McpException('Invalid MCP server URL for ${server.name}.');
    }
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/event-stream',
    };
    final token = server.token?.trim();
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    if (sessionId != null && sessionId.isNotEmpty) {
      headers['Mcp-Session-Id'] = sessionId;
    }
    final http.Response response;
    try {
      response = await _client
          .post(uri, headers: headers, body: jsonEncode(payload))
          .timeout(_timeout);
    } on TimeoutException {
      throw McpException(
        'Timed out connecting to ${server.name}. Check the URL and network.',
      );
    } catch (e) {
      throw McpException('Could not reach ${server.name}: $e');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final snippet = response.body.trim();
      final detail = snippet.isEmpty
          ? ''
          : ': ${snippet.length > 300 ? '${snippet.substring(0, 300)}…' : snippet}';
      throw McpException(
        '${server.name} returned HTTP ${response.statusCode}$detail',
      );
    }
    if (allowEmpty && response.body.trim().isEmpty) return response;
    return response;
  }

  Map<String, dynamic> _extractJson(http.Response response, int id) {
    final body = response.body.trim();
    if (body.isEmpty) {
      throw const McpException('MCP server returned an empty response.');
    }
    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    final firstLine = body.split('\n').first.trimLeft();
    if (contentType.contains('text/event-stream') ||
        firstLine.startsWith('data:')) {
      Map<String, dynamic>? fallback;
      Map<String, dynamic>? matched;
      final dataLines = <String>[];

      void processEvent() {
        if (dataLines.isEmpty) return;
        final data = dataLines.join('\n').trim();
        dataLines.clear();
        if (data.isEmpty || data == '[DONE]') return;
        try {
          final decoded = jsonDecode(data);
          if (decoded is Map) {
            final map = Map<String, dynamic>.from(decoded);
            fallback = map;
            if (map['id'] == id) matched = map;
          }
        } catch (_) {
          // Ignore keep-alives / non-JSON event data.
        }
      }

      for (final line in const LineSplitter().convert(body)) {
        if (line.trim().isEmpty) {
          processEvent();
          if (matched != null) return matched!;
          continue;
        }
        final trimmed = line.trimLeft();
        if (trimmed.startsWith('data:')) {
          var data = trimmed.substring(5);
          if (data.startsWith(' ')) data = data.substring(1);
          dataLines.add(data);
        }
      }
      processEvent();
      if (matched != null) return matched!;
      if (fallback != null) return fallback!;
      throw const McpException('MCP server sent no JSON-RPC response.');
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw const McpException('MCP server returned invalid JSON.');
    }
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
    throw const McpException('MCP server returned an unexpected response.');
  }

  String _formatError(McpServerConfig server, Map<dynamic, dynamic> error) {
    final message = error['message'] ?? error['data'] ?? 'Unknown MCP error';
    return '${server.name}: $message';
  }

  String _flattenResult(Map<String, dynamic> result) {
    final out = StringBuffer();
    final content = result['content'];
    if (content is List) {
      for (final item in content) {
        if (item is! Map) continue;
        final type = item['type'];
        if (item['text'] is String) {
          out.writeln(item['text']);
        } else if (type == 'image') {
          out.writeln('[image returned by tool]');
        } else if (type == 'resource' && item['resource'] is Map) {
          final resource = item['resource'] as Map;
          out.writeln(resource['text'] ?? resource['uri'] ?? '[resource]');
        } else {
          out.writeln(jsonEncode(item));
        }
      }
    }
    if (out.isEmpty && result['structuredContent'] != null) {
      out.write(jsonEncode(result['structuredContent']));
    }
    if (out.isEmpty) out.write(jsonEncode(result));
    final text = out.toString().trim();
    return text.length > 12000
        ? '${text.substring(0, 12000)}…'
        : text;
  }
}
