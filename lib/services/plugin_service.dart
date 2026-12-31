import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'notebook_service.dart';
import 'plugin_market.dart';

/// Raised when a Hermes Market plugin cannot be downloaded or installed.
class PluginException implements Exception {
  const PluginException(this.message);

  final String message;

  @override
  String toString() => message;
}

class InstalledPlugin {
  const InstalledPlugin({
    required this.id,
    required this.title,
    required this.version,
    required this.sha,
    required this.maintainer,
    required this.skillSlugs,
    required this.mcpServerId,
    required this.connectorName,
    required this.connectorUrl,
    required this.installedAt,
  });

  final String id;
  final String title;
  final String version;
  final String sha;
  final String maintainer;
  final List<String> skillSlugs;
  final String mcpServerId;
  final String connectorName;
  final String connectorUrl;
  final DateTime installedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'version': version,
    'sha': sha,
    'maintainer': maintainer,
    'skillSlugs': skillSlugs,
    'mcpServerId': mcpServerId,
    'connectorName': connectorName,
    'connectorUrl': connectorUrl,
    'installedAt': installedAt.toIso8601String(),
  };

  static InstalledPlugin? fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final mcpServerId = json['mcpServerId'];
    final mcpUrl = json['connectorUrl'];
    if (id is! String || id.isEmpty) return null;
    if (mcpServerId is! String || mcpServerId.isEmpty) return null;
    if (mcpUrl is! String || mcpUrl.isEmpty) return null;
    return InstalledPlugin(
      id: id,
      title: json['title'] is String ? json['title'] as String : id,
      version: json['version'] is String ? json['version'] as String : '',
      sha: json['sha'] is String ? json['sha'] as String : '',
      maintainer: json['maintainer'] is String
          ? json['maintainer'] as String
          : '',
      skillSlugs: (json['skillSlugs'] is List)
          ? (json['skillSlugs'] as List).whereType<String>().toList()
          : const [],
      mcpServerId: mcpServerId,
      connectorName: json['connectorName'] is String
          ? json['connectorName'] as String
          : '',
      connectorUrl: mcpUrl,
      installedAt:
          DateTime.tryParse('${json['installedAt']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class PluginInstallResult {
  const PluginInstallResult({required this.plugin, required this.skills});

  final InstalledPlugin plugin;
  final List<NotebookSkill> skills;
}

/// Downloads pinned Hermes Market plugin packages into the local notebook
/// store. Skills become on-demand notebook skills; the connector is returned
/// for the controller to add through the normal MCP provider.
class PluginService {
  PluginService({
    NotebookDirectoryProvider? directoryProvider,
    NotebookService? notebookService,
    http.Client? client,
    DateTime Function()? now,
  }) : _directoryProvider =
           directoryProvider ?? getApplicationDocumentsDirectory,
       _notebook =
           notebookService ??
           NotebookService(directoryProvider: directoryProvider),
       _client = client ?? http.Client(),
       _now = now ?? DateTime.now;

  final NotebookDirectoryProvider _directoryProvider;
  final NotebookService _notebook;
  final http.Client _client;
  final DateTime Function() _now;

  Future<Directory> _pluginsDirectory() async {
    final base = await _directoryProvider();
    final root = Directory(p.join(base.path, 'notebook', 'plugins'));
    if (!await root.exists()) await root.create(recursive: true);
    return root;
  }

  Future<List<InstalledPlugin>> loadInstalled() async {
    final dir = await _pluginsDirectory();
    final result = <InstalledPlugin>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      if (p.basename(entity.path).startsWith('.')) continue;
      try {
        final decoded = jsonDecode(await entity.readAsString());
        if (decoded is Map) {
          final parsed = InstalledPlugin.fromJson(
            Map<String, dynamic>.from(decoded),
          );
          if (parsed != null) result.add(parsed);
        }
      } catch (_) {
        // A corrupt plugin record should not hide the rest of the catalog.
      }
    }
    result.sort((a, b) => b.installedAt.compareTo(a.installedAt));
    return result;
  }

  Future<String> _fetch(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'raw.githubusercontent.com') {
      throw const PluginException(
        'Refusing to download from an untrusted URL.',
      );
    }
    try {
      final response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) {
        throw PluginException(
          'Download failed (${response.statusCode}) for ${uri.pathSegments.last}.',
        );
      }
      return response.body;
    } on PluginException {
      rethrow;
    } catch (e) {
      throw PluginException('Could not reach Hermes Market: $e');
    }
  }

  Map<String, dynamic> _decodeObject(String raw, String label) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    throw PluginException('$label is not valid JSON.');
  }

  Future<PluginInstallResult> install(HermesMarketPlugin plugin) async {
    final pluginJson = _decodeObject(
      await _fetch(plugin.rawUrl('plugin.json')),
      'plugin.json',
    );
    final mcpJson = _decodeObject(
      await _fetch(plugin.rawUrl('mcp.json')),
      'mcp.json',
    );

    final servers = mcpJson['mcpServers'];
    if (servers is! Map || servers.isEmpty) {
      throw const PluginException(
        'This plugin does not declare an MCP server.',
      );
    }
    String? connectorName;
    String? connectorUrl;
    for (final entry in servers.entries) {
      final config = entry.value;
      if (config is! Map) continue;
      final type = '${config['type'] ?? ''}'.toLowerCase();
      final url = config['url'];
      if ((type == 'streamable-http' || type == 'http') &&
          url is String &&
          (url.startsWith('https://') || url.startsWith('http://'))) {
        connectorName = '${entry.key}';
        connectorUrl = url;
        break;
      }
    }
    if (connectorUrl == null) {
      throw const PluginException(
        'This plugin uses a local stdio connector, which this app cannot run.',
      );
    }

    final skills = <NotebookSkill>[];
    final slugs = <String>[];
    for (final path in plugin.skillPaths) {
      final raw = await _fetch(plugin.rawUrl(path));
      final fallback = path.split('/').length >= 2
          ? path.split('/')[path.split('/').length - 2]
          : plugin.id;
      final parsed = parseNotebookSkill(raw, fallbackName: fallback);
      if (parsed == null) {
        throw PluginException('SKILL.md at $path is malformed.');
      }
      if (parsed.body.length > maxSkillBodyChars) {
        throw PluginException(
          'Skill "${parsed.name}" is too large for this app '
          '(${parsed.body.length}/$maxSkillBodyChars characters).',
        );
      }
      final slug = normalizeNotebookSlug('plugin-${plugin.id}-${parsed.slug}');
      if (slug == null || slug.length > 64) {
        throw PluginException('Skill "${parsed.name}" has an invalid name.');
      }
      if (slugs.contains(slug)) {
        throw PluginException('Duplicate skill "${parsed.name}" in package.');
      }
      slugs.add(slug);
      final description = parsed.description.length > maxSkillDescriptionChars
          ? '${parsed.description.substring(0, maxSkillDescriptionChars - 3).trimRight()}…'
          : parsed.description;
      skills.add(
        NotebookSkill(
          slug: slug,
          name: parsed.name,
          description: description,
          body: parsed.body,
        ),
      );
    }

    final saved = <String>[];
    try {
      for (final skill in skills) {
        await _notebook.saveSkill(
          slug: skill.slug,
          name: skill.name,
          description: skill.description,
          body: skill.body,
        );
        saved.add(skill.slug);
      }
      final installed = InstalledPlugin(
        id: plugin.id,
        title: plugin.title,
        version: pluginJson['version'] is String
            ? pluginJson['version'] as String
            : plugin.version,
        sha: plugin.sha,
        maintainer:
            pluginJson['author'] is Map &&
                (pluginJson['author'] as Map)['name'] is String
            ? (pluginJson['author'] as Map)['name'] as String
            : plugin.maintainer,
        skillSlugs: slugs,
        mcpServerId: 'plugin-${plugin.id}',
        connectorName: connectorName!,
        connectorUrl: connectorUrl,
        installedAt: _now(),
      );
      final dir = await _pluginsDirectory();
      final file = File(p.join(dir.path, '${plugin.id}.json'));
      final temp = File(p.join(dir.path, '.${plugin.id}.json.tmp'));
      await temp.writeAsString(jsonEncode(installed.toJson()), flush: true);
      await temp.rename(file.path);
      return PluginInstallResult(plugin: installed, skills: skills);
    } catch (e) {
      for (final slug in saved) {
        try {
          await _notebook.deleteSkill(slug);
        } catch (_) {}
      }
      if (e is PluginException) rethrow;
      throw PluginException('Could not install plugin: $e');
    }
  }

  /// Removes the plugin record and the skills it installed. Connector removal
  /// is handled by the controller after this succeeds.
  Future<void> uninstall(String pluginId) async {
    final dir = await _pluginsDirectory();
    final file = File(p.join(dir.path, '$pluginId.json'));
    InstalledPlugin? installed;
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          installed = InstalledPlugin.fromJson(
            Map<String, dynamic>.from(decoded),
          );
        }
      } catch (_) {}
    }
    for (final slug in installed?.skillSlugs ?? const <String>[]) {
      await _notebook.deleteSkill(slug);
    }
    if (await file.exists()) await file.delete();
  }

  void dispose() => _client.close();
}
