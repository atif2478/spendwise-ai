/// Money is stored everywhere as an integer number of minor units
/// (1 rupee = 100 paisa) so sums never drift the way doubles do.
library;

import 'package:intl/intl.dart';

const String kDefaultCurrency = 'PKR';

const List<String> kCurrencies = ['PKR', 'USD', 'EUR', 'GBP', 'AED', 'SAR', 'INR', 'CAD', 'AUD', 'CNY'];

final NumberFormat _whole = NumberFormat('#,##0', 'en_US');
final NumberFormat _fraction = NumberFormat('#,##0.00', 'en_US');

int toMinor(num major) => (major * 100).round();
double toMajor(int minor) => minor / 100;

/// `PKR 12,500`, `-PKR 80`, `PKR 99.50`.
String formatMoney(int minor, {String currency = kDefaultCurrency, bool symbol = true, bool plus = false}) {
  final abs = minor.abs();
  final digits = abs % 100 == 0 ? _whole.format(abs ~/ 100) : _fraction.format(abs / 100);
  final sign = minor < 0 ? '-' : (plus && minor > 0 ? '+' : '');
  return symbol ? '$sign$currency $digits' : '$sign$digits';
}

/// Short form for chart axes and tight tiles: `12.5k`, `1.2M`.
String formatCompact(int minor) {
  final v = minor / 100;
  final a = v.abs();
  String trim(double x) {
    final s = x.toStringAsFixed(x.abs() >= 100 ? 0 : 1);
    return s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
  }

  if (a >= 999950) return '${trim(v / 1000000)}M';
  if (a >= 1000) return '${trim(v / 1000)}k';
  return v.round().toString();
}

String formatPercent(double? value, {int digits = 0}) =>
    value == null ? '—' : '${value.toStringAsFixed(digits).replaceAll(RegExp(r'^-0$'), '0')}%';

/// Parses what a person types: `1,500`, `99.5`, `5k`, `2 lakh`, `Rs 300`.
/// Returns null when there is no usable positive amount.
int? parseAmount(String input) {
  final m = RegExp(r'(\d[\d,]*(?:\.\d+)?)\s*(k|thousand|hazar|lakhs?|lacs?|crores?|m|million)?\b', caseSensitive: false)
      .firstMatch(input);
  if (m == null) return null;
  final base = double.tryParse(m.group(1)!.replaceAll(',', ''));
  if (base == null) return null;
  final unit = (m.group(2) ?? '').toLowerCase();
  final factor = switch (unit) {
    'k' || 'thousand' || 'hazar' => 1000,
    'lakh' || 'lakhs' || 'lac' || 'lacs' => 100000,
    'crore' || 'crores' => 10000000,
    'm' || 'million' => 1000000,
    _ => 1,
  };
  final minor = toMinor(base * factor);
  // Guard against typos that would overflow every report.
  return minor <= 0 || minor > 100000000000000 ? null : minor;
}
