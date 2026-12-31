import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:lm_mini_chat/services/notebook_service.dart';
import 'package:lm_mini_chat/services/plugin_market.dart';
import 'package:lm_mini_chat/services/plugin_service.dart';

import '../helpers.dart';

const _skill = '''---
name: github-locker
description: Find open-source GitHub projects from the public catalog.
---

# GitHub.Locker

Use the connector to search trending repositories.
''';

void main() {
  late Directory tempDir;
  late NotebookService notebook;
  late List<Uri> requests;

  http.Client stubClient({
    int status = 200,
    String? mcpOverride,
    String? skillOverride,
  }) {
    return StubHttpClient((request) async {
      requests.add(request.url);
      final path = request.url.path;
      if (status != 200) {
        return http.StreamedResponse(Stream.value(utf8.encode('down')), status);
      }
      if (path.endsWith('plugin.json')) {
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'name': 'github-locker',
                'version': '1.0.0',
                'description': 'Test plugin',
                'author': {'name': 'GitHub.Locker'},
              }),
            ),
          ),
          200,
        );
      }
      if (path.endsWith('mcp.json')) {
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              mcpOverride ??
                  jsonEncode({
                    'mcpServers': {
                      'github-locker': {
                        'type': 'streamable-http',
                        'url': 'https://github.locker/mcp',
                      },
                    },
                  }),
            ),
          ),
          200,
        );
      }
      if (path.endsWith('SKILL.md')) {
        return http.StreamedResponse(
          Stream.value(utf8.encode(skillOverride ?? _skill)),
          200,
        );
      }
      return http.StreamedResponse(Stream.value(const []), 404);
    });
  }

  PluginService service(http.Client client) => PluginService(
    directoryProvider: () async => tempDir,
    notebookService: notebook,
    client: client,
    now: () => DateTime.utc(2026, 12, 31, 12),
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('plugin_service_test');
    notebook = NotebookService(directoryProvider: () async => tempDir);
    requests = [];
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('installs pinned plugin skills and manifest', () async {
    final plugin = hermesMarketPlugins.firstWhere(
      (item) => item.id == 'github-locker',
    );
    final result = await service(stubClient()).install(plugin);

    expect(result.skills, hasLength(1));
    expect(result.skills.single.name, 'github-locker');
    expect(result.plugin.mcpServerId, 'plugin-github-locker');
    expect(result.plugin.connectorUrl, 'https://github.locker/mcp');
    expect(requests, hasLength(3));
    expect(
      requests.map((url) => url.toString()),
      everyElement(startsWith('https://raw.githubusercontent.com/')),
    );

    final skills = await notebook.listSkills();
    expect(skills.map((skill) => skill.slug), [
      'plugin-github-locker-github-locker',
    ]);

    final installed = await service(stubClient()).loadInstalled();
    expect(installed, hasLength(1));
    expect(installed.single.title, 'GitHub.Locker');
    expect(installed.single.sha, plugin.sha);

    final manifest = File(
      '${tempDir.path}/notebook/plugins/github-locker.json',
    );
    expect(await manifest.exists(), isTrue);
  });

  test('truncates overly long upstream skill descriptions', () async {
    final plugin = hermesMarketPlugins.firstWhere(
      (item) => item.id == 'github-locker',
    );
    final longSkill =
        '''---
name: github-locker
description: ${'Find open-source projects. ' * 20}
---

# GitHub.Locker

Use the connector.
''';
    final svc = service(stubClient(skillOverride: longSkill));
    final result = await svc.install(plugin);
    expect(
      result.skills.single.description.length,
      lessThanOrEqualTo(maxSkillDescriptionChars),
    );
    final saved = await notebook.listSkills();
    expect(saved.single.description.length, lessThanOrEqualTo(200));
    expect(saved.single.description, endsWith('…'));
  });

  test('installs connector-only plugin without skills', () async {
    final plugin = hermesMarketPlugins.firstWhere(
      (item) => item.id == 'todbites',
    );
    final result = await service(stubClient()).install(plugin);

    expect(result.skills, isEmpty);
    expect(result.plugin.skillSlugs, isEmpty);
    expect(result.plugin.connectorUrl, 'https://github.locker/mcp');
    expect(await notebook.listSkills(), isEmpty);
    expect(requests, hasLength(2));
  });

  test('uninstall removes record and installed skills', () async {
    final plugin = hermesMarketPlugins.firstWhere(
      (item) => item.id == 'github-locker',
    );
    final svc = service(stubClient());
    await svc.install(plugin);
    expect(await notebook.listSkills(), hasLength(1));

    await svc.uninstall(plugin.id);
    expect(await notebook.listSkills(), isEmpty);
    expect(await svc.loadInstalled(), isEmpty);
  });

  test('rejects stdio-only plugins', () async {
    final plugin = hermesMarketPlugins.firstWhere(
      (item) => item.id == 'github-locker',
    );
    final svc = service(
      stubClient(
        mcpOverride: jsonEncode({
          'mcpServers': {
            'local': {
              'type': 'stdio',
              'command': 'sh',
              'args': ['run.sh'],
            },
          },
        }),
      ),
    );
    await expectLater(
      () => svc.install(plugin),
      throwsA(
        isA<PluginException>().having(
          (e) => e.message,
          'message',
          contains('stdio'),
        ),
      ),
    );
    expect(await notebook.listSkills(), isEmpty);
    expect(await svc.loadInstalled(), isEmpty);
  });

  test(
    'download failure surfaces status and leaves nothing installed',
    () async {
      final plugin = hermesMarketPlugins.firstWhere(
        (item) => item.id == 'github-locker',
      );
      final svc = service(stubClient(status: 500));
      await expectLater(
        () => svc.install(plugin),
        throwsA(isA<PluginException>()),
      );
      expect(await notebook.listSkills(), isEmpty);
      expect(await svc.loadInstalled(), isEmpty);
    },
  );
}
