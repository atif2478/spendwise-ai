import '../core/dates.dart';
import '../data/database.dart';
import '../data/repositories.dart';
import '../domain/models.dart';

/// A future or waiting occurrence. It is not a transaction until it is posted.
class ScheduledItem {
  const ScheduledItem(this.rule, this.index, this.date);
  final RecurringRule rule;
  final int index;
  final DateTime date;
}

class RecurringService {
  RecurringService(this._db, this._rules);
  final AppDatabase _db;
  final RecurringRepository _rules;

  static Tx _tx(RecurringRule r, int index) => Tx(
        type: r.type,
        amountMinor: r.amountMinor,
        accountId: r.accountId,
        toAccountId: r.toAccountId,
        categoryId: r.categoryId,
        at: r.occurrenceDate(index),
        description: r.name,
        recurringId: r.id,
        occurrence: index,
      );

  /// Posts every automatic occurrence that has come due. Safe to call as often
  /// as you like: the pointer and the unique index both block duplicates.
  Future<int> postDue(DateTime now) async {
    var posted = 0;
    for (final r in await _rules.all()) {
      if (r.paused || !r.autoPost || r.finished || r.nextDate.isAfter(now)) continue;
      await _db.write((tx) async {
        var i = r.nextIndex;
        // 1000 bounds a rule whose start date was typed years in the past.
        for (var guard = 0; guard < 1000; guard++, i++) {
          final due = r.occurrenceDate(i);
          if (due.isAfter(now) || (r.end != null && dayOf(due).isAfter(r.end!))) break;
          final id = await TransactionRepository.saveIn(tx, _tx(r, i), ignoreConflict: true);
          if (id > 0) posted++;
        }
        await tx.updateRow('recurring', r.id, {'next_index': i});
      });
    }
    return posted;
  }

  /// Records a waiting item. It is dated today when [paidAt] is given.
  Future<int> confirm(ScheduledItem item, {DateTime? paidAt}) => _db.write((tx) async {
        final base = _tx(item.rule, item.index);
        final id = await TransactionRepository.saveIn(tx, paidAt == null ? base : base.copyWith(at: paidAt),
            ignoreConflict: true);
        await tx.update(
            'UPDATE recurring SET next_index = ? WHERE id = ? AND next_index = ?',
            [item.index + 1, item.rule.id, item.index]);
        return id;
      });

  Future<void> skip(ScheduledItem item) => _db.write((tx) => tx.update(
      'UPDATE recurring SET next_index = ? WHERE id = ? AND next_index = ?',
      [item.index + 1, item.rule.id, item.index]));

  /// Occurrences still to come before [until]. Overdue manual items are included.
  Future<List<ScheduledItem>> upcoming(DateTime now, DateTime until) async {
    final out = <ScheduledItem>[];
    for (final r in await _rules.all()) {
      if (r.paused) continue;
      for (var i = r.nextIndex; i < r.nextIndex + 400; i++) {
        final d = r.occurrenceDate(i);
        if (!d.isBefore(until) || (r.end != null && dayOf(d).isAfter(r.end!))) break;
        out.add(ScheduledItem(r, i, d));
      }
    }
    out.sort((a, b) => a.date.compareTo(b.date));
    return out;
  }
}
