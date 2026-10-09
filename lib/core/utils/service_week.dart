// Database service weeks use Sunday–Saturday in Asia/Seoul.
DateTime serviceWeekStartUtc(DateTime selectedDate) {
  final day = DateTime.utc(selectedDate.year, selectedDate.month, selectedDate.day);
  return day
      .subtract(Duration(days: day.weekday % 7))
      .subtract(const Duration(hours: 9));
}

DateTime? parseServiceDate(dynamic value) {
  final parsed = DateTime.tryParse(value?.toString() ?? '');
  if (parsed == null || parsed.isUtc) return parsed;
  // Date-only and timezone-less values represent Korean wall-clock time.
  return DateTime.utc(parsed.year, parsed.month, parsed.day, parsed.hour,
          parsed.minute, parsed.second, parsed.millisecond, parsed.microsecond)
      .subtract(const Duration(hours: 9));
}
