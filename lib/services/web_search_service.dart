import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// Optional web-search tools the user can route questions through before the
/// model answers. Everything is off by default; the only requests made are
/// to the provider the user selects (and, for SearXNG, to the URL they type
/// in Settings — their own instance, which may be on their LAN or Tailnet).
enum WebSearchProvider {
  off,
  searxng,
  tavily,
  brave;

  String get label => switch (this) {
        WebSearchProvider.off => 'Off',
        WebSearchProvider.searxng => 'SearXNG',
        WebSearchProvider.tavily => 'Tavily',
        WebSearchProvider.brave => 'Brave Search',
      };

  /// Short provider name used in status lines and search-context headers.
  String get shortName => switch (this) {
        WebSearchProvider.off => 'off',
        WebSearchProvider.searxng => 'SearXNG',
        WebSearchProvider.tavily => 'Tavily',
        WebSearchProvider.brave => 'Brave Search',
      };

  static WebSearchProvider fromStorage(String? value) =>
      WebSearchProvider.values.firstWhere(
        (p) => p.name == value,
        orElse: () => WebSearchProvider.off,
      );
}

/// One web result passed to the model as context.
class SearchResult {
  const SearchResult({
    required this.title,
    required this.url,
    this.snippet = '',
  });

  final String title;
  final String url;
  final String snippet;
}

/// A user-facing web search failure (bad config, auth, network, bad JSON).
class WebSearchException implements Exception {
  const WebSearchException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A provider rate limit (HTTP 429), including any server-requested wait.
class WebSearchRateLimitException extends WebSearchException {
  const WebSearchRateLimitException(
    super.message, {
    this.retryAfter,
    this.providerName,
  });

  final Duration? retryAfter;
  final String? providerName;
}

/// Runs a web search against the selected provider.
///
/// - SearXNG: `GET {baseUrl}/search?q=…&format=json` on the user's own
///   instance (the instance must have `json` in `search.formats`).
/// - Tavily: `POST https://api.tavily.com/search` with the user's API key.
/// - Brave Search: `GET https://api.search.brave.com/res/v1/web/search`
///   with the user's `X-Subscription-Token`.
class WebSearchService {
  WebSearchService({
    http.Client? client,
    DateTime Function()? now,
    Future<void> Function(Duration)? sleep,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _now = now ?? DateTime.now,
        _sleep = sleep ?? Future<void>.delayed;

  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _sleep;

  static const Duration _timeout = Duration(seconds: 20);
  static const Duration _cacheTtl = Duration(minutes: 3);
  static const Duration _maxAutoRetryWait = Duration(seconds: 3);
  static const Duration _defaultCooldown = Duration(seconds: 60);
  static const String tavilyEndpoint = 'https://api.tavily.com/search';
  static const String braveEndpoint =
      'https://api.search.brave.com/res/v1/web/search';

  final Map<String, _CachedSearch> _cache = {};
  final Map<String, Future<List<SearchResult>>> _inFlight = {};
  final Map<WebSearchProvider, DateTime> _cooldownUntil = {};

  /// Search [query] with [provider]. Returns up to [limit] results, most
  /// relevant first. Throws [WebSearchException] with a message suitable for
  /// the chat error banner.
  ///
  /// Identical searches are cached briefly and concurrent duplicates share one
  /// request. A 429 becomes a provider cooldown so a model that retries tools
  /// immediately cannot keep hammering the rate limit.
  Future<List<SearchResult>> search({
    required WebSearchProvider provider,
    required String query,
    String? searxngUrl,
    String? apiKey,
    int limit = 5,
  }) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || provider == WebSearchProvider.off) {
      return Future.value(const []);
    }
    final key = _cacheKey(provider, trimmed, limit, searxngUrl, apiKey);
    final cached = _cache[key];
    if (cached != null && cached.expiresAt.isAfter(_now())) {
      return Future.value(cached.results);
    }
    final cooldown = _cooldownUntil[provider];
    if (cooldown != null && cooldown.isAfter(_now())) {
      final wait = cooldown.difference(_now());
      return Future.error(
        WebSearchRateLimitException(
          '${provider.label} rate limit reached (HTTP 429). '
          'Try again in ${_formatWait(wait)}.',
          retryAfter: wait,
          providerName: provider.label,
        ),
      );
    }
    final pending = _inFlight[key];
    if (pending != null) return pending;

    final future = _searchWithRateLimitRetry(
      provider: provider,
      query: trimmed,
      searxngUrl: searxngUrl ?? '',
      apiKey: apiKey ?? '',
      limit: limit,
    ).then((results) {
      _cache[key] = _CachedSearch(
        results,
        _now().add(_cacheTtl),
      );
      return results;
    }).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = future;
    return future;
  }

  String _cacheKey(
    WebSearchProvider provider,
    String query,
    int limit,
    String? searxngUrl,
    String? apiKey,
  ) {
    final normalized = query.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
    final String source;
    if (provider == WebSearchProvider.searxng) {
      source = (searxngUrl ?? '').trim();
    } else {
      source = '${apiKey?.trim().hashCode ?? 0}';
    }
    return '${provider.name}|$limit|${source.hashCode}|$normalized';
  }

