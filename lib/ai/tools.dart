import '../core/dates.dart';
import '../core/money.dart';
import '../data/database.dart';
import '../data/repositories.dart';
import '../domain/models.dart';
import '../services/analytics_service.dart';
import '../services/budget_service.dart';
import '../services/insight_service.dart';
import '../services/recurring_service.dart';
import 'ai_provider.dart';

/// Everything the assistant's tools may touch. There is no way to reach SQL.
class FinanceServices {
  FinanceServices(this.db)
      : accounts = AccountRepository(db),
        categories = CategoryRepository(db),
        transactions = TransactionRepository(db),
        budgets = BudgetRepository(db),
        recurringRules = RecurringRepository(db),
        goals = GoalRepository(db),
        reminders = ReminderRepository(db),
        chat = ChatRepository(db),
        settings = SettingsRepository(db),
        analytics = AnalyticsService(db) {
    budgetStatus = BudgetService(db, budgets, analytics);
    recurring = RecurringService(db, recurringRules);
    insights = InsightService(db, analytics, budgetStatus, recurring);
  }

  final AppDatabase db;
  final AccountRepository accounts;
  final CategoryRepository categories;
  final TransactionRepository transactions;
  final BudgetRepository budgets;
  final RecurringRepository recurringRules;
  final GoalRepository goals;
  final ReminderRepository reminders;
  final ChatRepository chat;
  final SettingsRepository settings;
  final AnalyticsService analytics;
  late final BudgetService budgetStatus;
  late final RecurringService recurring;
  late final InsightService insights;

  Future<int> totalBalance() async =>
      (await accounts.all()).fold<int>(0, (a, x) => a + x.baseBalanceMinor);
}

/// Wrong or incomplete arguments. The message goes back to the model, which
/// then corrects itself or asks the user.
class ToolInputException implements Exception {
  const ToolInputException(this.message);
  final String message;
}

/// A change waiting for the user's approval. Stored with the chat message as
/// plain JSON, so it survives an app restart.
class PendingAction {
  PendingAction(this.json);
  final Map<String, dynamic> json;

  factory PendingAction.propose(String tool, String title, List<(String, String)> fields, Map<String, dynamic> data,
          {String? warning, String confirmLabel = 'Confirm', bool destructive = false}) =>
      PendingAction({
        'tool': tool,
        'title': title,
        'fields': [
          for (final (k, v) in fields) [k, v]
        ],
        'data': data,
        'warning': ?warning,
        'confirm': confirmLabel,
        'destructive': destructive,
        'status': 'pending',
      });

  String get tool => json['tool'] as String;
  String get title => json['title'] as String;
  List<(String, String)> get fields =>
      [for (final f in json['fields'] as List) ((f as List)[0] as String, f[1] as String)];
  Map<String, dynamic> get data => (json['data'] as Map).cast<String, dynamic>();

  /// The separate transactions of a batch; empty for every other action.
  List<Map<String, dynamic>> get items =>
      [for (final x in data['items'] as List? ?? const []) (x as Map).cast<String, dynamic>()];
  String? get warning => json['warning'] as String?;
  String get confirmLabel => json['confirm'] as String;
  bool get destructive => json['destructive'] == true;

  /// pending, done, cancelled or undone.
  String get status => json['status'] as String;
  Map<String, dynamic>? get undo => (json['undo'] as Map?)?.cast<String, dynamic>();
  PendingAction withStatus(String s, {Map<String, dynamic>? undo}) =>
      PendingAction({...json, 'status': s, 'undo': undo});
}

/// Reading tools return [data]; changing tools return an [action] to approve.
class ToolOutcome {
  const ToolOutcome.data(this.data) : action = null;
  const ToolOutcome.propose(PendingAction this.action) : data = const {'status': 'waiting_for_user_confirmation'};
  final Map<String, dynamic> data;
  final PendingAction? action;
}

const kPeriods = [
  'today', 'yesterday', 'this_week', 'last_week', 'this_month', 'last_month',
  'this_quarter', 'this_year', 'last_year', 'last_30_days', 'last_90_days', 'custom',
];

Map<String, dynamic> _obj(Map<String, dynamic> props, [List<String> required = const []]) =>
    {'type': 'object', 'properties': props, if (required.isNotEmpty) 'required': required};
Map<String, dynamic> _str(String d, [List<String>? values]) =>
    {'type': 'string', 'description': d, 'enum': ?values};
Map<String, dynamic> _num(String d) => {'type': 'number', 'description': d};
Map<String, dynamic> _bool(String d) => {'type': 'boolean', 'description': d};
Map<String, dynamic> _int(String d) => {'type': 'integer', 'description': d};

final Map<String, dynamic> _period = {
  'period': _str('Time period. Use custom with start_date and end_date for anything else.', kPeriods),
  'start_date': _str('YYYY-MM-DD, custom only'),
  'end_date': _str('YYYY-MM-DD, last included day, custom only'),
};
final Map<String, dynamic> _txFields = {
  'type': _str('Kind of transaction', ['expense', 'income', 'transfer', 'refund']),
  'amount': _num('Amount in the account currency, e.g. 500'),
  'category': _str('Existing category or subcategory name. Not used for transfers.'),
  'account': _str('Account money leaves, or arrives in for income. Omit if the user did not say.'),
  'to_account': _str('Destination account, transfers only'),
  'date': _str('YYYY-MM-DD; omit for today'),
  'description': _str('Short description in the user\'s words'),
};
final Map<String, dynamic> _newCategory = {
  'new_category': _bool('True to create "category" because no existing one fits. Use a short, general name.'),
};

class ToolRegistry {
  ToolRegistry(this._s, this._now, {this.weekStart = DateTime.monday, this.defaultAccountId, this.shareDescriptions = true});

  final FinanceServices _s;
  final DateTime Function() _now;
  final int weekStart;
  final int? defaultAccountId;

  /// When false, descriptions are left out of anything sent to an online model.
  final bool shareDescriptions;

