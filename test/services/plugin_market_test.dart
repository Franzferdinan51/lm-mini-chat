import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/plugin_market.dart';

void main() {
  test('marketplace catalog has unique ids and complete pins', () {
    final ids = <String>{};
    for (final plugin in hermesMarketPlugins) {
      expect(ids.add(plugin.id), isTrue, reason: 'duplicate ${plugin.id}');
      expect(plugin.repo, matches(RegExp(r'^[\w.-]+/[\w.-]+$')));
      expect(plugin.sha, matches(RegExp(r'^[0-9a-f]{40}$')));
      expect(plugin.title.trim(), isNotEmpty);
      expect(plugin.description.trim(), isNotEmpty);
      expect(plugin.maintainer.trim(), isNotEmpty);
      expect(plugin.version.trim(), isNotEmpty);
      expect(plugin.sourceUrl, startsWith('https://github.com/'));
    }
  });

  test('marketplace catalog covers many hosted MCP plugins', () {
    expect(hermesMarketPlugins.length, greaterThanOrEqualTo(30));
    expect(
      hermesMarketPlugins.map((plugin) => plugin.category).toSet(),
      containsAll(['web', 'tools', 'automation']),
    );
    expect(
      hermesMarketPlugins.where((plugin) => plugin.skillPaths.isNotEmpty),
      isNotEmpty,
    );
  });

  test('marketplace skill paths are relative SKILL.md files', () {
    for (final plugin in hermesMarketPlugins) {
      for (final path in plugin.skillPaths) {
        expect(path, startsWith('skills/'));
        expect(path, endsWith('/SKILL.md'));
        expect(path, isNot(contains('..')));
        expect(path, isNot(startsWith('/')));
      }
    }
  });

  test('marketplace urls are pinned to raw github content', () {
    for (final plugin in hermesMarketPlugins) {
      final url = plugin.rawUrl('plugin.json');
      expect(url, startsWith('https://raw.githubusercontent.com/'));
      expect(url, contains('/${plugin.sha}/'));
    }
  });
}
