import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;

import 'mcp_client.dart';

class McpOAuthException implements Exception {
  const McpOAuthException(this.message);
  final String message;

  @override
  String toString() => 'McpOAuthException: $message';
}

/// Generic OAuth 2.0 flow for remote MCP servers:
/// protected-resource discovery -> authorization-server metadata -> dynamic
/// client registration (RFC 7591) when supported -> PKCE authorization code
/// flow in the system browser -> token exchange + refresh.
class McpOAuthService {
  McpOAuthService({
    http.Client? client,
    Future<String> Function(Uri url)? browserAuth,
  })  : _client = client ?? http.Client(),
        _browserAuth = browserAuth;

  final http.Client _client;
  final Future<String> Function(Uri url)? _browserAuth;

  static const String callbackScheme = 'lmminichat';
  static const String redirectUri = 'lmminichat://oauth';
  static const Duration _timeout = Duration(seconds: 25);

  Future<McpServerConfig> connect(
    McpServerConfig server, {
    String? clientIdOverride,
    String? clientSecretOverride,
  }) async {
    final discovery = await _discover(server);
    final authMeta = discovery.authMetadata;
    final authorizationEndpoint = authMeta['authorization_endpoint'];
    final tokenEndpoint = authMeta['token_endpoint'];
    if (authorizationEndpoint is! String || tokenEndpoint is! String) {
      throw McpOAuthException(
        '${server.name} did not advertise OAuth authorization/token endpoints.',
      );
    }

    final resourceMeta = discovery.resourceMetadata;
    final scopes = _scopeFor(server, resourceMeta, authMeta);
    final resource = server.oauthResource ??
        (resourceMeta['resource'] is String
            ? resourceMeta['resource'] as String
            : server.url);
    _parseEndpoint(authorizationEndpoint, 'authorization endpoint', server);
    _parseEndpoint(tokenEndpoint, 'token endpoint', server);

    var clientId =
        (clientIdOverride != null && clientIdOverride.trim().isNotEmpty)
            ? clientIdOverride.trim()
            : server.oauthClientId;
    var clientSecret =
        (clientSecretOverride != null && clientSecretOverride.trim().isNotEmpty)
            ? clientSecretOverride.trim()
            : server.oauthClientSecret;

    if (clientId == null || clientId.isEmpty) {
      final registrationEndpoint = authMeta['registration_endpoint'];
      if (registrationEndpoint is! String || registrationEndpoint.isEmpty) {
        throw McpOAuthException(
          '${server.name} does not support automatic OAuth registration. '
          'Paste a personal access token instead, or add an OAuth client ID '
          'under Advanced.',
        );
      }
      final registered = await _registerClient(
        server,
        registrationEndpoint,
        authMeta,
        scopes,
      );
      clientId = registered.clientId;
      clientSecret = registered.clientSecret ?? clientSecret;
    }
    if (clientId.isEmpty) {
      throw McpOAuthException(
          '${server.name} did not return an OAuth client id.');
    }

    final verifier = _randomString(64);
    final challenge = _base64UrlNoPadding(
      sha256.convert(utf8.encode(verifier)).bytes,
    );
    final state = _randomString(32);

    final authUri = _appendQuery(
      Uri.parse(authorizationEndpoint),
      <String, String>{
        'response_type': 'code',
        'client_id': clientId,
        'redirect_uri': redirectUri,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'state': state,
        if (scopes != null) 'scope': scopes,
        if (resource.isNotEmpty) 'resource': resource,
      },
    );

    final callback = await _authorize(authUri);
    final callbackUri = Uri.tryParse(callback);
    if (callbackUri == null) {
      throw McpOAuthException('${server.name} returned an invalid redirect.');
    }
    final returnedState = callbackUri.queryParameters['state'];
    if (returnedState != state) {
      throw McpOAuthException('${server.name} OAuth state did not match.');
    }
    final error = callbackUri.queryParameters['error'];
    if (error != null && error.isNotEmpty) {
      final description = callbackUri.queryParameters['error_description'];
      throw McpOAuthException(
        '${server.name} authorization was cancelled or failed: '
        '${description ?? error}',
      );
    }
    final code = callbackUri.queryParameters['code'];
    if (code == null || code.isEmpty) {
      throw McpOAuthException(
          '${server.name} did not return an authorization code.');
    }

    final tokenResponse = await _tokenRequest(
      server,
      tokenEndpoint,
      <String, String>{
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirectUri,
        'client_id': clientId,
        if (clientSecret != null && clientSecret.isNotEmpty)
          'client_secret': clientSecret,
        'code_verifier': verifier,
        if (resource.isNotEmpty) 'resource': resource,
      },
    );
    return _applyTokenResponse(
      server,
      tokenResponse,
      clientId: clientId,
      clientSecret: clientSecret,
      tokenEndpoint: tokenEndpoint,
      scopes: scopes,
      resource: resource,
      keepRefreshToken: null,
    );
  }

