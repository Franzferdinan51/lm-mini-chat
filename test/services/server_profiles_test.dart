import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/server_profiles.dart';
import 'package:lm_mini_chat/state/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ServerProfile (F4)', () {
    test('json round-trips name, url and key', () {
      const p = ServerProfile(
        id: 'a',
        name: 'Mac Studio',
        baseUrl: 'http://mac:1234/v1',
        apiKey: 'k',
      );
      final back = ServerProfile.fromJson(p.toJson());
      expect(back.id, 'a');
      expect(back.name, 'Mac Studio');
      expect(back.baseUrl, 'http://mac:1234/v1');
      expect(back.apiKey, 'k');
    });

    test('encode/decode round-trips a list; corrupt data decodes empty', () {
      const list = [
        ServerProfile(id: '1', name: 'One', baseUrl: 'http://a/v1'),
        ServerProfile(id: '2', name: 'Two', baseUrl: 'http://b/v1'),
      ];
      expect(decodeServerProfiles(encodeServerProfiles(list)), hasLength(2));
      expect(decodeServerProfiles('not json'), isEmpty);
      expect(decodeServerProfiles(null), isEmpty);
      expect(decodeServerProfiles('{"x":1}'), isEmpty);
    });

    test('presets carry fleet names and no credentials', () {
      final presets = defaultServerProfiles('http://localhost:1234/v1');
      expect(presets.map((p) => p.name),
          ['Mac Studio', 'Grievous', 'Batman']);
      expect(presets.every((p) => p.apiKey == null), isTrue);
      expect(presets.first.baseUrl, 'http://localhost:1234/v1');
    });

    test('matches() compares url and key, treating missing key as empty',
        () {
      const p = ServerProfile(id: '1', name: 'X', baseUrl: 'http://a/v1');
      expect(p.matches(baseUrl: 'http://a/v1'), isTrue);
      expect(p.matches(baseUrl: 'http://a/v1', apiKey: ''), isTrue);
      expect(p.matches(baseUrl: 'http://b/v1'), isFalse);
      expect(p.matches(baseUrl: 'http://a/v1', apiKey: 'k'), isFalse);
    });
  });

  group('SettingsController profiles (F4)', () {
    test('fresh install seeds presets; upsert/apply/delete persist',
        () async {
      FlutterSecureStorage.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(settingsProvider.notifier);
      // Wait for the async load to finish.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      var state = container.read(settingsProvider);
      expect(state.loaded, isTrue);
      expect(state.serverProfiles.map((p) => p.name),
          containsAll(['Mac Studio', 'Grievous', 'Batman']));

      const custom = ServerProfile(
        id: 'custom-1',
        name: 'Grievous',
        baseUrl: 'http://grievous:1234/v1',
        apiKey: 'secret',
      );
      await controller.upsertServerProfile(custom);
      state = container.read(settingsProvider);
      expect(
          state.serverProfiles.where((p) => p.id == 'custom-1'), hasLength(1));

      await controller.applyServerProfile(custom);
      state = container.read(settingsProvider);
      expect(state.baseUrl, 'http://grievous:1234/v1');
      expect(state.apiKey, 'secret');
      expect(state.activeServerProfile?.id, 'custom-1');

      await controller.deleteServerProfile('custom-1');
      state = container.read(settingsProvider);
      expect(state.serverProfiles.any((p) => p.id == 'custom-1'), isFalse);
    });

    test('saveCurrentAsProfile captures the live endpoint', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(settingsProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await controller.setServerConfig(
          baseUrl: 'http://batman:1234/v1', apiKey: 'bk');
      final saved = await controller.saveCurrentAsProfile('Batman LAN');
      expect(saved.baseUrl, 'http://batman:1234/v1');
      expect(saved.apiKey, 'bk');
      expect(
        container
            .read(settingsProvider)
            .serverProfiles
            .any((p) => p.id == saved.id),
        isTrue,
      );
    });
  });
}
