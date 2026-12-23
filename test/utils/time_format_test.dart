import 'package:flutter_test/flutter_test.dart';
import 'package:lm_mini_chat/utils/time_format.dart';

void main() {
  final now = DateTime(2026, 12, 20, 12, 0, 0);

  test('under a minute is "Just now"', () {
    expect(
        formatRelativeTime(now.subtract(const Duration(seconds: 5)), now: now),
        'Just now');
  });

  test('future timestamps are clamped to "Just now"', () {
    expect(formatRelativeTime(now.add(const Duration(minutes: 5)), now: now),
        'Just now');
  });

  test('minutes, hours and days are abbreviated', () {
    expect(
        formatRelativeTime(now.subtract(const Duration(minutes: 5)), now: now),
        '5m ago');
    expect(formatRelativeTime(now.subtract(const Duration(hours: 3)), now: now),
        '3h ago');
    expect(formatRelativeTime(now.subtract(const Duration(days: 2)), now: now),
        '2d ago');
  });

  test('older timestamps show a calendar date', () {
    final sameYear = DateTime(2026, 3, 4, 9, 0);
    expect(formatRelativeTime(sameYear, now: now), 'Mar 4');
    final lastYear = DateTime(2025, 3, 4, 9, 0);
    expect(formatRelativeTime(lastYear, now: now), 'Mar 4, 2025');
  });

  test('message timestamps show clock today and a date when older', () {
    expect(formatMessageTime(DateTime(2026, 12, 20, 9, 5), now: now),
        '9:05 AM');
    expect(formatMessageTime(DateTime(2026, 3, 4, 14, 7), now: now),
        'Mar 4, 2:07 PM');
    expect(formatMessageTime(DateTime(2025, 3, 4, 14, 7), now: now),
        'Mar 4, 2025, 2:07 PM');
  });
}