  Future<McpServerConfig> refresh(McpServerConfig server) async {
    final refreshToken = server.oauthRefreshToken;
    final tokenEndpoint = server.oauthTokenEndpoint;
    final clientId = server.oauthClientId;
    if (refreshToken == null ||
        refreshToken.isEmpty ||
        tokenEndpoint == null ||
        tokenEndpoint.isEmpty ||
        clientId == null ||
        clientId.isEmpty) {
      throw McpOAuthException('${server.name} has no refresh token.');
    }
    final response = await _tokenRequest(
      server,
      tokenEndpoint,
      <String, String>{
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
        'client_id': clientId,
        if (server.oauthClientSecret != null &&
            server.oauthClientSecret!.isNotEmpty)
          'client_secret': server.oauthClientSecret!,
        if (server.oauthResource != null && server.oauthResource!.isNotEmpty)
          'resource': server.oauthResource!,
      },
    );
    return _applyTokenResponse(
      server,
      response,
      clientId: clientId,
      clientSecret: server.oauthClientSecret,
      tokenEndpoint: tokenEndpoint,
      scopes: server.oauthScope,
      resource: server.oauthResource,
      keepRefreshToken: refreshToken,
    );
  }

  McpServerConfig _applyTokenResponse(
    McpServerConfig server,
    Map<String, dynamic> response, {
    required String clientId,
    String? clientSecret,
    required String tokenEndpoint,
    String? scopes,
    String? resource,
    String? keepRefreshToken,
  }) {
    final accessToken = response['access_token'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw McpOAuthException('${server.name} did not return an access token.');
    }
    final refreshToken = response['refresh_token'] is String &&
            (response['refresh_token'] as String).isNotEmpty
        ? response['refresh_token'] as String
        : keepRefreshToken;
    final expiresIn = response['expires_in'];
    final expiresSeconds = switch (expiresIn) {
      num v => v.toInt(),
      String v => int.tryParse(v.trim()),
      _ => null,
    };
    final expiresAt = expiresSeconds == null
        ? null
        : DateTime.now().millisecondsSinceEpoch + (expiresSeconds * 1000);
    final returnedScope = response['scope'];
    return server.copyWith(
      token: accessToken,
      oauthClientId: clientId,
      oauthClientSecret: clientSecret ?? server.oauthClientSecret,
      oauthRefreshToken: refreshToken,
      clearOAuthRefreshToken: refreshToken == null,
      oauthExpiresAt: expiresAt,
      clearOAuthExpiresAt: expiresAt == null,
      oauthTokenEndpoint: tokenEndpoint,
      oauthScope: returnedScope is String && returnedScope.isNotEmpty
          ? returnedScope
          : scopes,
      oauthResource: resource,
    );
  }