  Future<List<SearchResult>> _searchWithRateLimitRetry({
    required WebSearchProvider provider,
    required String query,
    required String searxngUrl,
    required String apiKey,
    required int limit,
  }) async {
    var attempt = 0;
    while (true) {
      try {
        switch (provider) {
          case WebSearchProvider.searxng:
            final results = await _searchSearxng(query, searxngUrl, limit);
            _cooldownUntil.remove(provider);
            return results;
          case WebSearchProvider.tavily:
            final results = await _searchTavily(query, apiKey, limit);
            _cooldownUntil.remove(provider);
            return results;
          case WebSearchProvider.brave:
            final results = await _searchBrave(query, apiKey, limit);
            _cooldownUntil.remove(provider);
            return results;
          case WebSearchProvider.off:
            return const [];
        }
      } on WebSearchRateLimitException catch (e) {
        final wait = e.retryAfter ?? const Duration(seconds: 1);
        final cooldown = e.retryAfter == null
            ? _defaultCooldown
            : (e.retryAfter! < const Duration(seconds: 1)
                ? const Duration(seconds: 1)
                : e.retryAfter!);
        _cooldownUntil[provider] = _now().add(cooldown);
        if (attempt == 0 && wait <= _maxAutoRetryWait) {
          attempt += 1;
          if (wait > Duration.zero) await _sleep(wait);
          continue;
        }
        rethrow;
      }
    }
  }

  // --- SearXNG -------------------------------------------------------------

