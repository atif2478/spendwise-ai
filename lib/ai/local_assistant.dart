import 'dart:math' as math;

import '../core/dates.dart';
import '../core/money.dart';
import 'ai_provider.dart';

/// Names the user's own data uses, so matching works with custom entries.
class AssistantVocabulary {
  const AssistantVocabulary({this.expenseCategories = const [], this.incomeCategories = const [], this.accounts = const [], this.goals = const []});
  final List<String> expenseCategories;
  final List<String> incomeCategories;
  final List<String> accounts;
  final List<String> goals;
}

/// Rule-based assistant that runs entirely on the phone.
///
/// It speaks the same protocol as the online model: it reads the message,
/// requests tools, then words their results. That makes it the development
/// mock, the offline fallback, and a private option for people who want no
/// data sent anywhere.
class LocalAssistant implements AiProvider {
  LocalAssistant(this._vocabulary, this._now, {this.wordDelay = Duration.zero});
  final Future<AssistantVocabulary> Function() _vocabulary;
  final DateTime Function() _now;
  final Duration wordDelay;

  @override
  String get name => 'On-device assistant';
  @override
  bool get isRemote => false;

  @override
  Future<Map<String, dynamic>> generateJson(
          {required String system, required String prompt, required Map<String, dynamic> schema}) =>
      throw const AiException(AiErrorKind.unavailable, 'Not supported on the device');

  @override
  Stream<AiEvent> generate(AiRequest request) async* {
    final last = request.turns.last;
    if (last.role == AiRole.tool) {
      final asked = request.turns.lastWhere((t) => t.role == AiRole.user, orElse: () => const AiTurn.user(''));
      final next = _finishEdit(_clean(asked.text), last.results.last);
      if (next is ToolCall) {
        yield AiDone(AiTurn.assistant('', calls: [next]));
        return;
      }
      if (next is String) {
        yield* _speak(next);
        return;
      }
      yield* _speak(last.results.map(_describe).join('\n\n'));
      return;
    }
    final v = await _vocabulary();
    final plan = _plan(last.text, v, request.previousCalls);
    if (plan is ToolCall) {
      yield AiDone(AiTurn.assistant('', calls: [plan]));
    } else {
      yield* _speak(plan as String);
    }
  }

  Stream<AiEvent> _speak(String text) async* {
    for (final m in RegExp(r'\S+\s*').allMatches(text)) {
      yield AiTextDelta(m[0]!);
      if (wordDelay > Duration.zero) await Future<void>.delayed(wordDelay);
    }
    yield AiDone(AiTurn.assistant(text));
  }

  // ------------------------------------------------------------ understanding

  static const _keywords = {
    'Food & Dining': 'food lunch dinner breakfast restaurant cafe tea chai coffee pizza burger biryani karahi snack snacks meal eating dining foodpanda shawarma roll paratha samosa nihari haleem karak juice fries sandwich pakora ate drank',
    'Groceries': 'groceries grocery vegetables fruit milk meat supermarket kiryana imtiaz',
    'Transportation': 'transport transportation uber careem indrive bykea taxi rickshaw bus metro commute ride',
    'Fuel': 'fuel petrol diesel cng gasoline',
    'Shopping': 'shopping clothes shoes shirt daraz mall electronics furniture',
    'Entertainment': 'entertainment movie movies cinema games game concert',
    'Education': 'education tuition school college university books course fees',
    'Healthcare': 'health healthcare doctor medicine medicines hospital pharmacy clinic dentist',
    'Bills & Utilities': 'bill bills utilities electricity gas water internet wifi broadband mobile recharge ptcl',
    'Rent': 'rent',
    'Travel': 'travel trip hotel flight vacation holiday tickets',
    'Personal Care': 'salon haircut barber cosmetics skincare',
    'Subscriptions': 'subscription subscriptions netflix spotify youtube',
    'Gifts': 'gift gifts present eidi',
    'Debt & Loans': 'debt debts loan loans owe owed repay repaid repayment lent udhaar udhar qarz installment installments emi',
    'Family': 'mother father parents family wife husband brother sister kids children ammi abbu',
    'Charity': 'charity zakat sadqa sadaqah donation donated masjid',
    'Committee': 'committee kameti',
    'Home & Repairs': 'repair repairs plumber electrician carpenter paint',
    'Vehicle Care': 'mechanic tyre tyres tire oil servicing puncture',
    'Fitness': 'gym fitness',
  };
  static const _incomeKeywords = {
    'Salary': 'salary wage wages payday paycheck',
    'Freelancing': 'freelance freelancing upwork fiverr client project',
    'Business': 'business sales profit shop',
    'Investments': 'investment investments dividend dividends stocks interest',
    'Bonuses': 'bonus bonuses',
    'Gifts': 'gift gifts eidi',
    'Pocket Money': 'pocket allowance',
    'Family Support': 'father mother parents abbu ammi brother sister uncle aunt husband wife',
    'Rental Income': 'tenant tenants',
    'Sold Items': 'sold sale',
    'Loan Received': 'borrowed loan udhaar udhar qarz',
  };

