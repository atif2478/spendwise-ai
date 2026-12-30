import 'dart:convert';

import '../core/dates.dart';
import '../core/money.dart';

typedef DbRow = Map<String, Object?>;

T _byName<T extends Enum>(List<T> values, Object? name, T fallback) =>
    values.firstWhere((e) => e.name == name, orElse: () => fallback);

enum TxType {
  expense('Expense'),
  income('Income'),
  transfer('Transfer'),
  refund('Refund');

  const TxType(this.label);
  final String label;
}

enum AccountType {
  cash('Cash', 'cash'),
  bank('Bank account', 'bank'),
  savings('Savings account', 'savings'),
  wallet('Mobile wallet', 'phone'),
  card('Credit card', 'card'),
  other('Other', 'wallet');

  const AccountType(this.label, this.icon);
  final String label;
  final String icon;
}

enum CategoryKind { expense, income }

const List<String> kPaymentMethods = [
  'Cash', 'Debit card', 'Credit card', 'Bank transfer', 'Raast', 'JazzCash', 'Easypaisa', 'Cheque', 'Other',
];

class Account {
  const Account({
    this.id = 0,
    required this.name,
    this.type = AccountType.cash,
    this.currency = kDefaultCurrency,
    this.rate = 1,
    this.openingMinor = 0,
    this.icon = 'wallet',
    this.color = 0xFF22C58B,
    this.archived = false,
    this.balanceMinor = 0,
  });

  final int id;
  final String name;
  final AccountType type;
  final String currency;

  /// Base-currency value of one unit of [currency]. Set by the user; 1 for PKR.
  final double rate;
  final int openingMinor;
  final String icon;
  final int color;
  final bool archived;

  /// Computed from the ledger on read, never stored.
  final int balanceMinor;

  int get baseBalanceMinor => (balanceMinor * rate).round();

  factory Account.fromRow(DbRow r) => Account(
        id: r['id'] as int,
        name: r['name'] as String,
        type: _byName(AccountType.values, r['type'], AccountType.other),
        currency: r['currency'] as String,
        rate: (r['rate'] as num).toDouble(),
        openingMinor: r['opening_minor'] as int,
        icon: r['icon'] as String,
        color: r['color'] as int,
        archived: r['archived'] == 1,
        balanceMinor: (r['balance'] as num?)?.toInt() ?? 0,
      );

  DbRow toRow() => {
        'name': name,
        'type': type.name,
        'currency': currency,
        'rate': rate,
        'opening_minor': openingMinor,
        'icon': icon,
        'color': color,
        'archived': archived ? 1 : 0,
      };
}

class Category {
  const Category({
    this.id = 0,
    required this.name,
    this.kind = CategoryKind.expense,
    this.parentId,
    this.icon = 'other',
    this.color = 0xFF8B98B0,
    this.archived = false,
  });

  final int id;
  final String name;
  final CategoryKind kind;
  final int? parentId;
  final String icon;
  final int color;
  final bool archived;

  factory Category.fromRow(DbRow r) => Category(
        id: r['id'] as int,
        name: r['name'] as String,
        kind: _byName(CategoryKind.values, r['kind'], CategoryKind.expense),
        parentId: r['parent_id'] as int?,
        icon: r['icon'] as String,
        color: r['color'] as int,
        archived: r['archived'] == 1,
      );

  DbRow toRow() => {
        'name': name,
        'kind': kind.name,
        'parent_id': parentId,
        'icon': icon,
        'color': color,
        'archived': archived ? 1 : 0,
      };
}

class Tx {
  const Tx({
    this.id = 0,
    required this.type,
    required this.amountMinor,
    int? baseMinor,
    this.toAmountMinor,
    required this.accountId,
    this.toAccountId,
    this.categoryId,
    this.subcategoryId,
    required this.at,
    this.description = '',
    this.notes = '',
    this.paymentMethod,
    this.tags = const [],
    this.receipt,
    this.location,
    this.recurringId,
    this.occurrence,
  }) : baseMinor = baseMinor ?? amountMinor;

