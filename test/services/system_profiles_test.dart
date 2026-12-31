import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/system_profiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('default DuckBot profile is clean and selected', () async {
    final controller = SystemProfilesController();
    addTearDown(controller.dispose);
    await controller.ready;
    final state = controller.state;
    expect(state.activeId, defaultDuckBotProfileId);
    expect(state.active.name, 'DuckBot');
    expect(state.active.prompt.toLowerCase(), contains('duckbot'));
    expect(state.active.prompt.toLowerCase(), contains('helpful'));
    expect(state.active.prompt, isNot(contains('Duckets')));
    expect(state.profiles, hasLength(1));
  });

  test('custom profiles can be added, edited, selected, and deleted', () async {
    final controller = SystemProfilesController();
    addTearDown(controller.dispose);
    await controller.ready;

    final added = await controller.addProfile(
      name: 'Code reviewer',
      prompt: 'Review code carefully.',
      autoApproveTools: true,
    );
    expect(controller.state.activeId, added.id);
    expect(added.autoApproveTools, isTrue);
    expect(
      controller.state.profiles.map((p) => p.name),
      contains('Code reviewer'),
    );

    await controller.updateProfile(
      added.id,
      name: 'Reviewer',
      prompt: 'Review for bugs first.',
      autoApproveTools: false,
    );
    final updated = controller.state.profiles.firstWhere(
      (p) => p.id == added.id,
    );
    expect(updated.name, 'Reviewer');
    expect(updated.prompt, 'Review for bugs first.');
    expect(updated.autoApproveTools, isFalse);

    await controller.setActive(defaultDuckBotProfileId);
    expect(controller.state.active.name, 'DuckBot');

    await controller.deleteProfile(added.id);
    expect(controller.state.profiles.any((p) => p.id == added.id), isFalse);
  });

  test('built-in DuckBot profile cannot be edited or deleted', () async {
    final controller = SystemProfilesController();
    addTearDown(controller.dispose);
    await controller.ready;
    await controller.updateProfile(
      defaultDuckBotProfileId,
      name: 'Other',
      prompt: 'Other prompt',
    );
    await controller.deleteProfile(defaultDuckBotProfileId);
    expect(controller.state.profiles, hasLength(1));
    expect(controller.state.active.name, 'DuckBot');
    expect(controller.state.active.prompt, duckBotSystemPrompt);
  });

  test('profiles and active selection survive a reload', () async {
    final first = SystemProfilesController();
    await first.ready;
    final added = await first.addProfile(
      name: 'Researcher',
      prompt: 'Cite primary sources.',
      autoApproveTools: true,
    );
    first.dispose();

    final second = SystemProfilesController();
    addTearDown(second.dispose);
    await second.ready;
    expect(second.state.activeId, added.id);
    final restored = second.state.profiles.firstWhere((p) => p.id == added.id);
    expect(restored.name, 'Researcher');
    expect(restored.prompt, 'Cite primary sources.');
    expect(restored.autoApproveTools, isTrue);
    expect(second.state.profiles.first.id, defaultDuckBotProfileId);
  });

  test('deleting the active profile falls back to DuckBot', () async {
    final controller = SystemProfilesController();
    addTearDown(controller.dispose);
    await controller.ready;
    final added = await controller.addProfile(
      name: 'Temporary',
      prompt: 'Temporary.',
    );
    await controller.deleteProfile(added.id);
    expect(controller.state.activeId, defaultDuckBotProfileId);
    expect(controller.state.active.name, 'DuckBot');
  });
}
