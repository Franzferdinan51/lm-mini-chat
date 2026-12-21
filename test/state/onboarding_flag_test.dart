import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/state/providers.dart';

class _ControlledStorage extends FlutterSecureStorage {
  _ControlledStorage()
      : firstRead = Completer<void>(),
        loaderWrite = Completer<void>();

  final Completer<void> firstRead;
  final Completer<void> loaderWrite;
  final Map<String, String?> values = <String, String?>{};
  bool _readsReleased = false;

  void releaseReads() {
    _readsReleased = true;
    firstRead.complete();
  }

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (key == 'settings.baseUrl' && !_readsReleased) {
      await firstRead.future;
    }
    if (key == 'settings.onboardingComplete.v1') {
      return null;
    }
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    if (_readsReleased &&
        key == 'settings.onboardingComplete.v1' &&
        !loaderWrite.isCompleted) {
      loaderWrite.complete();
    }
  }
}

Future<ProviderContainer> _loadedSettingsContainer() async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  container.read(settingsProvider);
  for (var i = 0; i < 50; i++) {
    if (container.read(settingsProvider).loaded) break;
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(container.read(settingsProvider).loaded, isTrue);
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fresh install is marked incomplete and stays in onboarding', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final container = await _loadedSettingsContainer();

    expect(container.read(settingsProvider).onboardingComplete, isFalse);
    expect(
      await const FlutterSecureStorage()
          .read(key: 'settings.onboardingComplete.v1'),
      'false',
    );
  });

  test('quitting midway through onboarding does not skip it next launch',
      () async {
    FlutterSecureStorage.setMockInitialValues({
      'settings.onboardingComplete.v1': 'false',
      'settings.baseUrl': 'http://192.168.1.50:1234/v1',
    });
    final container = await _loadedSettingsContainer();

    expect(container.read(settingsProvider).onboardingComplete, isFalse);
    expect(container.read(settingsProvider).baseUrl,
        'http://192.168.1.50:1234/v1');
  });

  test('existing install with saved settings skips onboarding and is marked',
      () async {
    FlutterSecureStorage.setMockInitialValues({
      'settings.baseUrl': 'http://192.168.1.50:1234/v1',
    });
    final container = await _loadedSettingsContainer();

    expect(container.read(settingsProvider).onboardingComplete, isTrue);
    expect(
      await const FlutterSecureStorage()
          .read(key: 'settings.onboardingComplete.v1'),
      'true',
    );
  });

  test('setOnboardingComplete persists true after finishing or skipping',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    final container = await _loadedSettingsContainer();
    await container.read(settingsProvider.notifier).setOnboardingComplete(true);

    expect(container.read(settingsProvider).onboardingComplete, isTrue);
    expect(
      await const FlutterSecureStorage()
          .read(key: 'settings.onboardingComplete.v1'),
      'true',
    );
  });

  test('completion during initial load is not overwritten by the loader',
      () async {
    final storage = _ControlledStorage();
    final controller = SettingsController(storage);
    addTearDown(controller.dispose);

    await controller.setOnboardingComplete(true);
    storage.releaseReads();
    await storage.loaderWrite.future.timeout(const Duration(seconds: 1));

    expect(controller.state.onboardingComplete, isTrue);
    expect(storage.values['settings.onboardingComplete.v1'], 'true');
  });
}
