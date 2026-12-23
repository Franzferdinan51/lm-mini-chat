import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'model_service.dart';

/// A reachable OpenAI-compatible server found on this device or local network.
class DiscoveredServer {
  const DiscoveredServer({
    required this.baseUrl,
    required this.models,
    required this.latencyMs,
    this.requiresAuth = false,
    this.source = 'lan',
  });

  /// Normalized base URL including `/v1`, e.g. `http://192.168.1.20:1234/v1`.
  final String baseUrl;

  /// Raw models reported by `GET /v1/models` (may include embeddings).
  final List<ServerModel> models;

  final int latencyMs;

  /// True when the server answered 401/403: it exists but needs an API key.
  final bool requiresAuth;

  /// Where the candidate came from: `local`, `emulator`, or `lan`.
  final String source;

  /// Models the app can actually chat with (decision/drafter/embedding aside).
  List<ServerModel> get chatModels => models
      .where(
        (m) => !isUtilityModelId(m.id) && !m.id.toLowerCase().contains('embed'),
      )
      .toList(growable: false);

  String get hostLabel {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null) return baseUrl;
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }
}

/// Finds LM Studio / LM Link / other OpenAI-compatible servers on this device
/// and the local network. Read-only probes: `GET {baseUrl}/models` only.
///
/// Candidate order:
///  * loopback / emulator addresses (`127.0.0.1`, `localhost`, `10.0.2.2`)
///  * every private IPv4 `/24` this device is on, port 1234 (LM Studio) and
///    11434 (Ollama)
///
/// Probes loopback first, then always sweeps the local subnet with bounded
/// concurrency and short per-probe timeouts, so a local server never hides a
/// network instance.
class ServerDiscoveryService {
  ServerDiscoveryService({
    http.Client? client,
    Future<List<String>> Function()? localAddresses,
    this.ports = const [1234, 11434],
    this.probeTimeout = const Duration(milliseconds: 350),
    this.maxHosts = 254,
    this.concurrency = 64,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _localAddresses = localAddresses;

  final http.Client _client;
  final bool _ownsClient;
  final Future<List<String>> Function()? _localAddresses;
  final List<int> ports;
  final Duration probeTimeout;
  final int maxHosts;
  final int concurrency;

  static const loopbackCandidates = <({String baseUrl, String source})>[
    (baseUrl: 'http://127.0.0.1:1234/v1', source: 'local'),
    (baseUrl: 'http://localhost:1234/v1', source: 'local'),
    (baseUrl: 'http://10.0.2.2:1234/v1', source: 'emulator'),
  ];

  /// Scan for reachable servers. Never throws: unreachable probes are simply
  /// skipped. [onProgress] reports LAN scan progress (done, total).
  Future<List<DiscoveredServer>> discover({
    String? apiKey,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) return const [];
    final results = <DiscoveredServer>[];
    final seen = <String>{};

    // 1. Local / emulator candidates first (fast and deterministic). Probe
    // them in order and stop at the first hit: 127.0.0.1 and localhost are
    // the same local server, so showing both just duplicates the row.
    for (final candidate in loopbackCandidates) {
      if (isCancelled?.call() ?? false) return results;
      final hit = await _probe(candidate.baseUrl, candidate.source, apiKey);
      if (hit != null) {
        if (seen.add(hit.baseUrl)) results.add(hit);
        break;
      }
    }
    if (isCancelled?.call() ?? false) {
      return results;
    }

    // 2. Private LAN sweep on common OpenAI-compatible ports. Always scan even
    // when loopback answered: a phone can have a local OpenAI-compatible
    // server while the LM Studio instance the user wants is another machine
    // on the Wi-Fi network.
    List<String> addresses;
    try {
      addresses = _localAddresses != null
          ? await _localAddresses()
          : await _defaultLocalAddresses();
    } catch (_) {
      addresses = const [];
    }
    final prefixes = <String>{};
    for (final address in addresses) {
      final prefix = _privateSubnetPrefix(address);
      if (prefix != null) prefixes.add(prefix);
    }
    if (prefixes.isEmpty) return results;

    final candidates = <({String baseUrl, String source})>[];
    for (final prefix in prefixes) {
      final ownHost = _lastOctetForOwnPrefix(prefix, addresses);
      for (var host = 1; host <= maxHosts; host++) {
        if (host == ownHost) continue;
        for (final port in ports) {
          candidates.add((
            baseUrl: 'http://$prefix.$host:$port/v1',
            source: 'lan',
          ));
        }
      }
    }
    if (candidates.isEmpty) return results;

    var nextIndex = 0;
    var done = 0;
    final total = candidates.length;

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() ?? false) return;
        final index = nextIndex++;
        if (index >= candidates.length) return;
        final candidate = candidates[index];
        final hit = await _probe(candidate.baseUrl, candidate.source, apiKey);
        done++;
        if (!(isCancelled?.call() ?? false)) {
          onProgress?.call(done, total);
        }
        if (hit != null && seen.add(hit.baseUrl)) {
          results.add(hit);
        }
      }
    }

