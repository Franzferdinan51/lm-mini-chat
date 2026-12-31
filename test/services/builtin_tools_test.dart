import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/builtin_tools.dart';
import 'package:lm_mini_chat/services/web_search_service.dart';

import '../helpers.dart';

void main() {
  test('builtinTools advertises fetch/time/calculator and optional search', () {
    final withSearch = builtinTools(webSearchEnabled: true)
        .map((t) => '${t.serverId}/${t.name}')
        .toList();
    expect(
      withSearch,
      containsAll(<String>[
        'builtin/fetch',
        'builtin/web_search',
        'builtin/current_time',
        'builtin/search_chat_history',
        'builtin/calculator',
      ]),
    );

    final noSearch = builtinTools(webSearchEnabled: false)
        .map((t) => t.name)
        .toList();
    expect(noSearch, contains('fetch'));
    expect(noSearch, isNot(contains('web_search')));
    expect(noSearch, isNot(contains('memory')));
    expect(
      builtinTools(
        webSearchEnabled: false,
        memoryEnabled: true,
      ).map((t) => t.name),
      contains('memory'),
    );
    final plain = builtinTools(webSearchEnabled: false).map((t) => t.name);
    expect(plain, isNot(contains('jot_note')));
    final notebook = builtinTools(
      webSearchEnabled: false,
      notebookEnabled: true,
    ).map((t) => t.name);
    expect(
      notebook,
      containsAll(<String>[
        'jot_note',
        'read_notes',
        'list_notes',
        'search_notes',
        'load_skill',
        'save_skill',
      ]),
    );
    expect(
      builtinTools(
        webSearchEnabled: false,
        searchToolsEnabled: true,
      ).map((t) => t.name),
      contains('search_tools'),
    );
    expect(
      builtinTools(webSearchEnabled: false).map((t) => t.name),
      isNot(contains('search_tools')),
    );
  });

  test('fetch strips HTML/script content and returns readable text', () async {
    final stub = StubHttpClient(
      (_) async => streamedResponse(
        [
          utf8.encode(
            '<html><head><title>T</title><script>alert(1)</script></head>'
            '<body><h1>Hello</h1><p>World &amp; friends</p>'
            '<style>.x{}</style></body></html>',
          ),
        ],
        headers: const {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    final executor = BuiltinToolExecutor(client: stub);
    final text = await executor.execute(
      name: 'fetch',
      arguments: {'url': 'https://example.com/page'},
      searchProvider: WebSearchProvider.off,
      searxngUrl: '',
    );
    expect(text, contains('URL: https://example.com/page'));
    expect(text, contains('Hello'));
    expect(text, contains('World & friends'));
    expect(text, isNot(contains('alert(1)')));
    expect(text, isNot(contains('<h1>')));
    executor.dispose();
  });

  test(
    'fetch detects HTML without content-type and decodes entities',
    () async {
      final stub = StubHttpClient(
        (_) async => streamedResponse(
          [
            utf8.encode(
              '<html><body><p>Tom &#x27;n&#39; Jerry&#x2014;</p></body></html>',
            ),
          ],
          headers: const {'content-type': 'application/octet-stream'},
        ),
      );
      final executor = BuiltinToolExecutor(client: stub);
      final text = await executor.execute(
        name: 'fetch',
        arguments: const {'url': 'https://example.com/noctype'},
        searchProvider: WebSearchProvider.off,
        searxngUrl: '',
      );
      expect(text, contains("Tom 'n' Jerry—"));
      expect(text, isNot(contains('<html>')));
      executor.dispose();
    },
  );

  test('fetch rejects non-http URLs without a network call', () async {
    final stub = StubHttpClient((_) async {
      fail('fetch must not run for an invalid URL');
    });
    final executor = BuiltinToolExecutor(client: stub);
    await expectLater(
      executor.execute(
        name: 'fetch',
        arguments: {'url': 'file:///etc/passwd'},
        searchProvider: WebSearchProvider.off,
        searxngUrl: '',
      ),
      throwsA(isA<BuiltinToolException>()),
    );
    expect(stub.requests, isEmpty);
    executor.dispose();
  });

  test('web_search uses the configured provider and formats results', () async {
    final stub = StubHttpClient((request) async {
      expect(request.url.host, 'searx.local');
      return streamedResponse(
        [
          utf8.encode(
            jsonEncode({
              'results': [
                {
                  'title': 'Result One',
                  'url': 'https://one.example',
                  'content': 'Fact one',
                },
              ],
            }),
          ),
        ],
        headers: const {'content-type': 'application/json'},
      );
    });
    final executor = BuiltinToolExecutor(
      searchService: WebSearchService(client: stub),
    );
    final text = await executor.execute(
      name: 'web_search',
      arguments: {'query': 'flutter'},
      searchProvider: WebSearchProvider.searxng,
      searxngUrl: 'http://searx.local',
    );
    expect(text, contains('Result One'));
    expect(text, contains('https://one.example'));
    expect(text, contains('Fact one'));
    executor.dispose();
  });

  test('web_search reports when the provider is off', () async {
    final executor = BuiltinToolExecutor();
    await expectLater(
      executor.execute(
        name: 'web_search',
        arguments: {'query': 'anything'},
        searchProvider: WebSearchProvider.off,
        searxngUrl: '',
      ),
      throwsA(isA<BuiltinToolException>()),
    );
    executor.dispose();
  });

  test('current_time returns local and UTC timestamps', () async {
    final executor = BuiltinToolExecutor();
    final local = await executor.execute(
      name: 'current_time',
      arguments: const {},
      searchProvider: WebSearchProvider.off,
      searxngUrl: '',
    );
    expect(local, contains('Current local time:'));
    final utc = await executor.execute(
      name: 'current_time',
      arguments: const {'timezone': 'utc'},
      searchProvider: WebSearchProvider.off,
      searxngUrl: '',
    );
    expect(utc, contains('Current UTC time:'));
    expect(utc, contains('Z'));
    executor.dispose();
  });

  test('calculator evaluates arithmetic safely', () async {
    final executor = BuiltinToolExecutor();
    final result = await executor.execute(
      name: 'calculator',
      arguments: {'expression': '(12.5 * 4) / 3 + sqrt(4)'},
      searchProvider: WebSearchProvider.off,
      searxngUrl: '',
    );
    expect(result, contains('18.6666666667'));
    final bad = await executor
        .execute(
          name: 'calculator',
          arguments: {'expression': '1 / 0'},
          searchProvider: WebSearchProvider.off,
          searxngUrl: '',
        )
        .catchError(
          (Object e) => 'error: ${e is BuiltinToolException ? e.message : e}',
        );
    expect(bad, contains('error:'));
    executor.dispose();
  });

  test('current_time local includes an explicit UTC offset', () async {
    final executor = BuiltinToolExecutor();
    final local = await executor.execute(
      name: 'current_time',
      arguments: const {},
      searchProvider: WebSearchProvider.off,
      searxngUrl: '',
    );
    expect(local, matches(RegExp(r'[+-]\d{2}:\d{2}')));
    executor.dispose();
  });

  test(
    'fetch decodes escaped entities exactly once and ignores bad ones',
    () async {
      final stub = StubHttpClient(
        (_) async => streamedResponse(
          [
            utf8.encode(
              '<html><body><p>&amp;lt; &#999999999; &#x110000; ok</p>'
              '</body></html>',
            ),
          ],
          headers: const {'content-type': 'text/html; charset=utf-8'},
        ),
      );
      final executor = BuiltinToolExecutor(client: stub);
      final text = await executor.execute(
        name: 'fetch',
        arguments: const {'url': 'https://example.com/entities'},
        searchProvider: WebSearchProvider.off,
        searxngUrl: '',
      );
      expect(text, contains('&lt;'));
      expect(text, isNot(contains('< ok')));
      expect(text, contains('ok'));
      executor.dispose();
    },
  );

  test('fetch caps large response bodies before decoding', () async {
    final big = '<html><body><p>${'a' * (3 * 1024 * 1024)}</p></body></html>';
    final stub = StubHttpClient(
      (_) async => streamedResponse(
        [utf8.encode(big)],
        headers: const {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    final executor = BuiltinToolExecutor(client: stub);
    final text = await executor.execute(
      name: 'fetch',
      arguments: const {'url': 'https://example.com/big'},
      searchProvider: WebSearchProvider.off,
      searxngUrl: '',
    );
    expect(text.length, lessThan(13000));
    expect(text, contains('truncated'));
    executor.dispose();
  });
}
