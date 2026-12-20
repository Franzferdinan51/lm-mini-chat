/// Builds the "time tool" context line injected into the system prompt so
/// the model knows the current local date and time on the user's device.
///
/// Pure function so tests can assert its formatting without depending on the
/// wall clock.
String formatTimeToolContext(DateTime now) {
  const weekdays = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  const months = <String>[
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  final local = now.toLocal();
  final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  final ampm = local.hour < 12 ? 'AM' : 'PM';
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final offsetHours = offset.inHours.abs().toString().padLeft(2, '0');
  final offsetMinutes =
      (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
  final zone = local.timeZoneName.isEmpty ? '' : ', ${local.timeZoneName}';
  return 'Current date and time (device local time): '
      '${weekdays[local.weekday - 1]}, ${months[local.month - 1]} '
      '${local.day}, ${local.year} at $hour12:$minute $ampm '
      '(UTC$sign$offsetHours:$offsetMinutes$zone). '
      'Use this when the user asks for the current date, time, day, or '
      'anything relative to now.';
}