  final int id;
  final TxType type;

  /// In the source account's currency.
  final int amountMinor;

  /// In the base currency, fixed when the transaction is saved.
  final int baseMinor;

  /// Transfers only: what arrives, in the destination account's currency.
  final int? toAmountMinor;
  final int accountId;
  final int? toAccountId;
  final int? categoryId;
  final int? subcategoryId;
  final DateTime at;
  final String description;
  final String notes;
  final String? paymentMethod;
  final List<String> tags;

  /// File name inside the app's private receipts folder.
  final String? receipt;
  final String? location;
  final int? recurringId;
  final int? occurrence;

  factory Tx.fromRow(DbRow r) => Tx(
        id: r['id'] as int,
        type: _byName(TxType.values, r['type'], TxType.expense),
        amountMinor: r['amount_minor'] as int,
        baseMinor: r['base_minor'] as int,
        toAmountMinor: r['to_amount_minor'] as int?,
        accountId: r['account_id'] as int,
        toAccountId: r['to_account_id'] as int?,
        categoryId: r['category_id'] as int?,
        subcategoryId: r['subcategory_id'] as int?,
        at: fromStamp(r['at'] as String),
        description: r['description'] as String,
        notes: r['notes'] as String,
        paymentMethod: r['payment_method'] as String?,
        tags: (r['tags'] as String).split(',').where((t) => t.isNotEmpty).toList(),
        receipt: r['receipt'] as String?,
        location: r['location'] as String?,
        recurringId: r['recurring_id'] as int?,
        occurrence: r['occurrence'] as int?,
      );

  DbRow toRow() => {
        'type': type.name,
        'amount_minor': amountMinor,
        'base_minor': baseMinor,
        'to_amount_minor': toAmountMinor,
        'account_id': accountId,
        'to_account_id': toAccountId,
        'category_id': categoryId,
        'subcategory_id': subcategoryId,
        'at': toStamp(at),
        'description': description,
        'notes': notes,
        'payment_method': paymentMethod,
        // Leading and trailing commas make `LIKE '%,food,%'` an exact match.
        'tags': tags.isEmpty ? '' : ',${tags.join(',')},',
        'receipt': receipt,
        'location': location,
        'recurring_id': recurringId,
        'occurrence': occurrence,
      };

  Tx copyWith({
    int? id,
    TxType? type,
    int? amountMinor,
    int? baseMinor,
    int? accountId,
    int? categoryId,
    DateTime? at,
    String? description,
    String? receipt,
    bool clearReceipt = false,
    bool clearRecurring = false,
  }) =>
      Tx(
        id: id ?? this.id,
        type: type ?? this.type,
        amountMinor: amountMinor ?? this.amountMinor,
        baseMinor: baseMinor ?? this.baseMinor,
        toAmountMinor: toAmountMinor,
        accountId: accountId ?? this.accountId,
        toAccountId: toAccountId,
        categoryId: categoryId ?? this.categoryId,
        subcategoryId: categoryId != null && categoryId != this.categoryId ? null : subcategoryId,
        at: at ?? this.at,
        description: description ?? this.description,
        notes: notes,
        paymentMethod: paymentMethod,
        tags: tags,
        receipt: clearReceipt ? null : (receipt ?? this.receipt),
        location: location,
        recurringId: clearRecurring ? null : recurringId,
        occurrence: clearRecurring ? null : occurrence,
      );
}

enum TxSort {
  newest('Newest first', 't.at DESC, t.id DESC'),
  oldest('Oldest first', 't.at ASC, t.id ASC'),
  largest('Largest amount', 't.base_minor DESC, t.at DESC'),
  smallest('Smallest amount', 't.base_minor ASC, t.at DESC');

  const TxSort(this.label, this.sql);
  final String label;
  final String sql;
}

