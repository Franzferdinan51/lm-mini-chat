import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/prompt_library.dart';

void main() {
  test('default prompt templates include the bundled categories', () {
    expect(defaultPromptTemplates, isNotEmpty);
    expect(
      defaultPromptTemplates.map((p) => p.category).toSet(),
      containsAll(<String>['Coding', 'Research', 'Garden']),
    );
    expect(
      defaultPromptTemplates.map((p) => p.id).toSet().length,
      defaultPromptTemplates.length,
    );
  });

  test('PromptTemplate JSON round-trips and rejects malformed entries', () {
    const template = PromptTemplate(
      id: 'id',
      title: 'Title',
      body: 'Body',
      category: 'Coding',
    );
    final parsed = PromptTemplate.fromJson(template.toJson());
    expect(parsed, isNotNull);
    expect(parsed!.id, 'id');
    expect(parsed.title, 'Title');
    expect(parsed.body, 'Body');
    expect(parsed.category, 'Coding');

    expect(PromptTemplate.fromJson(null), isNull);
    expect(PromptTemplate.fromJson('nope'), isNull);
    expect(
      PromptTemplate.fromJson({'id': 'x', 'title': 'missing body'}),
      isNull,
    );
    expect(
      PromptTemplate.fromJson({'id': 'x', 'title': 't', 'body': 'b'})!.category,
      'General',
    );
  });

  test('an intentionally emptied saved prompt library stays empty', () async {
    FlutterSecureStorage.setMockInitialValues({
      'prompt.library.v1': '[]',
    });
    final controller = PromptLibraryController();
    addTearDown(controller.dispose);
    await pumpEventQueue();
    expect(controller.state, isEmpty);
  });
}
