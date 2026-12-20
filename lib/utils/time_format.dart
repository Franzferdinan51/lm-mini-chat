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