  static final List<ToolSpec> specs = [
    ToolSpec('get_total_balance', 'Total balance and each account\'s balance.', _obj({})),
    ToolSpec('get_monthly_income', 'Income for a period (defaults to this month).', _obj(_period)),
    ToolSpec('get_monthly_expenses', 'Net expenses, daily average and net savings for a period.', _obj(_period)),
    ToolSpec('get_category_spending',
        'Spending by category for a period. Give category for a single one, omit it for the full ranking.',
        _obj({..._period, 'category': _str('Category name')})),
    ToolSpec('get_transaction_history', 'Recent or largest transactions.',
        _obj({..._period, 'type': _str('Only this type', ['expense', 'income', 'transfer', 'refund']), 'sort': _str('Order', ['newest', 'largest']), 'limit': _int('1 to 20')})),
    ToolSpec('search_transactions', 'Search descriptions, notes, categories, tags and accounts. Returns ids for updates and deletions.',
        _obj({'query': _str('Words to look for'), ..._period, 'min_amount': _num('Lowest amount'), 'max_amount': _num('Highest amount'), 'limit': _int('1 to 20')})),
    ToolSpec('compare_financial_periods', 'Compares income, expenses and savings, or one category, between two periods.',
        _obj({'period': _str('Current period', kPeriods), 'compare_to': _str('Earlier period', kPeriods), 'category': _str('Only this category')}, ['period', 'compare_to'])),
    ToolSpec('calculate_savings_rate', 'Income, expenses, net savings and savings rate for a period.', _obj(_period)),
    ToolSpec('get_budget_status', 'Every budget with limit, spent, remaining and days left.', _obj({'category': _str('Only this category')})),
    ToolSpec('check_affordability', 'Whether spending an amount today keeps every matching budget and the balance safe.',
        _obj({'amount': _num('Amount in PKR'), 'category': _str('Category, if known')}, ['amount'])),
    ToolSpec('get_savings_goals', 'Savings goals with progress and the daily and monthly amount needed.', _obj({'name': _str('Only this goal')})),
    ToolSpec('get_recurring_transactions', 'Recurring payments, subscriptions and the next due dates.', _obj({})),
    ToolSpec('get_spending_forecast', 'Statistical estimate of how this month will end. Always call it an estimate.', _obj({})),
    ToolSpec('get_financial_insights', 'Automatic findings: trends, unusual spending, duplicates, risks.', _obj({})),
    ToolSpec('get_financial_health', 'Financial health score out of 100 and what makes it up.', _obj({})),
    ToolSpec('create_transaction', 'Propose a new transaction. The user must approve it.', _obj({..._txFields, ..._newCategory}, ['type', 'amount']), changesData: true),
    ToolSpec('create_transactions', 'Propose several new transactions together, one item for every amount the user mentions. The user approves them all at once.',
        _obj({
          'transactions': {'type': 'array', 'description': '1 to 30 transactions', 'items': _obj({..._txFields, ..._newCategory}, ['type', 'amount'])},
        }, ['transactions']), changesData: true),
    ToolSpec('create_category', 'Propose a new category.',
        _obj({'name': _str('Short name'), 'kind': _str('What it is for', ['expense', 'income'])}, ['name', 'kind']), changesData: true),
    ToolSpec('update_transaction', 'Propose changes to an existing transaction. Find its id first.',
        _obj({'id': _int('Transaction id'), for (final e in _txFields.entries) if (e.key != 'to_account') e.key: e.value}, ['id']), changesData: true),
    ToolSpec('delete_transaction', 'Propose deleting a transaction. Find its id first.', _obj({'id': _int('Transaction id')}, ['id']), changesData: true),
    ToolSpec('create_budget', 'Propose a new budget.',
        _obj({'amount': _num('Limit in PKR'), 'category': _str('Category; omit for an overall limit'), 'period': _str('Defaults to monthly', ['weekly', 'monthly', 'yearly'])}, ['amount']),
        changesData: true),
    ToolSpec('update_budget', 'Propose a new limit for an existing budget.',
        _obj({'amount': _num('New limit in PKR'), 'category': _str('The budget\'s category; omit for the overall limit')}, ['amount']), changesData: true),
    ToolSpec('create_savings_goal', 'Propose a new savings goal.',
        _obj({'name': _str('Goal name'), 'target_amount': _num('Target in PKR'), 'target_date': _str('YYYY-MM-DD')}, ['name', 'target_amount']), changesData: true),
    ToolSpec('contribute_to_goal', 'Propose setting money aside for a goal.',
        _obj({'goal': _str('Goal name'), 'amount': _num('Amount in PKR')}, ['goal', 'amount']), changesData: true),
  ];

  /// Friendly progress text shown while a tool runs.
  static String statusFor(String tool) => switch (tool) {
        'get_total_balance' => 'Checking your balances',
        'get_budget_status' || 'check_affordability' => 'Checking your budgets',
        'get_savings_goals' => 'Looking at your goals',
        'get_recurring_transactions' => 'Checking scheduled payments',
        'get_spending_forecast' => 'Working out an estimate',
        'get_financial_insights' || 'get_financial_health' => 'Analysing your records',
        'search_transactions' || 'get_transaction_history' => 'Looking through your transactions',
        _ when specs.any((s) => s.name == tool && s.changesData) => 'Preparing a preview',
        _ => 'Adding up your records',
      };

  Future<ToolOutcome> run(ToolCall call) async {
    final spec = specs.where((s) => s.name == call.name).firstOrNull;
    if (spec == null) return ToolOutcome.data({'error': 'Unknown tool "${call.name}".'});
    try {
      _validate(spec, call.args);
      return await _dispatch(call.name, call.args);
    } on ToolInputException catch (e) {
      return ToolOutcome.data({'error': e.message});
    } on ValidationException catch (e) {
      return ToolOutcome.data({'error': e.message});
    }
  }

  static void _validate(ToolSpec spec, Map<String, dynamic> args) => _check(spec.parameters, args);