    final workerCount =
        candidates.length < concurrency ? candidates.length : concurrency;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    results.sort((a, b) {
      final sourceOrder =
          _sourceRank(a.source).compareTo(_sourceRank(b.source));
      if (sourceOrder != 0) return sourceOrder;
      return b.chatModels.length.compareTo(a.chatModels.length);
    });
    return results;
  }

  static int _sourceRank(String source) => switch (source) {
        'local' => 0,
        'emulator' => 1,
        _ => 2,
      };

  Future<List<String>> _defaultLocalAddresses() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final out = <String>[];
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (!out.contains(address.address)) out.add(address.address);
      }
    }
    return out;
  }

  Future<DiscoveredServer?> _probe(
    String baseUrl,
    String source,
    String? apiKey,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      final uri = Uri.parse('$baseUrl/models');
      final headers = <String, String>{'Accept': 'application/json'};
      if (apiKey != null && apiKey.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${apiKey.trim()}';
      }
      final response =
          await _client.get(uri, headers: headers).timeout(probeTimeout);
      stopwatch.stop();
      if (response.statusCode == 401 || response.statusCode == 403) {
        return DiscoveredServer(
          baseUrl: baseUrl,
          models: const [],
          latencyMs: stopwatch.elapsedMilliseconds,
          requiresAuth: true,
          source: source,
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(response.body);
      } catch (_) {
        return null;
      }
      if (decoded is! Map) return null;
      final data = decoded['data'];
      if (data is! List) return null;
      final models = <ServerModel>[];
      final ids = <String>{};
      for (final item in data) {
        if (item is! Map) continue;
        final id = item['id'];
        if (id is! String || id.trim().isEmpty) continue;
        if (!ids.add(id)) continue;
        final ownedBy = item['owned_by'];
        models.add(
          ServerModel(
            id: id,
            ownedBy: ownedBy is String ? ownedBy : null,
          ),
        );
      }
      return DiscoveredServer(
        baseUrl: baseUrl,
        models: models,
        latencyMs: stopwatch.elapsedMilliseconds,
        source: source,
      );
    } catch (_) {
      return null;
    }
  }

  /// `192.168.1.23` → `192.168.1` when the address is RFC1918 private.
  static String? _privateSubnetPrefix(String address) {
    final parts = address.split('.');
    if (parts.length != 4) return null;
    final octets = parts.map(int.tryParse).toList(growable: false);
    if (octets.any((o) => o == null || o < 0 || o > 255)) return null;
    final a = octets[0]!;
    final b = octets[1]!;
    final isPrivate =
        a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31);
    if (!isPrivate) return null;
    return '${octets[0]}.${octets[1]}.${octets[2]}';
  }

  static int? _lastOctetForOwnPrefix(String prefix, List<String> addresses) {
    for (final address in addresses) {
      if (address.startsWith('$prefix.')) {
        final last = int.tryParse(address.split('.').last);
        if (last != null) return last;
      }
    }
    return null;
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}

/// Normalizes a user-entered server address: adds http:// when missing,
/// strips trailing slashes, and appends `/v1` when no path was given.
/// Returns null when the result is not a usable http(s) URL.
String? normalizeServerUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) return null;
  // Reject whitespace: Uri.tryParse would happily percent-encode "not a url".
  if (RegExp(r'\s').hasMatch(value)) return null;
  if (!value.contains('://')) value = 'http://$value';
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  // An empty path gets the OpenAI-compatible prefix; a custom path is kept
  // as entered (the user may be using a reverse proxy with its own prefix).
  if (path.isEmpty) path = '/v1';
  final normalized = uri.replace(path: path).toString();
  return normalized.endsWith('/')
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
}
