import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lm_mini_chat/services/mcp_client.dart';
import 'package:lm_mini_chat/services/mcp_oauth.dart';

void main() {
  const server = McpServerConfig(
    id: 'linear',
    name: 'Linear',
    url: 'https://mcp.example/mcp',
    presetId: 'linear',
  );

  test('runs discovery, dynamic registration, PKCE browser auth and tokens',
      () async {
    final requests = <http.Request>[];
    String? registeredBody;
    final client = MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (request.method == 'POST' && request.url.host == 'mcp.example') {
        return http.Response(
          'unauthorized',
          401,
          headers: {
            'www-authenticate':
                'Bearer resource_metadata="https://mcp.example/.well-known/oauth-protected-resource/mcp"',
          },
        );
      }
      if (path == '/.well-known/oauth-protected-resource/mcp') {
        return http.Response(
          jsonEncode({
            'resource': 'https://mcp.example/mcp',
            'authorization_servers': ['https://auth.example'],
            'scopes_supported': ['read', 'write'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path == '/.well-known/oauth-authorization-server' &&
          request.url.host == 'auth.example') {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'https://auth.example/authorize',
            'token_endpoint': 'https://auth.example/token',
            'registration_endpoint': 'https://auth.example/register',
            'token_endpoint_auth_methods_supported': ['none'],
            'code_challenge_methods_supported': ['S256'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path == '/register' && request.method == 'POST') {
        registeredBody = request.body;
        return http.Response(
          jsonEncode({'client_id': 'client-123', 'client_secret': 'secret-1'}),
          201,
          headers: {'content-type': 'application/json'},
        );
      }
      if (path == '/token' && request.method == 'POST') {
        final body = Uri.splitQueryString(request.body);
        if (body['grant_type'] == 'refresh_token') {
          return http.Response(
            jsonEncode({
              'access_token': 'access-2',
              'expires_in': 3600,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        expect(body['grant_type'], 'authorization_code');
        expect(body['code'], 'code-abc');
        expect(body['client_id'], 'client-123');
        expect(body['client_secret'], 'secret-1');
        expect(body['code_verifier'], isNotEmpty);
        return http.Response(
          jsonEncode({
            'access_token': 'access-1',
            'refresh_token': 'refresh-1',
            'expires_in': 3600,
            'scope': 'read write',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found: $path', 404);
    });

    Uri? authUrl;
    final oauth = McpOAuthService(
      client: client,
      browserAuth: (url) async {
        authUrl = url;
        final state = url.queryParameters['state']!;
        expect(url.host, 'auth.example');
        expect(url.queryParameters['client_id'], 'client-123');
        expect(
            url.queryParameters['redirect_uri'], McpOAuthService.redirectUri);
        expect(url.queryParameters['code_challenge_method'], 'S256');
        expect(url.queryParameters['code_challenge'], isNotEmpty);
        expect(url.queryParameters['scope'], 'read write');
        expect(url.queryParameters['resource'], 'https://mcp.example/mcp');
        return 'lmminichat://oauth?code=code-abc&state=$state';
      },
    );

    final result = await oauth.connect(server);
    final reg = jsonDecode(registeredBody!) as Map<String, dynamic>;
    expect(reg['redirect_uris'], [McpOAuthService.redirectUri]);
    expect(reg['token_endpoint_auth_method'], 'none');
    expect(authUrl, isNotNull);
    expect(result.token, 'access-1');
    expect(result.oauthRefreshToken, 'refresh-1');
    expect(result.oauthClientId, 'client-123');
    expect(result.oauthExpiresAt, isNotNull);
    expect(result.oauthTokenEndpoint, 'https://auth.example/token');

    final refreshed = await oauth.refresh(result);
    expect(refreshed.token, 'access-2');
    expect(refreshed.oauthRefreshToken, 'refresh-1');
  });

  test('reports services that do not support dynamic registration', () async {
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.host == 'mcp.example') {
        return http.Response(
          'unauthorized',
          401,
          headers: {
            'www-authenticate':
                'Bearer resource_metadata="https://mcp.example/.well-known/oauth-protected-resource/mcp"',
          },
        );
      }
      if (request.url.path == '/.well-known/oauth-protected-resource/mcp') {
        return http.Response(
          jsonEncode({
            'resource': 'https://mcp.example/mcp',
            'authorization_servers': ['https://auth.example'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/.well-known/oauth-authorization-server') {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'https://auth.example/authorize',
            'token_endpoint': 'https://auth.example/token',
            'token_endpoint_auth_methods_supported': ['client_secret_post'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });
    final oauth = McpOAuthService(
      client: client,
      browserAuth: (_) async => fail('browser should not open'),
    );
    await expectLater(
      oauth.connect(server),
      throwsA(
        isA<McpOAuthException>().having(
          (e) => e.message,
          'message',
          contains('does not support automatic OAuth registration'),
        ),
      ),
    );
  });

  test('uses a supplied OAuth client id without registration', () async {
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.host == 'mcp.example') {
        return http.Response(
          'unauthorized',
          401,
          headers: {
            'www-authenticate':
                'Bearer resource_metadata="https://mcp.example/.well-known/oauth-protected-resource/mcp"',
          },
        );
      }
      if (request.url.path == '/.well-known/oauth-protected-resource/mcp') {
        return http.Response(
          jsonEncode({
            'resource': 'https://mcp.example/mcp',
            'authorization_servers': ['https://auth.example'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/.well-known/oauth-authorization-server') {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'https://auth.example/authorize',
            'token_endpoint': 'https://auth.example/token',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.url.path == '/token') {
        return http.Response(
          jsonEncode({'access_token': 'custom-access', 'expires_in': 60}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('not found', 404);
    });
    final oauth = McpOAuthService(
      client: client,
      browserAuth: (url) async {
        final state = url.queryParameters['state']!;
        expect(url.queryParameters['client_id'], 'my-client');
        return 'lmminichat://oauth?code=abc&state=$state';
      },
    );
    final result = await oauth.connect(server, clientIdOverride: 'my-client');
    expect(result.token, 'custom-access');
    expect(result.oauthClientId, 'my-client');
  });

  test('parses string expires_in during token refresh', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/token');
      return http.Response(
        jsonEncode({'access_token': 'new-access', 'expires_in': ' 3600 '}),
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    final oauth = McpOAuthService(client: client);
    final result = await oauth.refresh(
      const McpServerConfig(
        id: 'linear',
        name: 'Linear',
        url: 'https://mcp.example/mcp',
        token: 'old-access',
        oauthClientId: 'client-1',
        oauthRefreshToken: 'refresh-1',
        oauthTokenEndpoint: 'https://auth.example/token',
      ),
    );
    expect(result.token, 'new-access');
    expect(result.oauthRefreshToken, 'refresh-1');
    expect(result.oauthExpiresAt, isNotNull);
  });

  test('rejects a non-http authorization endpoint before opening the browser',
      () async {
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.host == 'mcp.example') {
        return http.Response('unauthorized', 401);
      }
      if (request.url.path == '/.well-known/oauth-protected-resource/mcp') {
        return http.Response(
          jsonEncode({
            'resource': 'https://mcp.example/mcp',
            'authorization_servers': ['https://auth.example'],
          }),
          200,
        );
      }
      if (request.url.path == '/.well-known/oauth-authorization-server') {
        return http.Response(
          jsonEncode({
            'authorization_endpoint': 'javascript:alert(1)',
            'token_endpoint': 'https://auth.example/token',
          }),
          200,
        );
      }
      return http.Response('not found', 404);
    });
    final oauth = McpOAuthService(
      client: client,
      browserAuth: (_) async =>
          fail('browser must not open for a bad endpoint'),
    );
    await expectLater(
      oauth.connect(
        server,
        clientIdOverride: 'my-client',
      ),
      throwsA(
        isA<McpOAuthException>().having(
          (e) => e.message,
          'message',
          contains('invalid authorization endpoint'),
        ),
      ),
    );
  });
}