  static void _check(Map<String, dynamic> schema, Map<String, dynamic> args) {
    final props = schema['properties'] as Map<String, dynamic>;
    for (final r in (schema['required'] as List? ?? const [])) {
      if (args[r] == null || args[r] == '') throw ToolInputException('Missing "$r". Ask the user for it.');
    }
    for (final e in args.entries) {
      if (e.value == null) continue;
      final p = props[e.key] as Map<String, dynamic>?;
      if (p == null) throw ToolInputException('Unknown argument "${e.key}".');
      final ok = switch (p['type']) {
        'string' => e.value is String,
        'boolean' => e.value is bool,
        'array' => e.value is List && (e.value as List).every((x) => x is Map),
        'integer' => e.value is num && (e.value as num) % 1 == 0,
        'number' => e.value is num && (e.value as num).isFinite,
        _ => false,
      };
      if (!ok) throw ToolInputException('"${e.key}" must be a ${p['type']}.');
      if (p['type'] == 'array') {
        for (final x in e.value as List) {
          _check(p['items'] as Map<String, dynamic>, (x as Map).cast<String, dynamic>());
        }
      }
      final values = p['enum'] as List?;
      if (values != null && !values.contains(e.value)) {
        throw ToolInputException('"${e.key}" must be one of: ${values.join(', ')}.');
      }
    }
  }

  // ---- argument helpers

  Span spanOf(String period, [Map<String, dynamic> a = const {}]) {
    final now = _now();
    final today = dayOf(now);
    Span p(PeriodUnit u, [int o = 0]) => periodSpan(u, now, offset: o, weekStart: weekStart);
    switch (period) {
      case 'today':
        return Span(today, addDays(today, 1));
      case 'yesterday':
        return Span(addDays(today, -1), today);
      case 'this_week':
        return p(PeriodUnit.week);
      case 'last_week':
        return p(PeriodUnit.week, -1);
      case 'last_month':
        return p(PeriodUnit.month, -1);
      case 'this_quarter':
        return p(PeriodUnit.quarter);
      case 'this_year':
        return p(PeriodUnit.year);
      case 'last_year':
        return p(PeriodUnit.year, -1);
      case 'last_30_days':
        return Span(addDays(today, -29), addDays(today, 1));
      case 'last_90_days':
        return Span(addDays(today, -89), addDays(today, 1));
      case 'custom':
        final s = _date(a['start_date'], 'start_date'), e = _date(a['end_date'], 'end_date');
        if (e.isBefore(s)) throw const ToolInputException('end_date is before start_date.');
        return Span(s, addDays(e, 1));
      default:
        return p(PeriodUnit.month);
    }
  }

  Span _span(Map<String, dynamic> a) => spanOf(a['period'] as String? ?? 'this_month', a);

  static DateTime _date(Object? v, String field) {
    final m = v is String ? RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(v) : null;
    if (m != null) {
      final d = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
      // DateTime rolls 30 Feb into March; reject it instead.
      if (toDay(d) == v && d.year >= 2000 && d.year <= 2100) return d;
    }
    throw ToolInputException('"$field" must be a real date written as YYYY-MM-DD.');
  }

  static int _amount(Object? v) {
    final minor = toMinor(v as num);
    if (minor <= 0) throw const ToolInputException('The amount must be greater than zero.');
    if (minor > 100000000000000) throw const ToolInputException('That amount is too large.');
    return minor;
  }

  static String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  static T _match<T>(String what, String wanted, List<T> all, String Function(T) nameOf) {
    final w = _norm(wanted);
    final exact = all.where((x) => _norm(nameOf(x)) == w).toList();
    if (exact.isNotEmpty) return exact.first;
    final near = all.where((x) => _norm(nameOf(x)).contains(w) || w.contains(_norm(nameOf(x)))).toList();
    if (near.length == 1 && w.length >= 3) return near.first;
    final names = all.map(nameOf).toSet().join(', ');
    throw ToolInputException(near.length > 1
        ? '"$wanted" matches several: ${near.map(nameOf).join(', ')}. Ask the user which one.'
        : 'There is no $what called "$wanted". Available: ${names.isEmpty ? 'none' : names}. Ask the user which to use.');
  }

  Future<Category> _category(String name, CategoryKind kind) async {
    final all = (await _s.categories.all()).where((c) => c.kind == kind).toList();
    // Prefer a main category over a subcategory with a similar name.
    try {
      return _match<Category>('category', name, all.where((c) => c.parentId == null).toList(), (c) => c.name);
    } on ToolInputException {
      return _match<Category>('category', name, all, (c) => c.name);
    }
  }

  Future<Account> _account(String? name) async {
    final all = await _s.accounts.all();
    if (all.isEmpty) throw const ToolInputException('There are no active accounts.');
    if (name != null && name.trim().isNotEmpty) return _match<Account>('account', name, all, (a) => a.name);
    return all.where((a) => a.id == defaultAccountId).firstOrNull ?? all.first;
  }

  static num _pkr(int minor) => minor % 100 == 0 ? minor ~/ 100 : minor / 100;
  static num _pct(double v) => (v * 10).round() / 10;

  Future<Map<String, dynamic>> _txJson(Tx t, Map<int, Category> cats, Map<int, Account> accs) async => {
        'id': t.id,
        'date': toDay(t.at),
        'type': t.type.name,
        'amount': _pkr(t.amountMinor),
        'currency': accs[t.accountId]?.currency ?? 'PKR',
        if (t.categoryId != null) 'category': cats[t.categoryId]?.name ?? 'Uncategorised',
        'account': accs[t.accountId]?.name ?? '',
        if (t.toAccountId != null) 'to_account': accs[t.toAccountId]?.name ?? '',
        if (shareDescriptions && t.description.isNotEmpty) 'description': t.description,
      };

  Future<List<Map<String, dynamic>>> _txList(List<Tx> list) async {
    final cats = await _cats();
    final accs = {for (final a in await _s.accounts.all(includeArchived: true)) a.id: a};
    return [for (final t in list) await _txJson(t, cats, accs)];
  }

  Future<Map<int, Category>> _cats() async =>
      {for (final c in await _s.categories.all(includeArchived: true)) c.id: c};

  // ---- tools