  Future<_Discovery> _discover(McpServerConfig server) async {
    final metadata = await _protectedResourceMetadata(server);
    final servers = metadata['authorization_servers'];
    final issuers = <String>[
      if (servers is List)
        for (final s in servers)
          if (s is String && s.isNotEmpty) s,
    ];
    if (issuers.isEmpty) {
      final uri = Uri.parse(server.url);
      issuers.add(_originOf(uri));
    }
    for (final issuer in issuers) {
      final authMeta = await _authorizationMetadata(issuer);
      if (authMeta != null &&
          authMeta['authorization_endpoint'] is String &&
          authMeta['token_endpoint'] is String) {
        return _Discovery(metadata, authMeta);
      }
    }
    throw McpOAuthException(
      '${server.name} did not advertise a usable OAuth authorization server.',
    );
  }

  Future<Map<String, dynamic>> _protectedResourceMetadata(
    McpServerConfig server,
  ) async {
    final uri = Uri.parse(server.url);
    String? metadataUrl;
    try {
      final response = await _client
          .post(
            uri,
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json, text/event-stream',
            },
            body: jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'initialize',
              'params': {
                'protocolVersion': '2024-11-05',
                'capabilities': <String, dynamic>{},
                'clientInfo': {'name': 'lm-mini-chat', 'version': '0.4.2'},
              },
            }),
          )
          .timeout(_timeout);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        throw McpOAuthException(
          '${server.name} accepted the connection without OAuth.',
        );
      }
      final header = response.headers['www-authenticate'] ?? '';
      final match = RegExp(r'resource_metadata="([^"]+)"').firstMatch(header);
      metadataUrl = match?.group(1);
    } on McpOAuthException {
      rethrow;
    } catch (_) {
      // Fall through to the well-known candidates.
    }

    final origin = _originOf(uri);
    final path = uri.path.replaceAll(RegExp(r'/+$'), '');
    final candidates = <String>[
      if (metadataUrl != null && metadataUrl.isNotEmpty) metadataUrl,
      if (path.isNotEmpty && path != '/')
        '$origin/.well-known/oauth-protected-resource$path',
      '$origin/.well-known/oauth-protected-resource',
    ];
    for (final candidate in candidates) {
      final json = await _getJson(candidate);
      if (json != null) return json;
    }
    throw McpOAuthException(
      '${server.name} does not expose OAuth protected-resource metadata. '
      'Use a personal access token instead.',
    );
  }

  static String _originOf(Uri uri) {
    final port = uri.hasPort ? ':${uri.port}' : '';
    final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
    return '${uri.scheme}://$host$port';
  }

  static Uri _parseEndpoint(
    String raw,
    String label,
    McpServerConfig server,
  ) {
    final uri = Uri.tryParse(raw.trim());
    final scheme = uri?.scheme.toLowerCase() ?? '';
    if (uri == null ||
        uri.host.isEmpty ||
        (scheme != 'http' && scheme != 'https')) {
      throw McpOAuthException(
        '${server.name} advertised an invalid $label.',
      );
    }
    return uri;
  }

  Future<Map<String, dynamic>?> _authorizationMetadata(String issuer) async {
    final base = issuer.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(base);
    final candidates = <String>[
      '$base/.well-known/oauth-authorization-server',
      '$base/.well-known/openid-configuration',
      if (uri != null && uri.path.isNotEmpty && uri.path != '/')
        '${_originOf(uri)}/.well-known/oauth-authorization-server${uri.path}',
      if (uri != null && uri.path.isNotEmpty && uri.path != '/')
        '${_originOf(uri)}/.well-known/openid-configuration${uri.path}',
    ];
    for (final candidate in candidates) {
      final json = await _getJson(candidate);
      if (json != null) return json;
    }
    return null;
  }

  Future<Map<String, dynamic>?> _getJson(String url) async {
    try {
      final uri = Uri.tryParse(url);
      final scheme = uri?.scheme.toLowerCase() ?? '';
      if (uri == null ||
          uri.host.isEmpty ||
          (scheme != 'http' && scheme != 'https')) {
        return null;
      }
      final response = await _client.get(
        uri,
        headers: const {'Accept': 'application/json'},
      ).timeout(_timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final decoded = jsonDecode(response.body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Try the next candidate URL.
    }
    return null;
  }

  String? _scopeFor(
    McpServerConfig server,
    Map<String, dynamic> resourceMeta,
    Map<String, dynamic> authMeta,
  ) {
    if (server.oauthScope != null && server.oauthScope!.isNotEmpty) {
      return server.oauthScope;
    }
    final resourceScopes = resourceMeta['scopes_supported'];
    if (resourceScopes is List && resourceScopes.isNotEmpty) {
      return resourceScopes.whereType<String>().join(' ');
    }
    final authScopes = authMeta['scopes_supported'];
    if (authScopes is List && authScopes.isNotEmpty) {
      return authScopes.whereType<String>().join(' ');
    }
    return null;
  }

  Future<({String clientId, String? clientSecret})> _registerClient(
    McpServerConfig server,
    String registrationEndpoint,
    Map<String, dynamic> authMeta,
    String? scopes,
  ) async {
    final methods = authMeta['token_endpoint_auth_methods_supported'];
    final supportsNone = methods is List && methods.contains('none');
    final authMethod = supportsNone ? 'none' : 'client_secret_post';
    final registrationUri =
        _parseEndpoint(registrationEndpoint, 'registration endpoint', server);
    final response = await _client
        .post(
          registrationUri,
          headers: const {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: jsonEncode({
            'client_name': 'LM Mini Chat',
            'redirect_uris': [redirectUri],
            'grant_types': ['authorization_code', 'refresh_token'],
            'response_types': ['code'],
            'token_endpoint_auth_method': authMethod,
            if (scopes != null && scopes.isNotEmpty) 'scope': scopes,
          }),
        )
        .timeout(_timeout);
    Map<String, dynamic> body = const {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Handled below.
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = body['error_description'] ?? body['error'] ?? response.body;
      throw McpOAuthException(
        '${server.name} OAuth client registration failed: $error',
      );
    }
    final clientId = body['client_id'];
    if (clientId is! String || clientId.isEmpty) {
      throw McpOAuthException(
          '${server.name} OAuth registration returned no client id.');
    }
    return (
      clientId: clientId,
      clientSecret: body['client_secret'] is String
          ? body['client_secret'] as String
          : null,
    );
  }

  Future<Map<String, dynamic>> _tokenRequest(
    McpServerConfig server,
    String tokenEndpoint,
    Map<String, String> form,
  ) async {
    final tokenUri = _parseEndpoint(tokenEndpoint, 'token endpoint', server);
    final response = await _client
        .post(
          tokenUri,
          headers: const {
            'Content-Type': 'application/x-www-form-urlencoded',
            'Accept': 'application/json',
          },
          body: form,
        )
        .timeout(_timeout);
    Map<String, dynamic> body = const {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) body = Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Handled below.
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final error = body['error_description'] ?? body['error'] ?? response.body;
      throw McpOAuthException('${server.name} token exchange failed: $error');
    }
    if (body.isEmpty) {
      throw McpOAuthException(
          '${server.name} returned an empty token response.');
    }
    return body;
  }

  Future<String> _authorize(Uri url) async {
    if (_browserAuth != null) return _browserAuth(url);
    try {
      return await FlutterWebAuth2.authenticate(
        url: url.toString(),
        callbackUrlScheme: callbackScheme,
      );
    } catch (e) {
      throw McpOAuthException('Authorization was cancelled: $e');
    }
  }

  static Uri _appendQuery(Uri uri, Map<String, String> params) {
    final merged = <String, String>{...uri.queryParameters, ...params};
    return uri.replace(queryParameters: merged);
  }

  static String _randomString(int length) {
    final random = Random.secure();
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';
    return List.generate(
      length,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
  }

  static String _base64UrlNoPadding(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}

class _Discovery {
  const _Discovery(this.resourceMetadata, this.authMetadata);
  final Map<String, dynamic> resourceMetadata;
  final Map<String, dynamic> authMetadata;
}