class TxFilter {
  TxFilter({
    this.query = '',
    this.span,
    this.minMinor,
    this.maxMinor,
    this.types = const {},
    this.categoryIds = const {},
    this.accountIds = const {},
    this.methods = const {},
    this.tags = const {},
    this.recurringId,
    this.sort = TxSort.newest,
  });

  final String query;
  final Span? span;
  final int? minMinor;
  final int? maxMinor;
  final Set<TxType> types;
  final Set<int> categoryIds;
  final Set<int> accountIds;
  final Set<String> methods;
  final Set<String> tags;
  final int? recurringId;
  final TxSort sort;

  late final String _key = [
    query, span?.start, span?.end, minMinor, maxMinor, sort.name, recurringId,
    for (final Iterable<Object> set in [types.map((t) => t.name), categoryIds, accountIds, methods, tags]) ([for (final x in set) '$x']..sort()).join(','),
  ].join('|');

  @override
  bool operator ==(Object other) => other is TxFilter && other._key == _key;
  @override
  int get hashCode => _key.hashCode;

  int get activeCount =>
      (span != null ? 1 : 0) +
      (minMinor != null || maxMinor != null ? 1 : 0) +
      [types, categoryIds, accountIds, methods, tags].where((s) => s.isNotEmpty).length;

  TxFilter copyWith({String? query, TxSort? sort}) => TxFilter(
        query: query ?? this.query,
        span: span,
        minMinor: minMinor,
        maxMinor: maxMinor,
        types: types,
        categoryIds: categoryIds,
        accountIds: accountIds,
        methods: methods,
        tags: tags,
        recurringId: recurringId,
        sort: sort ?? this.sort,
      );
}

enum BudgetPeriod {
  weekly('Weekly', PeriodUnit.week),
  monthly('Monthly', PeriodUnit.month),
  yearly('Yearly', PeriodUnit.year),
  custom('Custom dates', null);

  const BudgetPeriod(this.label, this.unit);
  final String label;
  final PeriodUnit? unit;
}

class Budget {
  const Budget({
    this.id = 0,
    required this.name,
    this.categoryId,
    this.period = BudgetPeriod.monthly,
    required this.limitMinor,
    this.start,
    this.end,
    this.thresholds = const [50, 75, 90, 100],
  });

  final int id;
  final String name;

  /// Null means an overall spending limit.
  final int? categoryId;
  final BudgetPeriod period;
  final int limitMinor;

  /// Custom period only; [end] is the last included day.
  final DateTime? start;
  final DateTime? end;
  final List<int> thresholds;

  Span spanAt(DateTime now, {int weekStart = DateTime.monday, int offset = 0}) => period == BudgetPeriod.custom
      ? Span(dayOf(start ?? now), addDays(dayOf(end ?? now), 1))
      : periodSpan(period.unit!, now, weekStart: weekStart, offset: offset);

  factory Budget.fromRow(DbRow r) => Budget(
        id: r['id'] as int,
        name: r['name'] as String,
        categoryId: r['category_id'] as int?,
        period: _byName(BudgetPeriod.values, r['period'], BudgetPeriod.monthly),
        limitMinor: r['limit_minor'] as int,
        start: r['start_day'] == null ? null : DateTime.parse(r['start_day'] as String),
        end: r['end_day'] == null ? null : DateTime.parse(r['end_day'] as String),
        thresholds: (r['thresholds'] as String).split(',').where((s) => s.isNotEmpty).map(int.parse).toList(),
      );

  DbRow toRow() => {
        'name': name,
        'category_id': categoryId,
        'period': period.name,
        'limit_minor': limitMinor,
        'start_day': start == null ? null : toDay(start!),
        'end_day': end == null ? null : toDay(end!),
        'thresholds': thresholds.join(','),
      };

  Budget copyWith({int? limitMinor, String? name}) => Budget(
        id: id,
        name: name ?? this.name,
        categoryId: categoryId,
        period: period,
        limitMinor: limitMinor ?? this.limitMinor,
        start: start,
        end: end,
        thresholds: thresholds,
      );
}

