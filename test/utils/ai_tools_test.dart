import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/utils/ai_tools.dart';

void main() {
  group('formatTimeToolContext', () {
    test('formats afternoon time with weekday, date and UTC offset', () {
      final text = formatTimeToolContext(DateTime(2026, 12, 20, 17, 5));
      expect(text, contains('Sunday, December 20, 2026 at 5:05 PM'));
      expect(text, contains('UTC'));
      expect(text, contains('Use this when the user asks'));
    });

    test('uses 12-hour clock at midnight and noon', () {
      expect(formatTimeToolContext(DateTime(2026, 1, 1, 0, 7)),
          contains('Thursday, January 1, 2026 at 12:07 AM'));
      expect(formatTimeToolContext(DateTime(2026, 1, 1, 12, 0)),
          contains('at 12:00 PM'));
    });
  });
}
