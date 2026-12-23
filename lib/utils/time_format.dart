import 'package:intl/intl.dart';

/// Human-friendly timestamp for conversation lists: "Just now", "5m ago",
/// "3h ago", "2d ago", then a short calendar date for older threads.
String formatRelativeTime(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final local = time.toLocal();
  final diff = current.difference(local);
  if (diff.isNegative || diff.inSeconds < 60) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  final sameYear = local.year == current.year;
  return DateFormat(sameYear ? 'MMM d' : 'MMM d, yyyy').format(local);
}

/// Compact timestamp shown on a chat message: clock time for today, with the
/// date (and year when different) prepended for older messages.
String formatMessageTime(DateTime time, {DateTime? now}) {
  final current = (now ?? DateTime.now()).toLocal();
  final local = time.toLocal();
  final sameDay = current.year == local.year &&
      current.month == local.month &&
      current.day == local.day;
  if (sameDay) return DateFormat('h:mm a').format(local);
  if (current.year == local.year) {
    return DateFormat('MMM d, h:mm a').format(local);
  }
  return DateFormat('MMM d, yyyy, h:mm a').format(local);
}