enum Frequency {
  daily('Daily'),
  weekly('Weekly'),
  monthly('Monthly'),
  yearly('Yearly');

  const Frequency(this.label);
  final String label;
}

class RecurringRule {
  const RecurringRule({
    this.id = 0,
    required this.name,
    required this.type,
    required this.amountMinor,
    required this.accountId,
    this.toAccountId,
    this.categoryId,
    this.frequency = Frequency.monthly,
    this.interval = 1,
    required this.start,
    this.end,
    this.nextIndex = 0,
    this.paused = false,
    this.autoPost = true,
    this.isSubscription = false,
    this.remindDays = 1,
  });

  final int id;
  final String name;
  final TxType type;
  final int amountMinor;
  final int accountId;
  final int? toAccountId;
  final int? categoryId;
  final Frequency frequency;
  final int interval;
  final DateTime start;
  final DateTime? end;

  /// Index of the first occurrence that has not been posted or skipped.
  final int nextIndex;
  final bool paused;

  /// True: due items are recorded automatically. False: they wait for the user.
  final bool autoPost;
  final bool isSubscription;
  final int remindDays;

  /// Always computed from [start], so "the 31st" returns to the 31st after February.
  DateTime occurrenceDate(int index) {
    final n = index * interval;
    return switch (frequency) {
      Frequency.daily => addDays(start, n),
      Frequency.weekly => addDays(start, n * 7),
      Frequency.monthly => addMonths(start, n),
      Frequency.yearly => addMonths(start, n * 12),
    };
  }

  DateTime get nextDate => occurrenceDate(nextIndex);
  bool get finished => end != null && dayOf(nextDate).isAfter(end!);

  String get scheduleLabel => interval == 1
      ? frequency.label
      : 'Every $interval ${switch (frequency) {
          Frequency.daily => 'days',
          Frequency.weekly => 'weeks',
          Frequency.monthly => 'months',
          Frequency.yearly => 'years',
        }}';

  /// Average cost per month, for comparing subscriptions.
  int get monthlyMinor => (switch (frequency) {
        Frequency.daily => amountMinor * 365 / 12,
        Frequency.weekly => amountMinor * 52 / 12,
        Frequency.monthly => amountMinor.toDouble(),
        Frequency.yearly => amountMinor / 12,
      } /
          interval)
      .round();

  factory RecurringRule.fromRow(DbRow r) => RecurringRule(
        id: r['id'] as int,
        name: r['name'] as String,
        type: _byName(TxType.values, r['type'], TxType.expense),
        amountMinor: r['amount_minor'] as int,
        accountId: r['account_id'] as int,
        toAccountId: r['to_account_id'] as int?,
        categoryId: r['category_id'] as int?,
        frequency: _byName(Frequency.values, r['frequency'], Frequency.monthly),
        interval: r['every'] as int,
        start: fromStamp(r['start_at'] as String),
        end: r['end_day'] == null ? null : DateTime.parse(r['end_day'] as String),
        nextIndex: r['next_index'] as int,
        paused: r['paused'] == 1,
        autoPost: r['auto_post'] == 1,
        isSubscription: r['is_subscription'] == 1,
        remindDays: r['remind_days'] as int,
      );

  DbRow toRow() => {
        'name': name,
        'type': type.name,
        'amount_minor': amountMinor,
        'account_id': accountId,
        'to_account_id': toAccountId,
        'category_id': categoryId,
        'frequency': frequency.name,
        'every': interval,
        'start_at': toStamp(start),
        'end_day': end == null ? null : toDay(end!),
        'next_index': nextIndex,
        'paused': paused ? 1 : 0,
        'auto_post': autoPost ? 1 : 0,
        'is_subscription': isSubscription ? 1 : 0,
        'remind_days': remindDays,
      };
}