  Future<ToolOutcome> _dispatch(String name, Map<String, dynamic> a) async {
    final now = _now();
    switch (name) {
      case 'get_total_balance':
        final accounts = await _s.accounts.all();
        final goals = (await _s.goals.all()).fold(0, (x, g) => x + g.savedMinor);
        return ToolOutcome.data({
          'total_balance_pkr': _pkr(await _s.totalBalance()),
          if (goals > 0) 'set_aside_for_goals_pkr': _pkr(goals),
          'accounts': [
            for (final x in accounts) {'name': x.name, 'balance': _pkr(x.balanceMinor), 'currency': x.currency},
          ],
        });

      case 'get_monthly_income':
        final span = _span(a);
        final s = await _s.analytics.summary(span);
        final cats = await _cats();
        return ToolOutcome.data({
          'period': span.label,
          'income_pkr': _pkr(s.incomeMinor),
          'sources': [
            for (final c in await _s.analytics.byCategory(span, kind: CategoryKind.income))
              {'category': cats[c.categoryId]?.name ?? 'Uncategorised', 'amount_pkr': _pkr(c.totalMinor)},
          ],
        });

      case 'get_monthly_expenses' || 'calculate_savings_rate':
        final span = _span(a);
        final s = await _s.analytics.summary(span);
        return ToolOutcome.data({
          'period': span.label,
          'income_pkr': _pkr(s.incomeMinor),
          'expenses_pkr': _pkr(s.expenseMinor),
          'net_savings_pkr': _pkr(s.netMinor),
          'daily_average_pkr': _pkr((s.dailyAverage(now) / 100).round() * 100),
          'savings_rate_percent': s.savingsRate == null ? null : _pct(s.savingsRate!),
          if (s.savingsRate == null) 'note': 'No income recorded in this period, so there is no savings rate.',
        });

      case 'get_category_spending':
        final span = _span(a);
        final total = (await _s.analytics.summary(span)).expenseMinor;
        if (a['category'] != null) {
          final c = await _category(a['category'] as String, CategoryKind.expense);
          final v = await _s.analytics.spent(span, categoryId: c.id);
          return ToolOutcome.data({
            'period': span.label,
            'category': c.name,
            'spent_pkr': _pkr(v),
            if (total > 0) 'share_of_expenses_percent': _pct(v / total * 100),
          });
        }
        final cats = await _cats();
        return ToolOutcome.data({
          'period': span.label,
          'total_expenses_pkr': _pkr(total),
          'categories': [
            for (final c in await _s.analytics.byCategory(span))
              {
                'category': cats[c.categoryId]?.name ?? 'Uncategorised',
                'spent_pkr': _pkr(c.totalMinor),
                'transactions': c.count,
                if (total > 0) 'share_percent': _pct(c.totalMinor / total * 100),
              },
          ],
        });

      case 'get_transaction_history':
        final largest = a['sort'] == 'largest';
        final type = a['type'] == null ? null : TxType.values.byName(a['type'] as String);
        final list = await _s.transactions.find(
          TxFilter(
            span: a['period'] == null ? null : _span(a),
            types: {?type, if (type == null && largest) TxType.expense},
            sort: largest ? TxSort.largest : TxSort.newest,
          ),
          limit: _limit(a, 5),
        );
        return ToolOutcome.data({
          if (a['period'] != null) 'period': _span(a).label,
          'sorted_by': largest ? 'largest' : 'newest',
          'transactions': await _txList(list),
        });

      case 'search_transactions':
        final f = TxFilter(
          query: a['query'] as String? ?? '',
          span: a['period'] == null ? null : _span(a),
          minMinor: a['min_amount'] == null ? null : toMinor(a['min_amount'] as num),
          maxMinor: a['max_amount'] == null ? null : toMinor(a['max_amount'] as num),
        );
        final t = await _s.transactions.totals(f);
        return ToolOutcome.data({
          'query': f.query,
          'matches': t.count,
          'total_expenses_pkr': _pkr(t.expense),
          'transactions': await _txList(await _s.transactions.find(f, limit: _limit(a, 10))),
        });

      case 'compare_financial_periods':
        final s1 = spanOf(a['period'] as String), s0 = spanOf(a['compare_to'] as String);
        if (a['category'] != null) {
          final c = await _category(a['category'] as String, CategoryKind.expense);
          final v1 = await _s.analytics.spent(s1, categoryId: c.id), v0 = await _s.analytics.spent(s0, categoryId: c.id);
          return ToolOutcome.data({
            'category': c.name,
            'period': s1.label,
            'compare_to': s0.label,
            'spent_pkr': _pkr(v1),
            'earlier_spent_pkr': _pkr(v0),
            'difference_pkr': _pkr(v1 - v0),
            'change_percent': changePercent(v1, v0) == null ? null : _pct(changePercent(v1, v0)!),
            ..._partial(s1, now),
          });
        }
        final p1 = await _s.analytics.summary(s1), p0 = await _s.analytics.summary(s0);
        final change = changePercent(p1.expenseMinor, p0.expenseMinor);
        return ToolOutcome.data({
          'period': s1.label,
          'compare_to': s0.label,
          'expenses_pkr': _pkr(p1.expenseMinor),
          'earlier_expenses_pkr': _pkr(p0.expenseMinor),
          'difference_pkr': _pkr(p1.expenseMinor - p0.expenseMinor),
          'expense_change_percent': change == null ? null : _pct(change),
          'income_pkr': _pkr(p1.incomeMinor),
          'earlier_income_pkr': _pkr(p0.incomeMinor),
          'net_savings_pkr': _pkr(p1.netMinor),
          'earlier_net_savings_pkr': _pkr(p0.netMinor),
          ..._partial(s1, now),
        });

      case 'get_budget_status':
        var list = await _s.budgetStatus.statuses(now, weekStart: weekStart);
        if (a['category'] != null) {
          final c = await _category(a['category'] as String, CategoryKind.expense);
          list = list.where((b) => b.budget.categoryId == c.id).toList();
          if (list.isEmpty) return ToolOutcome.data({'budgets': const [], 'note': 'There is no budget for ${c.name}.'});
        }
        return ToolOutcome.data({
          'budgets': [
            for (final b in list)
              {
                'name': b.budget.name,
                'period': b.span.label,
                'limit_pkr': _pkr(b.budget.limitMinor),
                'spent_pkr': _pkr(b.spentMinor),
                'remaining_pkr': _pkr(b.remainingMinor),
                'used_percent': _pct(b.percent),
                'status': b.level.name,
                'days_left': b.daysLeft,
                'suggested_daily_limit_pkr': _pkr(b.perDayMinor ~/ 100 * 100),
              },
          ],
          if (list.isEmpty) 'note': 'No budgets have been created yet.',
        });

      case 'check_affordability':
        final amount = _amount(a['amount']);
        final cat = a['category'] == null ? null : await _category(a['category'] as String, CategoryKind.expense);
        final balance = await _s.totalBalance();
        final setAside = (await _s.goals.all()).fold(0, (x, g) => x + g.savedMinor);
        final budgets = (await _s.budgetStatus.statuses(now, weekStart: weekStart))
            .where((b) => b.active && (b.budget.categoryId == null || b.budget.categoryId == cat?.id))
            .toList();
        final free = balance - setAside;
        return ToolOutcome.data({
          'amount_pkr': _pkr(amount),
          'within_budgets': budgets.isEmpty ? null : budgets.every((b) => b.remainingMinor >= amount),
          'within_balance': free >= amount,
          'free_balance_pkr': _pkr(free),
          'budgets': [
            for (final b in budgets)
              {
                'name': b.budget.name,
                'remaining_pkr': _pkr(b.remainingMinor),
                'remaining_after_pkr': _pkr(b.remainingMinor - amount),
                'days_left': b.daysLeft,
              },
          ],
          if (budgets.isEmpty) 'note': 'No budget applies, so this only compares with your balance.',
        });

      case 'get_savings_goals':
        var goals = await _s.goals.all();
        if (a['name'] != null && goals.isNotEmpty) goals = [_match('goal', a['name'] as String, goals, (g) => g.name)];
        return ToolOutcome.data({
          'goals': [
            for (final g in goals)
              {
                'name': g.name,
                'target_pkr': _pkr(g.targetMinor),
                'saved_pkr': _pkr(g.savedMinor),
                'remaining_pkr': _pkr(g.remainingMinor),
                'progress_percent': _pct(g.progress * 100),
                if (g.targetDate != null) 'target_date': toDay(g.targetDate!),
                if (g.dailyNeeded(now) != null) ...{
                  'needed_per_day_pkr': (g.dailyNeeded(now)! / 100).ceil(),
                  'needed_per_month_pkr': (g.dailyNeeded(now)! * 30 / 100).ceil(),
                },
              },
          ],
          if (goals.isEmpty) 'note': 'No savings goals have been created yet.',
        });

      case 'get_recurring_transactions':
        final rules = await _s.recurringRules.all();
        final active = rules.where((r) => !r.finished).toList();
        return ToolOutcome.data({
          'recurring': [
            for (final r in active)
              {
                'name': r.name,
                'type': r.type.name,
                'amount': _pkr(r.amountMinor),
                'schedule': r.scheduleLabel,
                'subscription': r.isSubscription,
                if (r.paused) 'status': 'paused' else 'next_due': toDay(r.nextDate),
              },
          ],
          if (active.isEmpty) 'note': 'No recurring transactions are set up.',
        });

      case 'get_spending_forecast':
        final f = await _s.insights.forecast(now, await _s.totalBalance());
        int r(int v) => (v / 100).round();
        return ToolOutcome.data({
          'is_estimate': true,
          'confidence': f.confidence,
          'spent_so_far_pkr': r(f.spentMinor),
          'expected_month_expenses_pkr': r(f.projectedExpenseMinor),
          'expected_month_savings_pkr': r(f.projectedSavingsMinor),
          'expected_end_balance_pkr': r(f.projectedBalanceMinor),
          'scheduled_payments_still_due_pkr': r(f.scheduledExpenseMinor),
          'next_month_expenses_estimate_pkr': r(f.nextMonthMinor),
        });

      case 'get_financial_insights':
        final list =
            await _s.insights.insights(now, await _s.totalBalance(), await _cats(), weekStart: weekStart);
        // Bodies can quote descriptions; titles never do.
        return ToolOutcome.data({
          'insights': [
            for (final i in list.take(6))
              {'title': i.title, if (shareDescriptions || !i.id.startsWith('unusual')) 'detail': i.body, 'importance': i.tone.name},
          ],
          if (list.isEmpty) 'note': 'There is not enough history for insights yet.',
        });

      case 'get_financial_health':
        final h = await _s.insights.health(now, await _s.totalBalance(), weekStart: weekStart);
        if (!h.hasData) return const ToolOutcome.data({'note': 'No transactions yet, so there is no score.'});
        return ToolOutcome.data({
          'score': h.score,
          'rating': h.label,
          'parts': [
            for (final p in h.parts) {'name': p.name, 'score': p.score, 'out_of': p.max, 'detail': p.detail},
          ],
        });

      case 'create_transaction':
        return ToolOutcome.propose(await _proposeCreate(a));
      case 'create_transactions':
        return ToolOutcome.propose(await _proposeBatch([for (final x in a['transactions'] as List) (x as Map).cast<String, dynamic>()]));
      case 'create_category':
        final kind = CategoryKind.values.byName(a['kind'] as String);
        final name = _newName(a['name'] as String);
        final all = await _s.categories.all();
        if (all.any((c) => c.kind == kind && c.parentId == null && _norm(c.name) == _norm(name))) {
          throw ToolInputException('There is already a category called "$name".');
        }
        return ToolOutcome.propose(PendingAction.propose('create_category', 'Create this category?', [
          ('Name', name),
          ('Used for', kind == CategoryKind.income ? 'Income' : 'Expenses'),
        ], {'name': name, 'kind': kind.name}, confirmLabel: 'Create'));
      case 'update_transaction':
        return ToolOutcome.propose(await _proposeUpdate(a));
      case 'delete_transaction':
        final t = await _existing(a['id'] as num);
        return ToolOutcome.propose(PendingAction.propose(
            'delete_transaction', 'Delete this transaction?', await _fields(t), {'id': t.id},
            confirmLabel: 'Delete', destructive: true, warning: 'You can undo this from this card afterwards.'));

      case 'create_budget':
        final limit = _amount(a['amount']);
        final period = BudgetPeriod.values.byName(a['period'] as String? ?? 'monthly');
        final c = a['category'] == null ? null : await _category(a['category'] as String, CategoryKind.expense);
        final same = (await _s.budgets.all()).where((b) => b.categoryId == c?.id && b.period == period).firstOrNull;
        if (same != null) {
          return ToolOutcome.propose(_budgetChange(same, limit, warning: 'This budget already exists, so its limit will change.'));
        }
        final b = Budget(name: c?.name ?? 'Overall spending', categoryId: c?.id, period: period, limitMinor: limit);
        return ToolOutcome.propose(PendingAction.propose('create_budget', 'Create this budget?', [
          ('Budget', b.name),
          ('Limit', formatMoney(limit)),
          ('Period', period.label),
        ], b.toRow(), confirmLabel: 'Create budget'));

      case 'update_budget':
        final c = a['category'] == null ? null : await _category(a['category'] as String, CategoryKind.expense);
        final list = (await _s.budgets.all()).where((b) => b.categoryId == c?.id).toList();
        if (list.isEmpty) {
          throw ToolInputException('There is no ${c?.name ?? 'overall'} budget. Offer to create one with create_budget.');
        }
        final b = list.where((x) => x.period == BudgetPeriod.monthly).firstOrNull ?? list.first;
        return ToolOutcome.propose(_budgetChange(b, _amount(a['amount'])));

      case 'create_savings_goal':
        final date = a['target_date'] == null ? null : _date(a['target_date'], 'target_date');
        if (date != null && date.isBefore(dayOf(now))) throw const ToolInputException('The target date is in the past.');
        final g = Goal(name: (a['name'] as String).trim(), targetMinor: _amount(a['target_amount']), targetDate: date);
        return ToolOutcome.propose(PendingAction.propose('create_savings_goal', 'Create this goal?', [
          ('Goal', g.name),
          ('Target', formatMoney(g.targetMinor)),
          if (date != null) ('By', friendlyDay(date, now)),
          if (g.dailyNeeded(now) case final d?) ('Set aside', '${formatMoney((d / 100).ceil() * 100)} a day'),
        ], g.toRow(), confirmLabel: 'Create goal'));

      case 'contribute_to_goal':
        final goals = await _s.goals.all();
        if (goals.isEmpty) throw const ToolInputException('There are no savings goals yet. Offer to create one.');
        final g = _match('goal', a['goal'] as String, goals, (x) => x.name);
        final amount = _amount(a['amount']);
        return ToolOutcome.propose(PendingAction.propose('contribute_to_goal', 'Set this money aside?', [
          ('Goal', g.name),
          ('Amount', formatMoney(amount)),
          ('Saved after this', '${formatMoney(g.savedMinor + amount)} of ${formatMoney(g.targetMinor)}'),
        ], {'goal_id': g.id, 'amount_minor': amount}, confirmLabel: 'Set aside'));
    }
    return ToolOutcome.data({'error': 'Unknown tool "$name".'});
  }