  static Uri searxngUri(String baseUrl, String query) {
    final trimmed = baseUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const WebSearchException(
        'SearXNG URL is invalid. Enter the full http:// or https:// URL of '
        'your instance in Settings → Web search.',
      );
    }
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.endsWith('/search')) {
      path = path.substring(0, path.length - '/search'.length);
    }
    return uri.replace(
      path: '$path/search',
      queryParameters: const {
        'format': 'json',
        'categories': 'general',
        'language': 'en',
      }.followedBy({'q': query}),
    );
  }

  Future<List<SearchResult>> _searchSearxng(
    String query,
    String baseUrl,
    int limit,
  ) async {
    if (baseUrl.trim().isEmpty) {
      throw const WebSearchException(
        'Add your SearXNG URL in Settings → Web search.',
      );
    }
    final uri = searxngUri(baseUrl, query);
    final response = await _get(
      uri,
      providerName: 'SearXNG',
      headers: const {'Accept': 'application/json'},
    );
    _ensureOk(response, providerName: 'SearXNG');
    final body = _decodeObject(response.body, 'SearXNG');
    final raw = body['results'];
    if (raw is! List) {
      throw const WebSearchException(
        'SearXNG returned an unexpected response. Make sure JSON format is '
        'enabled on your instance (search.formats in settings.yml).',
      );
    }
    return _mapResults(raw, limit, snippetKeys: const ['content', 'snippet']);
  }

  // --- Tavily --------------------------------------------------------------

  Future<List<SearchResult>> _searchTavily(
    String query,
    String key,
    int limit,
  ) async {
    final trimmedKey = key.trim();
    if (trimmedKey.isEmpty) {
      throw const WebSearchException(
        'Add your Tavily API key in Settings → Web search.',
      );
    }
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse(tavilyEndpoint),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'Authorization': 'Bearer $trimmedKey',
            },
            body: jsonEncode({
              'api_key': trimmedKey,
              'query': query,
              'max_results': limit,
              'search_depth': 'basic',
            }),
          )
          .timeout(_timeout);
    } on TimeoutException {
      throw const WebSearchException('Tavily search timed out.');
    } catch (e) {
      throw WebSearchException('Could not reach Tavily: $e');
    }
    _ensureOk(response, providerName: 'Tavily');
    final body = _decodeObject(response.body, 'Tavily');
    final raw = body['results'];
    if (raw is! List) {
      throw const WebSearchException(
        'Tavily returned an unexpected response.',
      );
    }
    return _mapResults(raw, limit, snippetKeys: const ['content', 'snippet']);
  }

  // --- Brave Search --------------------------------------------------------

  Future<List<SearchResult>> _searchBrave(
    String query,
    String key,
    int limit,
  ) async {
    final trimmedKey = key.trim();
    if (trimmedKey.isEmpty) {
      throw const WebSearchException(
        'Add your Brave Search API key in Settings → Web search.',
      );
    }
    final uri = Uri.parse(braveEndpoint).replace(queryParameters: {
      'q': query,
      'count': '$limit',
    });
    final response = await _get(
      uri,
      providerName: 'Brave Search',
      headers: {
        'Accept': 'application/json',
        'X-Subscription-Token': trimmedKey,
      },
    );
    _ensureOk(response, providerName: 'Brave Search');
    final body = _decodeObject(response.body, 'Brave Search');
    final web = body['web'];
    final raw = web is Map ? web['results'] : null;
    if (raw is! List) {
      // A valid Brave response with no web results omits the list entirely.
      if (web == null || (web is Map && !web.containsKey('results'))) {
        return const [];
      }
      throw const WebSearchException(
        'Brave Search returned an unexpected response.',
      );
    }
    return _mapResults(
      raw,
      limit,
      snippetKeys: const ['description', 'snippet'],
    );
  }

  // --- Shared helpers ------------------------------------------------------

  Future<http.Response> _get(
    Uri uri, {
    required String providerName,
    Map<String, String> headers = const {},
  }) async {
    try {
      return await _client.get(uri, headers: headers).timeout(_timeout);
    } on TimeoutException {
      throw WebSearchException('$providerName search timed out.');
    } catch (e) {
      throw WebSearchException('Could not reach $providerName: $e');
    }
  }

  void _ensureOk(http.Response response, {required String providerName}) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) return;
    if (providerName == 'SearXNG' && status == 403) {
      throw const WebSearchException(
        'SearXNG refused the JSON request (HTTP 403). Enable the JSON format '
        'in your instance settings (search.formats: [html, json]).',
      );
    }
    if (status == 401 || status == 403) {
      throw WebSearchException(
        '$providerName rejected the request (HTTP $status). Check the '
        '${providerName == 'SearXNG' ? 'URL' : 'API key'} in Settings → '
        'Web search.',
      );
    }
    if (status == 429) {
      final retryAfter = _parseRetryAfter(response.headers['retry-after']);
      final detail = _responseErrorDetail(response.body);
      final waitText = retryAfter == null
          ? 'Try again in a moment.'
          : 'Try again in ${_formatWait(retryAfter)}.';
      final detailText = detail.isEmpty ? '' : ' $detail';
      final separator = detail.isEmpty ||
              detail.endsWith('.') ||
              detail.endsWith('!') ||
              detail.endsWith('?')
          ? ' '
          : '. ';
      throw WebSearchRateLimitException(
        '$providerName rate limit reached (HTTP 429).$detailText'
        '$separator$waitText',
        retryAfter: retryAfter,
        providerName: providerName,
      );
    }
    throw WebSearchException('$providerName returned HTTP $status.');
  }

  Duration? _parseRetryAfter(String? header) {
    final raw = header?.trim() ?? '';
    if (raw.isEmpty) return null;
    final seconds = int.tryParse(raw);
    if (seconds != null) {
      return Duration(seconds: seconds < 0 ? 0 : seconds);
    }
    final date = DateTime.tryParse(raw);
    if (date != null) {
      final wait = date.toUtc().difference(_now().toUtc());
      return wait.isNegative ? Duration.zero : wait;
    }
    return null;
  }

  String _responseErrorDetail(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        Object? message;
        final detail = decoded['detail'];
        if (detail is Map) {
          message = detail['error'] ?? detail['message'];
        } else if (detail is String) {
          message = detail;
        }
        final error = decoded['error'];
        if (message == null) {
          if (error is Map) {
            message = error['message'] ?? error['error'];
          } else if (error is String) {
            message = error;
          }
        }
        message ??= decoded['message'];
        if (message is String && message.trim().isNotEmpty) {
          return _clip(message, 200);
        }
      }
    } catch (_) {
      // Fall back to a short plain-text snippet below.
    }
    return _clip(body.replaceAll(RegExp(r'<[^>]*>'), ' '), 140);
  }

  static String _formatWait(Duration wait) {
    final seconds = wait.inSeconds < 1 ? 1 : wait.inSeconds;
    if (seconds < 60) {
      return '$seconds second${seconds == 1 ? '' : 's'}';
    }
    final minutes = (seconds / 60).ceil();
    return '$minutes minute${minutes == 1 ? '' : 's'}';
  }

  Map<String, dynamic> _decodeObject(String body, String providerName) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Fall through to the friendly error.
    }
    throw WebSearchException(
      '$providerName returned a response that was not valid JSON.',
    );
  }

  List<SearchResult> _mapResults(
    List<dynamic> raw,
    int limit, {
    required List<String> snippetKeys,
  }) {
    final results = <SearchResult>[];
    for (final item in raw) {
      if (results.length >= limit) break;
      if (item is! Map) continue;
      final url = (item['url'] ?? item['link'] ?? '').toString().trim();
      if (url.isEmpty) continue;
      final title = (item['title'] ?? item['name'] ?? url).toString().trim();
      var snippet = '';
      for (final key in snippetKeys) {
        final value = item[key];
        if (value is String && value.trim().isNotEmpty) {
          snippet = value.trim();
          break;
        }
      }
      results.add(SearchResult(
        title: title.isEmpty ? url : title,
        url: url,
        snippet: _clip(snippet, 400),
      ));
    }
    return results;
  }

  static String _clip(String value, int max) {
    final clean = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= max) return clean;
    return '${clean.substring(0, max)}…';
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}

extension _MapFollowedBy on Map<String, String> {
  Map<String, String> followedBy(Map<String, String> other) =>
      {...this, ...other};
}

class _CachedSearch {
  const _CachedSearch(this.results, this.expiresAt);

  final List<SearchResult> results;
  final DateTime expiresAt;
}
