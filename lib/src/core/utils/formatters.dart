import 'package:intl/intl.dart';

/// Money + date/time formatting used across the app. The currency symbol is
/// supplied by `StoreSettings` (defaults to the Ghana cedi, matching the
/// backend's typical tenants).
class Formatters {
  const Formatters._();

  static String money(num amount, {String symbol = '₵', int decimals = 2}) {
    final f = NumberFormat.currency(symbol: symbol, decimalDigits: decimals);
    return f.format(amount);
  }

  /// Parse a user-entered money string into a number, tolerating the grouping
  /// commas, currency symbol, and spaces that [money] produces (e.g. a user who
  /// types or pastes `₵ 16,155.00`). Bare `double.tryParse` returns null on any
  /// of those, which otherwise rejects valid input. Returns null when the field
  /// is empty or not a valid number. App convention: comma = thousands grouping,
  /// `.` = decimal — so keep digits and `.`, drop everything else.
  static double? parseMoney(String input) {
    final cleaned = input.replaceAll(RegExp(r'[^0-9.]'), '');
    if (cleaned.isEmpty) return null;
    return double.tryParse(cleaned);
  }

  static String number(num value) => NumberFormat.decimalPattern().format(value);

  static String date(DateTime d) => DateFormat('d MMM y').format(d.toLocal());

  static String dateTime(DateTime d) =>
      DateFormat('d MMM y, h:mm a').format(d.toLocal());

  static String time(DateTime d) => DateFormat('h:mm a').format(d.toLocal());

  /// Compact relative-ish label for lists (Today / Yesterday / date).
  static String smartDate(DateTime d) {
    final now = DateTime.now();
    final local = d.toLocal();
    final today = DateTime(now.year, now.month, now.day);
    final that = DateTime(local.year, local.month, local.day);
    final diff = today.difference(that).inDays;
    if (diff == 0) return 'Today, ${time(local)}';
    if (diff == 1) return 'Yesterday, ${time(local)}';
    return dateTime(local);
  }
}