  static Map<String, dynamic> _partial(Span s, DateTime now) =>
      s.contains(now) && s.elapsedDays(now) < s.days
          ? {'note': 'The current period is not finished: day ${s.elapsedDays(now)} of ${s.days}.'}
          : const {};

  static int _limit(Map<String, dynamic> a, int fallback) => ((a['limit'] as num?)?.toInt() ?? fallback).clamp(1, 20);

  static PendingAction _budgetChange(Budget b, int limit, {String? warning}) =>
      PendingAction.propose('update_budget', 'Change this budget?', [
        ('Budget', '${b.name} (${b.period.label.toLowerCase()})'),
        ('Current limit', formatMoney(b.limitMinor)),
        ('New limit', formatMoney(limit)),
      ], {'id': b.id, 'limit_minor': limit}, warning: warning, confirmLabel: 'Update budget');

  Future<Tx> _existing(num id) async {
    final t = await _s.transactions.byId(id.toInt());
    if (t == null) throw const ToolInputException('No transaction has that id. Search for it first.');
    return t;
  }

  Future<List<(String, String)>> _fields(Tx t) async {
    final cats = await _cats();
    final accs = {for (final a in await _s.accounts.all(includeArchived: true)) a.id: a};
    final from = accs[t.accountId];
    return [
      ('Type', t.type.label),
      ('Amount', formatMoney(t.amountMinor, currency: from?.currency ?? 'PKR')),
      if (t.type == TxType.transfer) ...[
        ('From', from?.name ?? ''),
        ('To', accs[t.toAccountId]?.name ?? ''),
      ] else ...[
        ('Category', [cats[t.categoryId]?.name, cats[t.subcategoryId]?.name].nonNulls.join(' / ')),
        ('Account', from?.name ?? ''),
      ],
      ('Date', friendlyDay(t.at, _now())),
      if (t.description.isNotEmpty) ('Description', t.description),
    ];
  }

