import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/web_search_service.dart';

import '../helpers.dart';

http.StreamedResponse jsonResponse(Object body, {int status = 200}) =>
    streamedResponse(
      [utf8.encode(jsonEncode(body))],
      statusCode: status,
      headers: const {'content-type': 'application/json'},
    );

void main() {
  group('searxngUri', () {
    test('appends /search and sets format=json plus the query', () {
      final uri = WebSearchService.searxngUri(
        'http://192.168.1.50:8080',
        'latest local llm news',
      );
      expect(uri.toString(),
          'http://192.168.1.50:8080/search?format=json&categories=general&language=en&q=latest+local+llm+news');
    });

    test('normalises trailing slashes and an existing /search suffix', () {
      expect(
        WebSearchService.searxngUri('https://search.example.com/', 'q').path,
        '/search',
      );
      expect(
        WebSearchService.searxngUri('https://example.com/searxng/search/', 'q')
            .path,
        '/searxng/search',
      );
    });

    test('rejects missing or non-http URLs', () {
      expect(() => WebSearchService.searxngUri('', 'q'),
          throwsA(isA<WebSearchException>()));
      expect(() => WebSearchService.searxngUri('ftp://host', 'q'),
          throwsA(isA<WebSearchException>()));
      expect(() => WebSearchService.searxngUri('not a url', 'q'),
          throwsA(isA<WebSearchException>()));
    });
  });

  group('WebSearchService SearXNG', () {
    test('parses title/url/content and respects the limit', () async {
      final stub = StubHttpClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.host, '192.168.1.50');
        expect(request.url.path, '/search');
        expect(request.url.queryParameters['q'], 'flutter riverpod');
        expect(request.url.queryParameters['format'], 'json');
        expect(request.headers['Accept'], 'application/json');
        return jsonResponse({
          'results': [
            {
              'title': 'First',
              'url': 'https://a.example/1',
              'content': 'Snippet one',
            },
            {
              'title': 'Second',
              'url': 'https://a.example/2',
              'content': 'Snippet two',
            },
            {'title': 'No url'},
            {
              'title': 'Third',
              'url': 'https://a.example/3',
              'content': '   ',
            },
          ],
        });
      });
      final service = WebSearchService(client: stub);
      final results = await service.search(
        provider: WebSearchProvider.searxng,
        query: 'flutter riverpod',
        searxngUrl: 'http://192.168.1.50:8080/',
        limit: 2,
      );
      expect(results, hasLength(2));
      expect(results[0].title, 'First');
      expect(results[0].url, 'https://a.example/1');
      expect(results[0].snippet, 'Snippet one');
      expect(results[1].title, 'Second');
    });

    test('requires the URL to be configured', () async {
      final service = WebSearchService(client: StubHttpClient((_) async {
        fail('no request expected');
      }));
      await expectLater(
        service.search(
          provider: WebSearchProvider.searxng,
          query: 'hello',
          searxngUrl: '   ',
        ),
        throwsA(
          isA<WebSearchException>().having(
            (e) => e.message,
            'message',
            contains('SearXNG URL'),
          ),
        ),
      );
    });

    test('explains how to enable JSON on a 403 response', () async {
      final stub = StubHttpClient(
          (_) async => jsonResponse({'error': 'forbidden'}, status: 403));
      final service = WebSearchService(client: stub);
      await expectLater(
        service.search(
          provider: WebSearchProvider.searxng,
          query: 'hello',
          searxngUrl: 'http://searx.local',
        ),
        throwsA(
          isA<WebSearchException>().having(
            (e) => e.message,
            'message',
            contains('JSON'),
          ),
        ),
      );
    });

    test('reports a non-JSON response clearly', () async {
      final stub = StubHttpClient((_) async => streamedResponse(
            [utf8.encode('<html>oops</html>')],
            headers: const {'content-type': 'text/html'},
          ));
      final service = WebSearchService(client: stub);
      await expectLater(
        service.search(
          provider: WebSearchProvider.searxng,
          query: 'hello',
          searxngUrl: 'http://searx.local',
        ),
        throwsA(
          isA<WebSearchException>().having(
            (e) => e.message,
            'message',
            contains('not valid JSON'),
          ),
        ),
      );
    });
  });

  group('WebSearchService Tavily', () {
    test('posts the key and query and parses results', () async {
      final stub = StubHttpClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.toString(), WebSearchService.tavilyEndpoint);
        expect(request.headers['Authorization'], 'Bearer tvly-test-key');
        final body =
            jsonDecode((request as http.Request).body) as Map<String, dynamic>;
        expect(body['query'], 'weather tomorrow');
        expect(body['max_results'], 5);
        expect(body['api_key'], 'tvly-test-key');
        return jsonResponse({
          'results': [
            {
              'title': 'Forecast',
              'url': 'https://weather.example',
              'content': 'Sunny.',
            },
          ],
        });
      });
      final service = WebSearchService(client: stub);
      final results = await service.search(
        provider: WebSearchProvider.tavily,
        query: 'weather tomorrow',
        apiKey: 'tvly-test-key',
      );
      expect(results, hasLength(1));
      expect(results.single.title, 'Forecast');
      expect(results.single.url, 'https://weather.example');
      expect(results.single.snippet, 'Sunny.');
    });

    test('requires an API key', () async {
      final service = WebSearchService(client: StubHttpClient((_) async {
        fail('no request expected');
      }));
      await expectLater(
        service.search(
          provider: WebSearchProvider.tavily,
          query: 'hello',
          apiKey: '',
        ),
        throwsA(
          isA<WebSearchException>().having(
            (e) => e.message,
            'message',
            contains('Tavily API key'),
          ),
        ),
      );
    });

    test('turns 401 into a key hint', () async {
      final stub = StubHttpClient(
          (_) async => jsonResponse({'detail': 'unauthorized'}, status: 401));
      final service = WebSearchService(client: stub);
      await expectLater(
        service.search(
          provider: WebSearchProvider.tavily,
          query: 'hello',
          apiKey: 'bad',
        ),
        throwsA(
          isA<WebSearchException>().having(
            (e) => e.message,
            'message',
            contains('rejected'),
          ),
        ),
      );
    });
  });

  group('WebSearchService Brave', () {
    test('sends the subscription token and parses web results', () async {
      final stub = StubHttpClient((request) async {
        expect(request.method, 'GET');
        expect(
            request.url.toString(), startsWith(WebSearchService.braveEndpoint));
        expect(request.url.queryParameters['q'], 'flights to tokyo');
        expect(request.url.queryParameters['count'], '5');
        expect(request.headers['X-Subscription-Token'], 'brave-test-key');
        expect(request.headers['Accept'], 'application/json');
        return jsonResponse({
          'web': {
            'results': [
              {
                'title': 'Flights',
                'url': 'https://flights.example',
                'description': 'Book a flight.',
              },
            ],
          },
        });
      });
      final service = WebSearchService(client: stub);
      final results = await service.search(
        provider: WebSearchProvider.brave,
        query: 'flights to tokyo',
        apiKey: 'brave-test-key',
      );
      expect(results, hasLength(1));
      expect(results.single.title, 'Flights');
      expect(results.single.url, 'https://flights.example');
      expect(results.single.snippet, 'Book a flight.');
    });

    test('treats a missing web section as zero results', () async {
      final stub = StubHttpClient((_) async => jsonResponse({'query': 'x'}));
      final service = WebSearchService(client: stub);
      expect(
        await service.search(
          provider: WebSearchProvider.brave,
          query: 'x',
          apiKey: 'k',
        ),
        isEmpty,
      );
    });

    test('requires an API key', () async {
      final service = WebSearchService(client: StubHttpClient((_) async {
        fail('no request expected');
      }));
      await expectLater(
        service.search(
          provider: WebSearchProvider.brave,
          query: 'hello',
          apiKey: ' ',
        ),
        throwsA(
          isA<WebSearchException>().having(
            (e) => e.message,
            'message',
            contains('Brave Search API key'),
          ),
        ),
      );
    });
  });

  test('off returns no results and makes no request', () async {
    final stub = StubHttpClient((_) async {
      fail('no request expected');
    });
    final service = WebSearchService(client: stub);
    expect(
      await service.search(
        provider: WebSearchProvider.off,
        query: 'anything',
      ),
      isEmpty,
    );
    expect(stub.requests, isEmpty);
  });
}