class Goal {
  const Goal({
    this.id = 0,
    required this.name,
    required this.targetMinor,
    this.targetDate,
    this.description = '',
    this.icon = 'goal',
    this.color = 0xFF22C58B,
    this.savedMinor = 0,
  });

  final int id;
  final String name;
  final int targetMinor;
  final DateTime? targetDate;
  final String description;
  final String icon;
  final int color;

  /// Sum of the goal's entries; computed on read.
  final int savedMinor;

  double get progress => targetMinor <= 0 ? 0 : (savedMinor / targetMinor).clamp(0, 1).toDouble();
  int get remainingMinor => savedMinor >= targetMinor ? 0 : targetMinor - savedMinor;

  /// What to set aside per day to finish on time; null without a future date.
  int? dailyNeeded(DateTime now) {
    if (targetDate == null || remainingMinor == 0) return null;
    final days = daysBetween(now, targetDate!) + 1;
    return days <= 0 ? null : (remainingMinor / days).ceil();
  }

  factory Goal.fromRow(DbRow r) => Goal(
        id: r['id'] as int,
        name: r['name'] as String,
        targetMinor: r['target_minor'] as int,
        targetDate: r['target_day'] == null ? null : DateTime.parse(r['target_day'] as String),
        description: r['description'] as String,
        icon: r['icon'] as String,
        color: r['color'] as int,
        savedMinor: (r['saved'] as num?)?.toInt() ?? 0,
      );

  DbRow toRow() => {
        'name': name,
        'target_minor': targetMinor,
        'target_day': targetDate == null ? null : toDay(targetDate!),
        'description': description,
        'icon': icon,
        'color': color,
      };
}

class GoalEntry {
  const GoalEntry({this.id = 0, required this.goalId, required this.amountMinor, required this.at, this.note = ''});
  final int id;
  final int goalId;
  final int amountMinor;
  final DateTime at;
  final String note;

  factory GoalEntry.fromRow(DbRow r) => GoalEntry(
        id: r['id'] as int,
        goalId: r['goal_id'] as int,
        amountMinor: r['amount_minor'] as int,
        at: fromStamp(r['at'] as String),
        note: r['note'] as String,
      );
}

class Reminder {
  const Reminder({this.id = 0, required this.title, required this.at, this.repeat = 'none', this.enabled = true});
  final int id;
  final String title;
  final DateTime at;

  /// none, daily, weekly or monthly.
  final String repeat;
  final bool enabled;

  factory Reminder.fromRow(DbRow r) => Reminder(
        id: r['id'] as int,
        title: r['title'] as String,
        at: fromStamp(r['at'] as String),
        repeat: r['repeat'] as String,
        enabled: r['enabled'] == 1,
      );
  DbRow toRow() => {'title': title, 'at': toStamp(at), 'repeat': repeat, 'enabled': enabled ? 1 : 0};
}

class Conversation {
  const Conversation({required this.id, required this.title, required this.updatedAt});
  final int id;
  final String title;
  final DateTime updatedAt;
  factory Conversation.fromRow(DbRow r) => Conversation(
      id: r['id'] as int, title: r['title'] as String, updatedAt: fromStamp(r['updated_at'] as String));
}

class ChatMessage {
  const ChatMessage({this.id = 0, required this.fromUser, required this.text, this.payload = const {}});
  final int id;
  final bool fromUser;
  final String text;

  /// Structured extras: tools used, a pending action, notices.
  final Map<String, dynamic> payload;

  factory ChatMessage.fromRow(DbRow r) => ChatMessage(
        id: r['id'] as int,
        fromUser: r['role'] == 'user',
        text: r['text'] as String,
        payload: jsonDecode(r['payload'] as String) as Map<String, dynamic>,
      );
  ChatMessage copyWith({int? id, String? text, Map<String, dynamic>? payload}) =>
      ChatMessage(id: id ?? this.id, fromUser: fromUser, text: text ?? this.text, payload: payload ?? this.payload);
}