  /// "Lunch" in Restaurants files under Food & Dining / Restaurants.
  Future<(int?, int?)> _categoryIds(String? name, TxType type) async {
    if (type == TxType.transfer) return (null, null);
    if (name == null || name.trim().isEmpty) {
      throw const ToolInputException('The category is unclear. Ask the user which category to use.');
    }
    final c = await _category(name, type == TxType.income ? CategoryKind.income : CategoryKind.expense);
    return c.parentId == null ? (c.id, null) : (c.parentId, c.id);
  }

  DateTime _when(Object? date) {
    final now = _now();
    if (date == null) return now;
    final d = _date(date, 'date');
    if (d.isAfter(dayOf(now))) {
      throw const ToolInputException('That date is in the future. Suggest a recurring or scheduled payment instead.');
    }
    return dayOf(now) == d ? now : DateTime(d.year, d.month, d.day, 12);
  }

  static String _newName(String raw) {
    final n = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (n.isEmpty || n.length > 30) throw const ToolInputException('A category name needs 1 to 30 characters.');
    return n[0].toUpperCase() + n.substring(1);
  }

  /// Checks one requested transaction. The second value is the category to
  /// create on approval; nothing is created before that.
  Future<(Tx, String?)> _build(Map<String, dynamic> a) async {
    final type = TxType.values.byName(a['type'] as String);
    final from = await _account(a['account'] as String?);
    if (type == TxType.transfer && (a['account'] == null || a['to_account'] == null)) {
      throw const ToolInputException('A transfer needs both accounts. Ask the user which ones.');
    }
    final to = type == TxType.transfer ? await _account(a['to_account'] as String?) : null;
    if (to?.id == from.id) throw const ToolInputException('A transfer needs two different accounts.');
    int? cat, sub;
    String? fresh;
    try {
      (cat, sub) = await _categoryIds(a['category'] as String?, type);
    } on ToolInputException {
      if (a['new_category'] != true || (a['category'] as String? ?? '').trim().isEmpty) rethrow;
      fresh = _newName(a['category'] as String);
    }
    final tx = Tx(
      type: type,
      amountMinor: _amount(a['amount']),
      accountId: from.id,
      toAccountId: to?.id,
      categoryId: cat,
      subcategoryId: sub,
      at: _when(a['date']),
      description: (a['description'] as String? ?? '').trim(),
    );
    return (tx.copyWith(baseMinor: (tx.amountMinor * from.rate).round()), fresh);
  }