  static String _clean(String m) =>
      ' ${m.toLowerCase().replaceAll(RegExp(r"[?!.,;:]+(?=\s|$)"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';

  /// 'delete' or 'update' when the message is about an existing transaction.
  static String? _editIntent(String t) {
    if (RegExp(r'\b(budget|limit|goal)\b').hasMatch(t)) return null;
    if (RegExp(r'^ (?:please |can you )?(?:delete|remove)\b').hasMatch(t)) return 'delete';
    if (RegExp(r'^ (?:please |can you )?(?:change|update|edit|correct)\b').hasMatch(t) && _amount(t) != null) return 'update';
    return null;
  }

  /// Second half of an edit: turns the found transaction into a proposal.
  static Object? _finishEdit(String t, ToolResult r) {
    final intent = _editIntent(t);
    if (intent == null || r.result['error'] != null || !{'get_transaction_history', 'search_transactions'}.contains(r.call.name)) return null;
    final found = [for (final x in r.result['transactions'] as List) (x as Map).cast<String, dynamic>()];
    if (found.isEmpty) return 'I couldn\'t find a transaction like that.';
    if (found.length > 1) return 'I found ${found.length} that match, so I haven\'t picked one. ${_describe(r)}\n\nOpen the right one in Transactions to ${intent == 'delete' ? 'delete' : 'change'} it.';
    return ToolCall('local', intent == 'delete' ? 'delete_transaction' : 'update_transaction',
        {'id': found.first['id'], if (intent == 'update') 'amount': _amount(t)});
  }

