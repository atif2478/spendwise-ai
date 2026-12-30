import 'dart:convert';

import 'package:spendwise_ai/core/dates.dart';
import 'package:spendwise_ai/core/money.dart';
import 'package:spendwise_ai/data/database.dart';
import 'package:spendwise_ai/data/repositories.dart';
import 'package:spendwise_ai/domain/models.dart';
import 'package:spendwise_ai/services/backup_service.dart';
import 'package:spendwise_ai/services/budget_service.dart';
import 'package:test/test.dart';

import 'support/test_app.dart';

void main() {
  late TestApp app;
  setUp(() async => app = await TestApp.create());
  tearDown(() => app.s.db.close());
  final march = periodSpan(PeriodUnit.month, DateTime(2026, 3, 19));

  group('money and dates', () {
    test('formats and parses amounts', () {
      expect(formatMoney(1250000), 'PKR 12,500');
      expect(formatMoney(-9950), '-PKR 99.50');
      expect(parseAmount('Rs 1,500'), 150000);
      expect(parseAmount('5k'), 500000);
      expect(parseAmount('2 lakh'), 20000000);
      expect(parseAmount('99.99'), 9999);
      expect(parseAmount('nothing'), isNull);
      expect(parseAmount('0'), isNull);
    });
    test('month arithmetic clips to the end of short months', () {
      expect(addMonths(DateTime(2026, 1, 31), 1), DateTime(2026, 2, 28));
      expect(addMonths(DateTime(2028, 1, 31), 1), DateTime(2028, 2, 29));
      expect(addMonths(DateTime(2026, 11, 15), 3), DateTime(2027, 2, 15));
    });
    test('periods cross year boundaries', () {
      expect(periodSpan(PeriodUnit.month, DateTime(2026, 1, 5), offset: -1).start, DateTime(2025, 12));
      expect(periodSpan(PeriodUnit.quarter, DateTime(2026, 2, 5), offset: -1).start, DateTime(2025, 10));
      expect(periodSpan(PeriodUnit.week, DateTime(2026, 1, 1)).start, DateTime(2025, 12, 29));
    });
  });

  group('calculations', () {
    test('net income, savings rate and daily average', () async {
      await app.add('+Salary', 100000, DateTime(2026, 3, 1), type: TxType.income, account: app.bank);
      await app.add('Rent', 38000, DateTime(2026, 3, 2));
      final s = await app.s.analytics.summary(march);
      expect(s.netMinor, 6200000);
      expect(s.savingsRate, 62);
      expect(s.dailyAverage(app.now), 3800000 ~/ 19);
      expect(s.dailyAverage(DateTime(2026, 5)), (3800000 / 31).round());
    });
    test('zero income gives no savings rate instead of dividing by zero', () async {
      await app.add('Rent', 100, app.now);
      expect((await app.s.analytics.summary(march)).savingsRate, isNull);
    });
    test('transfers move money without touching income or expenses', () async {
      await app.add('+Salary', 1000, app.now, type: TxType.income);
      await app.add('', 400, app.now, type: TxType.transfer, to: app.bank);
      final s = await app.s.analytics.summary(march);
      expect((s.incomeMinor, s.expenseMinor), (100000, 0));
      final a = await app.s.accounts.all();
      expect((a[0].balanceMinor, a[1].balanceMinor), (60000, 40000));
      expect(await app.s.totalBalance(), 100000);
    });
    test('refunds reduce spending in their category and are not income', () async {
      await app.add('Shopping', 5000, app.now);
      await app.add('Shopping', 2000, app.now, type: TxType.refund);
      final s = await app.s.analytics.summary(march);
      expect((s.incomeMinor, s.expenseMinor), (0, 300000));
      expect(await app.s.analytics.spent(march, categoryId: app.cats['Shopping']), 300000);
      expect(await app.s.totalBalance(), -300000);
    });
    test('the last minute of a month stays in that month', () async {
      await app.add('Rent', 10, DateTime(2026, 3, 31, 23, 59));
      await app.add('Rent', 10, DateTime(2026, 4, 1));
      expect((await app.s.analytics.summary(march)).expenseMinor, 1000);
    });
    test('foreign accounts convert to PKR', () async {
      final usd = await app.s.accounts.save(const Account(name: 'Dollar', currency: 'USD', rate: 280));
      await app.add('Travel', 10, app.now, account: usd);
      expect((await app.s.analytics.summary(march)).expenseMinor, 280000);
      await app.add('', 28000, app.now, type: TxType.transfer, to: usd);
      final a = (await app.s.accounts.all()).last;
      expect(a.balanceMinor, 9000); // -10 spent, +100 received
    });
    test('deleting and undoing restores every figure', () async {
      final id = await app.add('Rent', 500, app.now);
      final rows = await app.s.transactions.delete([id]);
      expect((await app.s.analytics.summary(march)).expenseMinor, 0);
      await app.s.transactions.restore(rows);
      await app.s.transactions.restore(rows);
      expect((await app.s.analytics.summary(march)).expenseMinor, 50000);
    });
    test('trend buckets add up to the totals', () async {
      await app.add('Rent', 100, DateTime(2026, 1, 15));
      await app.add('Rent', 200, DateTime(2026, 3, 15));
      final t = await app.s.analytics.trend(PeriodUnit.month, 3, app.now);
      expect(t.map((p) => p.expenseMinor), [10000, 0, 20000]);
    });
  });

  group('transactions', () {
    test('rejects bad input', () async {
      expect(app.add('Rent', 0, app.now), throwsA(isA<ValidationException>()));
      expect(app.add('', 5, app.now, type: TxType.transfer, to: app.cash), throwsA(isA<ValidationException>()));
    });
    test('search and filters', () async {
      await app.add('Food & Dining', 500, app.now, text: 'Lunch at Kolachi');
      await app.add('Fuel', 2000, app.now, text: '100% petrol');
      Future<int> n(TxFilter f) async => (await app.s.transactions.find(f)).length;
      expect(await n(TxFilter(query: 'lunch kola')), 1);
      expect(await n(TxFilter(query: '100%')), 1);
      expect(await n(TxFilter(query: "'; DROP TABLE accounts; --")), 0);
      expect(await n(TxFilter(query: 'fuel')), 1);
      expect(await n(TxFilter(minMinor: 100000)), 1);
      expect(await n(TxFilter(categoryIds: {app.cats['Fuel']!})), 1);
      expect(await n(TxFilter(types: {TxType.income})), 0);
    });
    test('deleting a used category keeps history', () async {
      await app.add('Fuel', 10, app.now);
      await app.s.categories.delete(app.cats['Fuel']!);
      await app.s.categories.delete(app.cats['Rent']!);
      final all = await app.s.categories.all(includeArchived: true);
      expect(all.singleWhere((c) => c.name == 'Fuel').archived, isTrue);
      expect(all.where((c) => c.name == 'Rent'), isEmpty);
    });
  });

  group('budgets', () {
    Future<BudgetStatus> status() async => (await app.s.budgetStatus.statuses(app.now)).first;
    setUp(() => app.s.budgets.save(Budget(name: 'Food', categoryId: app.cats['Food & Dining'], limitMinor: 1000000)));

    test('remaining, daily allowance and days left', () async {
      await app.add('Food & Dining', 3500, app.now);
      final b = await status();
      expect(b.remainingMinor, 650000);
      expect(b.daysLeft, 13); // 19 to 31 March, today included
      expect(b.perDayMinor, 50000);
      expect(b.level, BudgetLevel.onTrack);
    });
    test('each alert fires once, and re-arms after a refund', () async {
      Future<List<int>> fired() async =>
          [for (final a in await app.s.budgetStatus.collectAlerts(app.now)) a.threshold];
      await app.add('Food & Dining', 5000, app.now);
      expect(await fired(), [50]);
      expect(await fired(), isEmpty);
      await app.add('Food & Dining', 5500, app.now);
      expect(await fired(), [100]);
      expect((await status()).level, BudgetLevel.exceeded);
      await app.add('Food & Dining', 2000, app.now, type: TxType.refund);
      expect(await fired(), isEmpty);
      await app.add('Food & Dining', 1000, app.now);
      expect(await fired(), [90]);
    });
    test('custom periods include their last day', () async {
      final b = Budget(name: 'Eid', period: BudgetPeriod.custom, limitMinor: 100, start: DateTime(2026, 3, 1), end: DateTime(2026, 3, 19));
      expect(b.spanAt(app.now).contains(app.now), isTrue);
      expect(b.spanAt(app.now).contains(DateTime(2026, 3, 20)), isFalse);
    });
  });

  group('recurring', () {
    RecurringRule rule({DateTime? start, bool auto = true, DateTime? end}) => RecurringRule(
        name: 'Rent', type: TxType.expense, amountMinor: 100, accountId: app.cash, categoryId: app.cats['Rent'],
        start: start ?? DateTime(2026, 1, 31, 9), autoPost: auto, end: end);

    test('posts each due date once, even when run again', () async {
      await app.s.recurringRules.save(rule());
      expect(await app.s.recurring.postDue(app.now), 2);
      expect(await app.s.recurring.postDue(app.now), 0);
      final t = await app.s.transactions.find(TxFilter(sort: TxSort.oldest));
      expect(t.map((x) => toDay(x.at)), ['2026-01-31', '2026-02-28']);
      expect(rule().occurrenceDate(2), DateTime(2026, 3, 31, 9)); // back to the 31st
    });
    test('a lost pointer still cannot create duplicates', () async {
      final id = await app.s.recurringRules.save(rule());
      await app.s.recurring.postDue(app.now);
      await app.s.db.write((tx) => tx.update('UPDATE recurring SET next_index = 0 WHERE id = ?', [id]));
      expect(await app.s.recurring.postDue(app.now), 0);
      expect((await app.s.transactions.totals(TxFilter())).count, 2);
    });
    test('manual items wait, and can be paid or skipped', () async {
      await app.s.recurringRules.save(rule(auto: false));
      expect(await app.s.recurring.postDue(app.now), 0);
      final due = await app.s.recurring.upcoming(app.now, app.now);
      expect(due.length, 2);
      await app.s.recurring.confirm(due[0], paidAt: app.now);
      await app.s.recurring.confirm(due[0], paidAt: app.now);
      await app.s.recurring.skip(due[1]);
      expect((await app.s.transactions.totals(TxFilter())).count, 1);
      expect(await app.s.recurring.upcoming(app.now, app.now), isEmpty);
    });
    test('changing the timing keeps history and starts a fresh count', () async {
      final id = await app.s.recurringRules.save(rule());
      await app.s.recurring.postDue(app.now);
      final r = (await app.s.recurringRules.all()).single;
      await app.s.recurringRules.reschedule(RecurringRule.fromRow({
        ...r.toRow(), 'id': r.id, 'frequency': 'weekly', 'start_at': '2026-03-16T09:00', 'next_index': 0,
      }));
      expect(await app.s.recurring.postDue(app.now), 1);
      expect(await app.s.recurring.postDue(app.now), 0);
      expect((await app.s.transactions.totals(TxFilter(recurringId: id))).count, 3);
    });
    test('stops at the end date and skips the time spent paused', () async {
      await app.s.recurringRules.save(rule(end: DateTime(2026, 2, 1)));
      expect(await app.s.recurring.postDue(app.now), 1);
      final id = await app.s.recurringRules.save(rule());
      var r = (await app.s.recurringRules.all()).singleWhere((r) => r.id == id);
      await app.s.recurringRules.setPaused(r, true, app.now);
      expect(await app.s.recurring.postDue(app.now), 0);
      await app.s.recurringRules.setPaused(r, false, app.now);
      r = (await app.s.recurringRules.all()).singleWhere((r) => r.id == id);
      expect(toDay(r.nextDate), '2026-03-31');
    });
  });

  test('goal money is an allocation, never an expense', () async {
    await app.add('+Salary', 1000, app.now, type: TxType.income);
    final id = await app.s.goals.save(Goal(name: 'Laptop', targetMinor: 100000, targetDate: DateTime(2026, 3, 28)), initialMinor: 20000, now: app.now);
    await app.s.goals.move(id, 30000, app.now);
    final g = (await app.s.goals.all()).single;
    expect(g.savedMinor, 50000);
    expect(g.dailyNeeded(app.now), 5000);
    expect((await app.s.analytics.summary(march)).expenseMinor, 0);
    expect(await app.s.totalBalance(), 100000);
    expect(app.s.goals.move(id, -60000, app.now), throwsA(isA<ValidationException>()));
  });

  group('intelligence', () {
    test('forecast adds everyday pace and scheduled payments', () async {
      for (var d = 1; d <= 19; d++) {
        await app.add('Food & Dining', 1000, DateTime(2026, 3, d));
      }
      await app.s.recurringRules.save(RecurringRule(
          name: 'Internet', type: TxType.expense, amountMinor: 300000, accountId: app.cash,
          categoryId: app.cats['Bills & Utilities'], start: DateTime(2026, 3, 25)));
      final f = await app.s.insights.forecast(app.now, 10000000);
      expect(f.projectedExpenseMinor, 1900000 + 12 * 100000 + 300000);
      expect(f.projectedBalanceMinor, 10000000 - 12 * 100000 - 300000);
      expect(f.confidence, 'low');
    });
    test('flags outliers, duplicates and category jumps', () async {
      for (var d = 1; d <= 10; d++) {
        await app.add('Food & Dining', 500 + d, DateTime(2026, 2, d));
        await app.add('Food & Dining', 800 + d, DateTime(2026, 3, d));
      }
      await app.add('Food & Dining', 9000, DateTime(2026, 3, 18), text: 'Wedding');
      await app.add('Fuel', 700, app.now);
      await app.add('Fuel', 700, app.now);
      final cats = {for (final c in await app.s.categories.all()) c.id: c};
      final ids = (await app.s.insights.insights(app.now, 0, cats)).map((i) => i.id.split('-').first).toSet();
      expect(ids, containsAll(['unusual', 'dup', 'cat']));
    });
    test('an empty ledger produces no insights and no score', () async {
      expect(await app.s.insights.insights(app.now, 0, const {}), isEmpty);
      expect((await app.s.insights.health(app.now, 0)).hasData, isFalse);
    });
  });

  test('updating from version 1 adds new categories and keeps data', () async {
    final db = await TestDatabase.open();
    await AppDatabase.open(db);
    await db.execute("DELETE FROM categories WHERE name IN ('Committee', 'Debt & Loans')");
    await db.execute("UPDATE categories SET color = 7 WHERE name = 'Pocket Money'");
    await db.execute('PRAGMA user_version = 1');
    await migrate(db);
    await migrate(db);
    Future<int> n(String w) => db.scalar('SELECT COUNT(*) FROM categories WHERE $w');
    expect(await n("name = 'Committee'"), 1);
    expect(await n("name = 'Pocket Money' AND color = 7"), 1);
    await db.close();
  });

  group('backup', () {
    test('round trip restores everything', () async {
      await app.add('Rent', 500, app.now, text: 'سلام, "quoted"');
      await app.s.goals.save(const Goal(name: 'Laptop', targetMinor: 100), initialMinor: 40, now: app.now);
      final b = BackupService(app.s.db);
      final json = await b.export(app.now, receiptsBase64: {'a.webp': 'AAAA', '../evil.sh': 'AAAA'});
      expect(b.inspect(json).transactions, 1);
      await b.reset();
      expect((await app.s.transactions.totals(TxFilter())).count, 0);
      expect((await app.s.categories.all()).length, greaterThan(20));
      final receipts = await b.restore(json);
      expect(receipts.keys, ['a.webp']);
      expect((await app.s.transactions.find(TxFilter())).single.description, 'سلام, "quoted"');
      expect((await app.s.goals.all()).single.savedMinor, 40);
    });
    test('a damaged file changes nothing', () async {
      await app.add('Rent', 500, app.now);
      final b = BackupService(app.s.db);
      final data = jsonDecode(await b.export(app.now)) as Map<String, dynamic>;
      ((data['tables'] as Map)['transactions'] as List).first['account_id'] = 999;
      await expectLater(b.restore(jsonEncode(data)), throwsA(isA<ValidationException>()));
      await expectLater(b.restore('hello'), throwsA(isA<ValidationException>()));
      expect((await app.s.transactions.totals(TxFilter())).count, 1);
    });
    test('CSV escapes text and blocks spreadsheet formulas', () {
      final csv = BackupService.csv(
          [Tx(type: TxType.expense, amountMinor: 100, accountId: 1, at: app.now, description: '=HYPERLINK("x")', notes: 'a,b')], {}, {});
      expect(csv, contains('"\'=HYPERLINK(""x"")"'));
      expect(csv, contains('"a,b"'));
    });
  });
}