  Future<PendingAction> _proposeCreate(Map<String, dynamic> a) async {
    final (t, fresh) = await _build(a);
    final from = (await _s.accounts.all()).firstWhere((x) => x.id == t.accountId);
    final twins = fresh == null ? await _s.transactions.likelyDuplicates(t) : const <Tx>[];
    final overdraws = t.type != TxType.income && t.type != TxType.refund && from.balanceMinor < t.amountMinor;
    return PendingAction.propose(
      'create_transaction',
      t.type == TxType.transfer ? 'Record this transfer?' : 'Add this transaction?',
      [for (final (k, v) in await _fields(t)) (k, k == 'Category' && fresh != null ? '$fresh (new category)' : v)],
      {...t.toRow(), 'new_category': ?fresh},
      confirmLabel: 'Add',
      warning: twins.isNotEmpty
          ? 'You already recorded the same amount in this category that day.'
          : overdraws
              ? '${from.name} only holds ${formatMoney(from.balanceMinor, currency: from.currency)}.'
              : null,
    );
  }

  Future<PendingAction> _proposeBatch(List<Map<String, dynamic>> list) async {
    if (list.isEmpty || list.length > 30) throw const ToolInputException('Send between 1 and 30 transactions.');
    if (list.length == 1) return _proposeCreate(list.single);
    final cats = await _cats();
    final accs = {for (final a in await _s.accounts.all()) a.id: a};
    final left = {for (final a in accs.values) a.id: a.balanceMinor};
    final items = <Map<String, dynamic>>[];
    var twins = 0;
    for (final (i, a) in list.indexed) {
      final (Tx, String?) built;
      try {
        built = await _build(a);
      } on ToolInputException catch (e) {
        throw ToolInputException('Transaction ${i + 1} (${a['description'] ?? a['category'] ?? a['amount']}): ${e.message}');
      }
      final (t, fresh) = built;
      if (fresh == null && (await _s.transactions.likelyDuplicates(t)).isNotEmpty) twins++;
      final from = accs[t.accountId]!;
      left[t.accountId] = left[t.accountId]! + (t.type == TxType.income || t.type == TxType.refund ? t.amountMinor : -t.amountMinor);
      final category = fresh ?? cats[t.subcategoryId]?.name ?? cats[t.categoryId]?.name ?? '';
      final where = t.type == TxType.transfer ? '${from.name} to ${accs[t.toAccountId]?.name}' : '$category${fresh == null ? '' : ' (new category)'} · ${from.name}';
      items.add({
        'row': t.toRow(),
        'new_category': ?fresh,
        'label': t.description.isNotEmpty ? t.description : t.type == TxType.transfer ? 'Transfer' : category,
        'detail': toDay(t.at) == toDay(_now()) ? where : '$where · ${friendlyDay(t.at, _now())}',
        'amount': '${switch (t.type) { TxType.expense => '-', TxType.transfer => '', _ => '+' }}${formatMoney(t.amountMinor, currency: from.currency)}',
      });
    }
    final short = left.entries.where((e) => e.value < 0 && e.value < accs[e.key]!.balanceMinor).map((e) => accs[e.key]!.name);
    return batchOf(items, warning: twins > 0
        ? '$twins of these look${twins == 1 ? 's' : ''} like something you already recorded that day.'
        : short.isNotEmpty ? 'This takes ${short.join(' and ')} below zero. Check the account on each item.' : null);
  }

  /// The card for several transactions; rebuilt when the user removes one.
  static PendingAction batchOf(List<Map<String, dynamic>> items, {String? warning}) {
    var income = 0, spending = 0;
    for (final x in items) {
      final r = x['row'] as Map;
      final v = (r['base_minor'] as num).toInt();
      switch (r['type']) {
        case 'income': income += v;
        case 'expense': spending += v;
        case 'refund': spending -= v;
      }
    }
    return PendingAction.propose('create_transactions', 'Add ${items.length == 1 ? 'this transaction' : 'these ${items.length} transactions'}?', [
      if (income != 0) ('Income', formatMoney(income)),
      if (spending != 0) ('Spending', formatMoney(spending)),
    ], {'items': items}, warning: warning, confirmLabel: items.length == 1 ? 'Add' : 'Add all');
  }