  Object _plan(String message, AssistantVocabulary v, List<ToolCall> previous) {
    final t = _clean(message);
    bool has(String pattern) => RegExp('\\b(?:$pattern)\\b').hasMatch(t);
    ToolCall call(String name, [Map<String, dynamic> args = const {}]) =>
        ToolCall('local', name, {...args}..removeWhere((_, x) => x == null));

    final period = _period(t);
    final category = _find(t, v.expenseCategories, _keywords);
    final question = has('how|what|which|where|when|why|can|could|should|did|do|does|am|is|are|show|list|compare') || message.contains('?');
    final amount = _amount(t);

    if (RegExp(r'^ (hi|hello|hey|salam|assalam o alaikum|assalamualaikum|aoa)( there)? $').hasMatch(t)) {
      return 'Hello! Ask me about your spending, budgets or goals, or tell me something to record, such as "I spent 500 on lunch".';
    }
    if (has('thanks|thank you|shukria')) return 'You\'re welcome!';

    // Follow-ups such as "what about last month?" or "and groceries?" reuse the last question.
    if (previous.isNotEmpty && RegExp(r'^ (?:and|what about|how about|aur)\b').hasMatch(t) && (period != null || category != null)) {
      final p = previous.last;
      if (period != null && p.name == 'compare_financial_periods') {
        return call(p.args['category'] == null ? 'get_monthly_expenses' : 'get_category_spending',
            {...period, 'category': ?p.args['category']});
      }
      final readsPeriod = const {'get_monthly_income', 'get_monthly_expenses', 'calculate_savings_rate', 'get_category_spending', 'get_transaction_history'};
      if (readsPeriod.contains(p.name)) {
        final args = {...p.args};
        if (period != null) {
          args.removeWhere((k, _) => k == 'period' || k.endsWith('_date'));
          args.addAll(period);
        }
        if (category != null) return call('get_category_spending', {...args, 'category': category}..remove('sort')..remove('limit')..remove('type'));
        return call(p.name, args);
      }
    }

    // Categories.
    if (amount == null && has('category') && has('add|create|make|new')) {
      final hit = [
        RegExp(r'\bcategory (?:called|named) (.+) $'),
        RegExp(r'\b(?:add|create|make) (?:an? |the )?(.+?) category\b'),
        RegExp(r'\bcategory for (.+) $'),
      ].map((x) => x.firstMatch(t)?[1]).nonNulls.map((n) => n
          .replaceAll(RegExp(r'\b(called|named|in|the|to|my|an?|income|expenses?|section|new|custom|for|category)\b'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()).where((n) => n.isNotEmpty).firstOrNull;
      if (hit == null) return 'What should the category be called? For example: "Create a category called Pets".';
      return call('create_category', {
        'name': hit.split(' ').map((w) => w[0].toUpperCase() + w.substring(1)).join(' '),
        'kind': has('income') ? 'income' : 'expense',
      });
    }

    // Goals.
    if (has('goal|goals|saving for|save for')) {
      final goal = v.goals.where((g) => t.contains(g.toLowerCase())).firstOrNull;
      if (amount != null && has('add|put|contribute|deposit|set aside')) {
        if (v.goals.isEmpty) return 'You have no savings goals yet. Say, for example, "Create a goal of 100,000 for a new laptop".';
        final g = goal ?? (v.goals.length == 1 ? v.goals.first : null);
        return g == null ? 'Which goal is that for: ${v.goals.join(', ')}?' : call('contribute_to_goal', {'goal': g, 'amount': amount});
      }
      if (amount != null && has('create|new|start|set|make|save|saving')) {
        final m = RegExp(r'\b(?:for|called|named)\s+(?:an?\s+|my\s+|the\s+)?([a-z][a-z ]{1,30}?)(?=\s+(?:by|of|with|goal|target|before)\b| \d| $)').firstMatch(t);
        if (m == null) return 'What should the goal be called? For example: "Create a goal of ${formatMoney(toMinor(amount), symbol: false)} for a new laptop".';
        final n = m[1]!.trim();
        return call('create_savings_goal', {'name': n[0].toUpperCase() + n.substring(1), 'target_amount': amount});
      }
      return call('get_savings_goals', {'name': goal});
    }

    // Affordability comes before recording: "can I spend 5,000 today?"
    if (amount != null && has('afford|can i spend|can i buy|should i buy|should i spend')) {
      return call('check_affordability', {'amount': amount, 'category': category});
    }

    // Budgets.
    if (has('budget|budgets|limit|limits')) {
      if (amount != null && !has('how much|left|remaining')) {
        final verb = has('increase|decrease|raise|lower|reduce|change|update');
        final per = has('weekly|a week|per week') ? 'weekly' : has('yearly|annual|a year') ? 'yearly' : null;
        if (verb) return call('update_budget', {'amount': amount, 'category': category});
        return call('create_budget', {'amount': amount, 'category': category, 'period': per});
      }
      return call('get_budget_status', {'category': has('left|remaining|exceeded|over|all') && category == null ? null : category});
    }

    // Editing and deleting need the transaction's id, so find it first. See [_finishEdit].
    if (_editIntent(t) != null) {
      if (has('last|latest|recent')) {
        return call('get_transaction_history', {'sort': 'newest', 'limit': 1, 'type': has('income') ? 'income' : has('expense') ? 'expense' : null});
      }
      final m = RegExp(r'\b(?:delete|remove|change|update|edit|correct)\s+(?:the\s+|my\s+)?(.+?)(?=\s+(?:to|expense|transaction|entry|income)\b|\s*$)').firstMatch(t);
      final words = m?[1]?.trim();
      if (words == null || RegExp(r'^(expense|transaction|entry|income|it|that)$').hasMatch(words)) {
        return 'Which transaction do you mean? You can say "delete my last expense" or name it, such as "delete the lunch expense".';
      }
      return call('search_transactions', {'query': words, 'limit': 5});
    }

    // Recording.
    final transfer = (has('transfer|transferred') || has('move|moved|send') && has('to|from'));
    final spend = has(_spendWords) && !has('gave me|sent me|given me');
    final earn = has(_earnWords);
    final record = has('add|record|log|save|note|enter');
    if (!(question && !record) && _amounts(t).length > 1) {
      final list = _split(message, v);
      if (list.length > 1) return call('create_transactions', {'transactions': list});
    }
    if (amount != null && !(question && !record) && (transfer || spend || earn || record)) {
      final date = _date(t);
      if (transfer) {
        final from = _account(RegExp(r'\bfrom (.+?)(?= to | on | yesterday| today| $)').firstMatch(t)?[1], v.accounts);
        final to = _account(RegExp(r'\bto (.+?)(?= from | on | yesterday| today| $)').firstMatch(t)?[1], v.accounts);
        if (from == null || to == null) {
          return 'Which accounts is that transfer between? Your accounts are ${v.accounts.join(', ')}. '
              'For example: "Transfer ${formatMoney(toMinor(amount), symbol: false)} from ${v.accounts.first} to ${v.accounts.last}".';
        }
        return call('create_transaction', {'type': 'transfer', 'amount': amount, 'account': from, 'to_account': to, 'date': date});
      }
      final refund = has('refund|refunded');
      final income = !refund && !has('spent|paid|bought') && (earn || _find(t, const [], _incomeKeywords) != null) && !spend;
      final cat = income ? _find(t, v.incomeCategories, _incomeKeywords) : category;
      final account = v.accounts.where((a) => t.contains(' ${a.toLowerCase()} ')).firstOrNull;
      final about = _description(t);
      // Nothing fits, but the user said what it was: offer that as a new category.
      if (cat == null && about != null && about.split(' ').length <= 2) {
        return call('create_transaction', {
          'type': refund ? 'refund' : income ? 'income' : 'expense', 'amount': amount, 'category': about, 'new_category': true, 'account': account, 'date': date,
        });
      }
      if (cat == null) {
        final options = income ? v.incomeCategories : v.expenseCategories;
        return 'What was the ${formatMoney(toMinor(amount))} for? Tell me again with a category, for example '
            '"${income ? 'Received' : 'I spent'} ${formatMoney(toMinor(amount), symbol: false)} ${income ? 'from' : 'on'} ${options.firstOrNull?.toLowerCase() ?? 'food'}".';
      }
      return call('create_transaction', {
        'type': refund ? 'refund' : income ? 'income' : 'expense',
        'amount': amount, 'category': cat, 'account': account, 'date': date, 'description': _description(t),
      });
    }
    if (has('spent|paid|bought|add|record|transfer') && !question && amount == null) {
      return 'How much was it? For example: "I spent 500 on lunch".';
    }

    // Questions.
    if (has('compare|compared|comparison|versus|vs')) {
      final weekly = has('week|weeks');
      final yearly = has('year|years');
      return call('compare_financial_periods', {
        'period': weekly ? 'this_week' : yearly ? 'this_year' : 'this_month',
        'compare_to': weekly ? 'last_week' : yearly ? 'last_year' : 'last_month',
        'category': category,
      });
    }
    if (has('health|healthy') && !has('spend|spent|healthcare')) return call('get_financial_health');
    if (has('overspending|overspend|insight|insights|unusual|pattern|patterns|advice|suggest|suggestion|suggestions|tips|improve')) {
      return call(has('overspending|overspend') ? 'get_budget_status' : 'get_financial_insights');
    }
    if (has('forecast|predict|prediction|expect|expected|end of (?:the )?month|will i|can i save|could i save')) return call('get_spending_forecast');
    if (has('subscription|subscriptions|recurring|upcoming|scheduled|due') && !has('spend|spent')) return call('get_recurring_transactions');
    if (has('biggest|largest|highest|top') && has('expense|expenses|transaction|transactions|purchase|purchases')) {
      return call('get_transaction_history', {...(period ?? {'period': 'this_month'}), 'sort': 'largest', 'limit': _count(t) ?? 5});
    }
    if (has('latest|recent|last') && has('transaction|transactions|expense|expenses|entries|purchases')) {
      return call('get_transaction_history', {'sort': 'newest', 'limit': _count(t) ?? 5});
    }
    if (has('which category|where does|where do|where did|most of my|categories|breakdown')) return call('get_category_spending', {...?period});
    if (has('savings rate')) return call('calculate_savings_rate', {...?period});
    if (has('save|saved|savings') && !has('goal')) return call('calculate_savings_rate', {...?period});
    if (has('balance|balances|how much money|money do i have|accounts')) return call('get_total_balance');
    if (category != null && has('spend|spent|spending|expense|expenses|much|on|cost')) {
      return call('get_category_spending', {...?period, 'category': category});
    }
    if (has('earn|earned|income|make|made|receive|received')) return call('get_monthly_income', {...?period});
    if (has('spend|spent|spending|expense|expenses|average')) return call('get_monthly_expenses', {...?period});
    final search = RegExp(r'\b(?:search|find|look for)\s+(?:for\s+|my\s+)?(.+) $').firstMatch(t);
    if (search != null) return call('search_transactions', {'query': search[1]!.replaceAll(RegExp(r'\b(transactions?|expenses?)\b'), '').trim()});

    return 'I can answer questions such as "How much did I spend on food this month?", check budgets and goals, or record '
        'something like "I spent 500 on lunch". Could you put that another way?';
  }

  /// Every amount with its position, ignoring dates and counts.
  static List<(int, int, num)> _amounts(String t) {
    // Blanked out rather than removed, so positions stay true.
    String blank(Match m) => ' ' * m[0]!.length;
    // Dates and counts are not amounts.
    final cleaned = t
        .replaceAllMapped(RegExp(r'\b\d{4}-\d{2}-\d{2}\b'), blank)
        .replaceAllMapped(RegExp(r'\b(?:on )?\d{1,2}(?:st|nd|rd|th)?\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b'), blank)
        .replaceAllMapped(RegExp(r'\b\d+ (?:days?|weeks?|months?|years?)\b'), blank)
        .replaceAllMapped(RegExp(r'\b(?:last|latest|top|biggest|largest|recent)\s+\d{1,2}\b'), blank);
    final all = [for (final m in _money.allMatches(cleaned)) (m, parseAmount(m[0]!))].where((x) => x.$2 != null).toList();
    // In "2 burgers for 500" the 2 is a count.
    final big = all.where((x) => x.$2! >= 1000 || x.$1[1] != null || x.$1[2] != null).toList();
    return [for (final (m, minor) in big.isEmpty ? all : big) (m.start, m.end, minor! % 100 == 0 ? minor ~/ 100 : minor / 100)];
  }

  static num? _amount(String t) => _amounts(t).firstOrNull?.$3;

  static final _money = RegExp(r'(?<![\w.])(rs\.? ?|pkr ?)?\d[\d,]*(?:\.\d+)?(?: ?(k|thousand|hazar|lakhs?|lacs?|crores?|million)\b)?');
  static const _spendWords = 'spent|spend|paid|pay|bought|buy|expense|cost|gave|give|ate|eat|drank|had|ordered|lent|donated|repaid';
  static const _earnWords = 'received|earned|got paid|income|salary|bonus|got|gave me|sent me|borrowed|sold';

  /// Breaks "I got 30,000 salary, gave 15,000 rent and ate a shawarma of 200"
  /// into one entry for every amount.
  List<Map<String, dynamic>> _split(String message, AssistantVocabulary v) {
    final parts = <String>[];
    var waiting = '';
    for (final raw in message.toLowerCase().split(RegExp(r'\s+(?:and|then|also|plus)\s+|,(?!\d)|[;\n]|\.(?!\d)'))) {
      final p = _clean(raw).trim();
      if (p.isEmpty) continue;
      final amounts = _amounts(' $p ');
      if (amounts.isEmpty) {
        // "bought shoes" leads into the next amount; "tea" belongs to the last one.
        if (parts.isNotEmpty && !RegExp('\\b(?:$_spendWords|$_earnWords)\\b').hasMatch(p)) {
          parts.last = '${parts.last} $p';
        } else {
          waiting = '$waiting $p';
        }
        continue;
      }
      final text = ' $waiting $p ';
      waiting = '';
      final at = _amounts(text);
      // "rent 15000 food 2000" ends each entry with its amount; "15000 rent 2000 food" starts with it.
      final leads = RegExp(r'^\W*(?:(?:i|we|my|it|like|that|as|for|on|to|a|the|' '$_spendWords|$_earnWords' r')\b\W*)*$').hasMatch(text.substring(0, at.first.$1));
      for (var i = 0; i < at.length; i++) {
        final start = i == 0 ? 0 : leads ? at[i].$1 : at[i - 1].$2;
        final end = i == at.length - 1 ? text.length : leads ? at[i + 1].$1 : at[i].$2;
        parts.add(text.substring(start, end).trim());
      }
    }
    final out = <Map<String, dynamic>>[];
    final day = _date(_clean(message));
    var income = false;
    for (final p in parts) {
      final t = _clean(p);
      bool has(String w) => RegExp('\\b(?:$w)\\b').hasMatch(t);
      final amount = _amount(t);
      if (amount == null) continue;
      final spentOn = _find(t, v.expenseCategories, _keywords), from = _find(t, v.incomeCategories, _incomeKeywords);
      final toMe = has('gave me|sent me|given me|borrowed|sold|received|earned|income|salary|pocket money');
      if (toMe) {
        income = true;
      } else if (has(_spendWords)) {
        income = false;
      } else if (has('got')) {
        income = from != null || spentOn == null;
      } else if (spentOn != null && from == null) {
        income = false;
      }
      final refund = has('refund|refunded');
      final about = _about(t);
      final account = v.accounts.where((a) => t.contains(' ${a.toLowerCase()} ')).firstOrNull;
      final cat = income && !refund ? from : spentOn;
      final make = cat == null && about != null && about.split(' ').length <= 2;
      out.add({
        'type': refund ? 'refund' : income ? 'income' : 'expense', 'amount': amount, 'category': cat ?? (make ? about : 'Other'),
        if (make) 'new_category': true, 'account': ?account, 'date': ?(_date(t) ?? day), 'description': ?about,
      });
    }
    return out;
  }

  /// What is left of a clause once amounts and filler words are taken off its ends.
  static String? _about(String t) {
    var s = t;
    for (final (start, end, _) in _amounts(t).reversed) {
      s = s.replaceRange(start, end, ' ');
    }
    s = s.replaceAll(RegExp(r'\b(rupees?|rs|pkr|yesterday|today|last night|this morning)\b'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final filler = RegExp('^(?:(?:\\d+|i|we|he|she|they|it|its|like|that|this|so|have|has|was|were|is|then|also|just|me|myself|please|add|record|out|worth|of|for|on|to|from|in|as|with|my|the|a|an|some|$_spendWords|got|received|earned|sent)\\b ?)+');
    s = s.replaceFirst(filler, '').replaceFirst(RegExp(r'(?: ?\b(?:i|it|of|for|on|to|from|in|as|with|my|the|a|an|and|worth|out|was|is|cost))+$'), '').trim();
    if (s.isEmpty) return null;
    if (s.length > 60) s = s.substring(0, 60).trim();
    return s[0].toUpperCase() + s.substring(1).replaceAll(RegExp(r'\bi\b'), 'I');
  }

  static int? _count(String t) {
    const words = {'three': 3, 'five': 5, 'ten': 10, 'seven': 7, 'two': 2, 'four': 4, 'six': 6, 'eight': 8};
    final n = RegExp(r'\b(\d{1,2})\b').firstMatch(t);
    if (n != null) return int.parse(n[1]!).clamp(1, 20);
    return words.entries.where((e) => t.contains(' ${e.key} ')).firstOrNull?.value;
  }

  static const _monthNames = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

  Map<String, dynamic>? _period(String t) {
    for (final (pattern, name) in const [
      (r'today', 'today'), (r'yesterday', 'yesterday'), (r'this week', 'this_week'), (r'(?:last|previous) week', 'last_week'),
      (r'this month', 'this_month'), (r'(?:last|previous) month', 'last_month'), (r'this quarter', 'this_quarter'),
      (r'this year', 'this_year'), (r'(?:last|previous) year', 'last_year'), (r'(?:last|past) (?:30 days|thirty days)', 'last_30_days'),
      (r'(?:last|past) (?:90 days|3 months|three months)', 'last_90_days'),
    ]) {
      if (RegExp('\\b$pattern\\b').hasMatch(t)) return {'period': name};
    }
    final m = RegExp(r'\b(?:in|for|during|about) (jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b(?: (\d{4}))?').firstMatch(t);
    if (m != null) {
      final now = _now();
      final month = _monthNames.indexOf(m[1]!) + 1;
      final year = m[2] != null ? int.parse(m[2]!) : (month > now.month ? now.year - 1 : now.year);
      return {'period': 'custom', 'start_date': toDay(DateTime(year, month)), 'end_date': toDay(DateTime(year, month + 1, 0))};
    }
    return null;
  }

  String? _date(String t) {
    final now = _now();
    if (t.contains(' day before yesterday ')) return toDay(addDays(now, -2));
    if (t.contains(' yesterday ')) return toDay(addDays(now, -1));
    final iso = RegExp(r'\b\d{4}-\d{2}-\d{2}\b').firstMatch(t);
    if (iso != null) return iso[0];
    final ago = RegExp(r'\b(\d{1,3}) days? ago\b').firstMatch(t);
    if (ago != null) return toDay(addDays(now, -int.parse(ago[1]!)));
    const days = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];
    final w = RegExp('\\b(?:last|on) (${days.join('|')})\\b').firstMatch(t);
    if (w != null) {
      final back = (now.weekday - 1 - days.indexOf(w[1]!) + 7) % 7;
      return toDay(addDays(now, -(back == 0 ? 7 : back)));
    }
    final d = RegExp('\\b(\\d{1,2})(?:st|nd|rd|th)? (${_monthNames.join('|')})[a-z]*\\b').firstMatch(t);
    if (d != null) {
      final month = _monthNames.indexOf(d[2]!) + 1;
      var date = DateTime(now.year, month, int.parse(d[1]!));
      if (date.isAfter(now)) date = DateTime(now.year - 1, month, int.parse(d[1]!));
      return toDay(date);
    }
    return null;
  }

  static String? _find(String t, List<String> names, Map<String, String> keywords) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final plain = ' ${norm(t)} ';
    for (final n in [...names]..sort((a, b) => b.length - a.length)) {
      if (norm(n) != 'other' && plain.contains(' ${norm(n)} ')) return n;
    }
    // The word nearest the end usually says what the money was for.
    var best = -1;
    String? found;
    keywords.forEach((cat, words) {
      if (names.isNotEmpty && !names.contains(cat)) return;
      for (final w in words.split(' ')) {
        final at = math.max(plain.lastIndexOf(' $w '), plain.lastIndexOf(' ${w}s '));
        if (at > best) {
          best = at;
          found = cat;
        }
      }
    });
    return found;
  }

  static String? _account(String? phrase, List<String> accounts) {
    if (phrase == null) return null;
    final p = phrase.replaceAll(RegExp(r'\b(my|the|account|wallet)\b'), '').trim();
    if (p.isEmpty) return null;
    final hits = accounts.where((a) => a.toLowerCase().contains(p) || p.contains(a.toLowerCase())).toList();
    return hits.length == 1 ? hits.first : null;
  }

  static String? _description(String t) {
    final m = RegExp(r'\b(?:on|for)\s+(?:my\s+|a\s+|an\s+|the\s+)?([a-z][a-z &-]{1,40}?)(?=\s+(?:yesterday|today|on|from|with|using|by|in|last|\d)|\s*$)').firstMatch(t);
    final s = m?[1]?.trim();
    return s == null || s.isEmpty ? null : s[0].toUpperCase() + s.substring(1);
  }

  // ------------------------------------------------------------------ wording

  static String _m(Object? v) => formatMoney(toMinor(v as num));

  /// "in March 2026", "on 5 Mar 2026", "from 9 Mar to 15 Mar 2026".
  static String _in(Object? period) {
    final p = period as String;
    if (p.contains(' – ')) return 'from ${p.replaceFirst(' – ', ' to ')}';
    return RegExp(r'^\d+ ').hasMatch(p) ? 'on $p' : 'in $p';
  }

  static String _p(Object? v) {
    final n = v as num;
    return '${n % 1 == 0 ? n.toInt() : n}%';
  }

  static String _describe(ToolResult r) {
    final d = r.result;
    if (d['error'] != null) {
      return (d['error'] as String).replaceAll(RegExp(r'\s*(Ask the user|Offer to|Search for)[^.]*\.'), '').trim();
    }
    String list(Iterable<String> items) => items.map((s) => '• $s').join('\n');
    List<Map<String, dynamic>> maps(String k) => [for (final x in d[k] as List? ?? const []) (x as Map).cast<String, dynamic>()];
    String txLine(Map<String, dynamic> t) =>
        '${t['date']}: ${t['description'] ?? t['category'] ?? t['type']}, ${formatMoney(toMinor(t['amount'] as num), currency: t['currency'] as String)}'
        '${t['description'] != null && t['category'] != null ? ' (${t['category']})' : ''}';

    switch (r.call.name) {
      case 'get_total_balance':
        return 'Your total balance is ${_m(d['total_balance_pkr'])}.'
            '${d['set_aside_for_goals_pkr'] == null ? '' : ' Of that, ${_m(d['set_aside_for_goals_pkr'])} is set aside for goals.'}\n\n'
            '${list(maps('accounts').map((a) => '${a['name']}: ${formatMoney(toMinor(a['balance'] as num), currency: a['currency'] as String)}'))}';
      case 'get_monthly_income':
        if (d['income_pkr'] == 0) return 'No income is recorded for ${d['period']}.';
        return 'You received ${_m(d['income_pkr'])} ${_in(d['period'])}.\n\n'
            '${list(maps('sources').map((s) => '${s['category']}: ${_m(s['amount_pkr'])}'))}';
      case 'get_monthly_expenses':
        return 'You spent ${_m(d['expenses_pkr'])} ${_in(d['period'])}, about ${_m(d['daily_average_pkr'])} a day.'
            '${d['income_pkr'] == 0 ? '' : ' Against income of ${_m(d['income_pkr'])}, that leaves ${_m(d['net_savings_pkr'])}.'}';
      case 'calculate_savings_rate':
        if (d['savings_rate_percent'] == null) {
          return 'There is no income recorded for ${d['period']}, so I can\'t work out savings. You spent ${_m(d['expenses_pkr'])}.';
        }
        return (d['net_savings_pkr'] as num) >= 0
            ? 'You kept ${_m(d['net_savings_pkr'])} ${_in(d['period'])}: income of ${_m(d['income_pkr'])} less expenses of ${_m(d['expenses_pkr'])}. That is a savings rate of ${_p(d['savings_rate_percent'])}.'
            : 'You spent ${_m(-(d['net_savings_pkr'] as num))} more than you received ${_in(d['period'])}: ${_m(d['expenses_pkr'])} out against ${_m(d['income_pkr'])} in.';
      case 'get_category_spending':
        if (d['category'] != null) {
          return 'You spent ${_m(d['spent_pkr'])} on ${d['category']} ${_in(d['period'])}'
              '${d['share_of_expenses_percent'] == null || d['spent_pkr'] == 0 ? '' : ', ${_p(d['share_of_expenses_percent'])} of everything you spent'}.';
        }
        final c = maps('categories');
        if (c.isEmpty) return 'No spending is recorded for ${d['period']}.';
        return 'Most of your money went on ${c.first['category']}: ${_m(c.first['spent_pkr'])} of ${_m(d['total_expenses_pkr'])} ${_in(d['period'])}.\n\n'
            '${list(c.take(5).map((x) => '${x['category']}: ${_m(x['spent_pkr'])}${x['share_percent'] == null ? '' : ' (${_p(x['share_percent'])})'}'))}';
      case 'get_transaction_history':
        final t = maps('transactions');
        if (t.isEmpty) return 'I found no transactions${d['period'] == null ? '' : ' for ${d['period']}'}.';
        return '${d['sorted_by'] == 'largest' ? 'Your largest expenses' : 'Your latest transactions'}${d['period'] == null ? '' : ' ${_in(d['period'])}'}:\n\n${list(t.map(txLine))}';
      case 'search_transactions':
        final t = maps('transactions');
        if (t.isEmpty) return 'Nothing matches "${d['query']}".';
        return '${d['matches']} match${d['matches'] == 1 ? '' : 'es'} for "${d['query']}", with ${_m(d['total_expenses_pkr'])} spent in total:\n\n${list(t.map(txLine))}';
      case 'compare_financial_periods':
        final cat = d['category'];
        final now = d[cat == null ? 'expenses_pkr' : 'spent_pkr'] as num;
        final before = d[cat == null ? 'earlier_expenses_pkr' : 'earlier_spent_pkr'] as num;
        final diff = d['difference_pkr'] as num;
        final pct = (d['expense_change_percent'] ?? d['change_percent']) as num?;
        return 'You spent ${_m(now)}${cat == null ? '' : ' on $cat'} ${_in(d['period'])}, against ${_m(before)} ${_in(d['compare_to'])}. '
            '${diff == 0 ? 'That is the same.' : 'That is ${_m(diff.abs())} ${diff > 0 ? 'more' : 'less'}${pct == null ? '' : ' (${_p(pct.abs())})'}.'}'
            '${cat != null ? '' : ' Net savings went from ${_m(d['earlier_net_savings_pkr'])} to ${_m(d['net_savings_pkr'])}.'}'
            '${d['note'] == null ? '' : '\n\n${d['note']}'}';
      case 'get_budget_status':
        final b = maps('budgets');
        if (b.isEmpty) return '${d['note']} You can say "Create a monthly food budget of 15,000".';
        final over = b.where((x) => x['status'] == 'exceeded').length;
        return '${over == 0 ? 'You are within every budget.' : 'You have gone over $over of ${b.length} budget${b.length == 1 ? '' : 's'}.'}\n\n'
            '${list(b.map((x) => (x['remaining_pkr'] as num) >= 0 ? '${x['name']}: ${_m(x['remaining_pkr'])} left of ${_m(x['limit_pkr'])}, about ${_m(x['suggested_daily_limit_pkr'])} a day' : '${x['name']}: ${_m(-(x['remaining_pkr'] as num))} over the ${_m(x['limit_pkr'])} limit'))}';
      case 'check_affordability':
        final b = maps('budgets');
        final amount = _m(d['amount_pkr']);
        final lines = list(b.map((x) => (x['remaining_after_pkr'] as num) >= 0
            ? '${x['name']}: ${_m(x['remaining_after_pkr'])} would be left for ${x['days_left']} day${x['days_left'] == 1 ? '' : 's'}'
            : '${x['name']}: this would go ${_m(-(x['remaining_after_pkr'] as num))} over'));
        if (d['within_balance'] == false) {
          return '$amount is more than your free balance of ${_m(d['free_balance_pkr'])}.${b.isEmpty ? '' : '\n\n$lines'}';
        }
        if (b.isEmpty) return 'You have ${_m(d['free_balance_pkr'])} free, so $amount is covered. No budget applies to it, so I can only compare it with your balance.';
        return '${d['within_budgets'] == true ? 'Yes, $amount fits within your budgets.' : 'Not without going over budget.'}\n\n$lines';
      case 'get_savings_goals':
        final g = maps('goals');
        if (g.isEmpty) return '${d['note']} You can say "Create a goal of 100,000 for a new laptop".';
        return list(g.map((x) => '${x['name']}: ${_m(x['saved_pkr'])} of ${_m(x['target_pkr'])} (${_p(x['progress_percent'])})'
            '${x['needed_per_day_pkr'] == null ? '' : '. Save ${_m(x['needed_per_day_pkr'])} a day to finish by ${x['target_date']}'}'));
      case 'get_recurring_transactions':
        final x = maps('recurring');
        if (x.isEmpty) return d['note'] as String;
        return 'Your scheduled payments:\n\n${list(x.map((i) => '${i['name']}: ${_m(i['amount'])}, ${(i['schedule'] as String).toLowerCase()}, ${i['next_due'] == null ? 'paused' : 'next on ${i['next_due']}'}'))}';
      case 'get_spending_forecast':
        return 'This is an estimate based on your past spending, with ${d['confidence']} confidence.\n\n${list([
              'Expected expenses this month: ${_m(d['expected_month_expenses_pkr'])}',
              'Expected savings this month: ${_m(d['expected_month_savings_pkr'])}',
              'Expected balance at month end: ${_m(d['expected_end_balance_pkr'])}',
            ])}';
      case 'get_financial_insights':
        final i = maps('insights');
        if (i.isEmpty) return d['note'] as String;
        return 'Here is what stands out:\n\n${list(i.take(4).map((x) => '${x['title']}. ${x['detail'] ?? ''}'))}';
      case 'get_financial_health':
        if (d['score'] == null) return d['note'] as String;
        return 'Your financial health score is ${d['score']} out of 100: ${(d['rating'] as String).toLowerCase()}.\n\n'
            '${list(maps('parts').map((p) => '${p['name']}: ${p['score']} of ${p['out_of']}. ${p['detail']}'))}';
    }
    return 'Done.';
  }
}
