/// Checks that figures in an answer really came from the user's records.
///
/// The model is told to quote tool results only. This verifies it: any amount
/// or percentage that appears in neither the tool results nor the conversation
/// is reported, and the UI marks the answer as containing unverified figures.
List<String> unverifiedFigures(String answer, Iterable<Object?> sources) {
  final known = <double>{};
  void collect(Object? v) {
    if (v is num) {
      known.add(v.abs().toDouble());
    } else if (v is String) {
      known.addAll(_numbers(v).map((n) => n.$2));
    } else if (v is Map) {
      v.values.forEach(collect);
    } else if (v is Iterable) {
      v.forEach(collect);
    }
  }

  sources.forEach(collect);
  final out = <String>[];
  for (final (text, value, isPercent) in _numbers(answer)) {
    // Small whole numbers are list positions, days and counts.
    if (!isPercent && value < 100 && value % 1 == 0) continue;
    if (!isPercent && value >= 1990 && value <= 2100 && !text.contains(',') && value % 1 == 0) continue; // years
    final slack = isPercent ? 1.0 : (value * 0.005).clamp(1, double.infinity);
    if (!known.any((k) => (k - value).abs() <= slack)) out.add(text);
  }
  return out.toSet().toList();
}

Iterable<(String, double, bool)> _numbers(String s) sync* {
  for (final m in RegExp(r'(\d+(?:,\d{2,3})*(?:\.\d+)?)\s*(k\b|lakh\b|million\b|%)?', caseSensitive: false).allMatches(s)) {
    final n = double.tryParse(m[1]!.replaceAll(',', ''));
    if (n == null) continue;
    final unit = (m[2] ?? '').toLowerCase();
    yield (
      m[0]!.trim(),
      n * switch (unit) { 'k' => 1000, 'lakh' => 100000, 'million' => 1000000, _ => 1 },
      unit == '%',
    );
  }
}
