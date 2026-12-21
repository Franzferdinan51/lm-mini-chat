import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/services/document_service.dart';

void main() {
  group('DocumentService', () {
    test('picker filter supports iOS, Android, and desktop', () {
      const group = DocumentService.documentTypeGroup;
      expect(group.label, 'Documents');
      expect(group.extensions, containsAll(['pdf', 'docx', 'txt', 'md']));
      expect(group.mimeTypes, contains('application/pdf'));
      expect(
        group.mimeTypes,
        contains(
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        ),
      );
      // file_selector_ios throws when extensions are provided without UTIs.
      expect(group.uniformTypeIdentifiers, isNotNull);
      expect(group.uniformTypeIdentifiers, isNotEmpty);
      expect(group.uniformTypeIdentifiers, contains('com.adobe.pdf'));
      expect(
        group.uniformTypeIdentifiers,
        contains('org.openxmlformats.wordprocessingml.document'),
      );
      expect(group.uniformTypeIdentifiers, contains('public.plain-text'));
    });
  });
}