  Future<PendingAction> _proposeUpdate(Map<String, dynamic> a) async {
    final old = await _existing(a['id'] as num);
    final type = a['type'] == null ? old.type : TxType.values.byName(a['type'] as String);
    if ((type == TxType.transfer) != (old.type == TxType.transfer)) {
      throw const ToolInputException('A transfer cannot be turned into another type. Delete it and add a new one.');
    }
    final kindChanged = (type == TxType.income) != (old.type == TxType.income);
    int? cat = old.categoryId, sub = old.subcategoryId;
    if (a['category'] != null || kindChanged) (cat, sub) = await _categoryIds(a['category'] as String?, type);
    final row = old.copyWith(
      type: type,
      amountMinor: a['amount'] == null ? null : _amount(a['amount']),
      accountId: a['account'] == null ? null : (await _account(a['account'] as String)).id,
      at: a['date'] == null ? null : _when(a['date']),
      description: a['description'] as String?,
    ).toRow()
      ..['category_id'] = cat
      ..['subcategory_id'] = sub;
    final next = Tx.fromRow({...row, 'id': old.id});
    final before = {for (final (k, v) in await _fields(old)) k: v};
    final fields = [
      for (final (k, v) in await _fields(next))
        (k, before[k] == null || before[k] == v ? v : '${before[k]} → $v'),
    ];
    return PendingAction.propose('update_transaction', 'Change this transaction?', fields, {...row, 'id': old.id},
        confirmLabel: 'Save changes');
  }

  // ---- approved actions

  /// Carries out an approved action. Returns what Undo needs.
  Future<Map<String, dynamic>> execute(PendingAction p) async {
    final d = p.data;
    switch (p.tool) {
      case 'create_transaction':
        return _saveAll([
          {'row': d, 'new_category': d['new_category']}
        ]);
      case 'create_transactions':
        return _saveAll(p.items);
      case 'create_category':
        final kind = CategoryKind.values.byName(d['kind'] as String);
        return {
          'delete_categories': [await _s.categories.save(Category(name: d['name'] as String, kind: kind, color: _colorFor(d['name'] as String)))]
        };
      case 'update_transaction':
        final old = await _s.transactions.byId(d['id'] as int);
        if (old == null) throw const ValidationException('That transaction no longer exists.');
        await _s.transactions.save(Tx.fromRow(d));
        return {
          'save_tx': {...old.toRow(), 'id': old.id}
        };
      case 'delete_transaction':
        final rows = await _s.transactions.delete([d['id'] as int]);
        if (rows.isEmpty) throw const ValidationException('That transaction no longer exists.');
        return {'restore_tx': rows};
      case 'create_budget':
        return {'delete_budget': await _s.budgets.save(Budget.fromRow({...d, 'id': 0}))};
      case 'update_budget':
        final b = (await _s.budgets.all()).where((b) => b.id == d['id']).firstOrNull;
        if (b == null) throw const ValidationException('That budget no longer exists.');
        await _s.budgets.save(b.copyWith(limitMinor: d['limit_minor'] as int));
        return {'budget_id': b.id, 'budget_limit': b.limitMinor};
      case 'create_savings_goal':
        return {'delete_goal': await _s.goals.save(Goal.fromRow({...d, 'id': 0}))};
      case 'contribute_to_goal':
        return {'delete_entry': await _s.goals.move(d['goal_id'] as int, d['amount_minor'] as int, _now(), note: 'Added by assistant')};
    }
    throw const ValidationException('That action is not supported.');
  }

  static int _colorFor(String name) {
    const colors = [0xFF3987E5, 0xFF1BAF7A, 0xFFEDA100, 0xFFE87BA4, 0xFF7A6FE0, 0xFF2F9FB5, 0xFFEB6834, 0xFF6B9E3F];
    return colors[name.codeUnits.fold(0, (a, b) => a + b) % colors.length];
  }

  /// Saves approved items, creating any new categories first. It is one database
  /// transaction: either everything is recorded or nothing is.
  Future<Map<String, dynamic>> _saveAll(List<Map<String, dynamic>> items) => _s.db.write((tx) async {
        final ids = <int>[], made = <int>[];
        for (final x in items) {
          final row = (x['row'] as Map).cast<String, Object?>();
          final name = x['new_category'] as String?;
          if (name != null) {
            final kind = row['type'] == 'income' ? 'income' : 'expense';
            var id = await tx.scalar(
                'SELECT id FROM categories WHERE LOWER(name) = LOWER(?) AND kind = ? AND parent_id IS NULL AND archived = 0', [name, kind]);
            if (id == 0) {
              id = await tx.insertRow('categories', {'name': name, 'kind': kind, 'icon': 'other', 'color': _colorFor(name)});
              made.add(id);
            }
            row['category_id'] = id;
          }
          ids.add(await TransactionRepository.saveIn(tx, Tx.fromRow({...row, 'id': 0})));
        }
        return {'delete_txs': ids, if (made.isNotEmpty) 'delete_categories': made};
      });

  Future<void> undo(PendingAction p) async {
    final u = p.undo ?? const {};
    if (u['delete_txs'] is List) await _s.transactions.delete((u['delete_txs'] as List).cast<int>());
    for (final id in u['delete_categories'] as List? ?? const []) {
      await _s.categories.delete(id as int); // Kept, but hidden, if something else uses it by now.
    }
    if (u['delete_tx'] is int) await _s.transactions.delete([u['delete_tx'] as int]);
    if (u['save_tx'] is Map) await _s.transactions.save(Tx.fromRow((u['save_tx'] as Map).cast<String, Object?>()));
    if (u['restore_tx'] is List) {
      await _s.transactions.restore([for (final r in u['restore_tx'] as List) (r as Map).cast<String, Object?>()]);
    }
    if (u['delete_budget'] is int) await _s.budgets.delete(u['delete_budget'] as int);
    if (u['budget_id'] is int) {
      final b = (await _s.budgets.all()).where((b) => b.id == u['budget_id']).firstOrNull;
      if (b != null) await _s.budgets.save(b.copyWith(limitMinor: u['budget_limit'] as int));
    }
    if (u['delete_goal'] is int) await _s.goals.delete(u['delete_goal'] as int);
    if (u['delete_entry'] is int) await _s.goals.deleteEntry(u['delete_entry'] as int);
  }
}
