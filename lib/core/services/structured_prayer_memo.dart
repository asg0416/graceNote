/// Parses only explicit `full name: prayer` blocks without sending data out.
/// Null means the entire memo needs review/AI; never return partial matches.
Map<String, String>? parseStructuredPrayerMemo(
    String memo, List<String> memberNames) {
  if (memberNames.toSet().length != memberNames.length) return null;
  final names = memberNames.where((name) => name.trim().isNotEmpty).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  if (names.isEmpty) return null;
  final header = RegExp(r'^\s*(?:[-*•]\s*)?(' +
      names.map(RegExp.escape).join('|') +
      r')\s*[:：—–]\s*(.*)$');
  final blocks = <String, List<String>>{};
  String? current;
  for (final line in memo.split(RegExp(r'\r?\n'))) {
    if (line.trim().isEmpty) continue;
    final match = header.firstMatch(line);
    if (match != null) {
      current = match.group(1)!;
      blocks.putIfAbsent(current, () => []).add(match.group(2)!.trim());
    } else {
      // Only visibly indented/bulleted continuations have an explicit owner.
      if (current == null ||
          !RegExp(r'^(?:\s+\S|\s*[-*•]\s+\S)').hasMatch(line) ||
          RegExp(r'[:：—–]').hasMatch(line)) return null;
      blocks[current]!.add(line.trim());
    }
  }
  final result = blocks.map((name, lines) =>
      MapEntry(name, lines.where((line) => line.isNotEmpty).join('\n').trim()));
  if (result.isEmpty || result.values.any((value) => value.isEmpty))
    return null;
  return result;
}
