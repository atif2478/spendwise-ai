import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:spendwise_ai/ai/agent.dart';
import 'package:spendwise_ai/ai/ai_config.dart';
import 'package:spendwise_ai/ai/ai_provider.dart';
import 'package:spendwise_ai/ai/gemini_provider.dart';
import 'package:spendwise_ai/ai/number_guard.dart';
import 'package:spendwise_ai/ai/tools.dart';
import 'package:spendwise_ai/domain/models.dart';
import 'package:test/test.dart';

import 'support/test_app.dart';

void main() {
  late TestApp app;
  late int chat;
  setUp(() async {
    app = await TestApp.create();
    chat = await app.s.chat.create('Test', app.now);
    await app.add('+Salary', 100000, DateTime(2026, 3, 1), type: TxType.income, account: app.bank);
    await app.add('Food & Dining', 5000, DateTime(2026, 3, 5), text: 'Dinner');
    await app.add('Food & Dining', 3000, DateTime(2026, 3, 12), text: 'Lunch');
    await app.add('Food & Dining', 6000, DateTime(2026, 2, 12));
    await app.add('Transportation', 900, DateTime(2026, 3, 10));
  });
  tearDown(() => app.s.db.close());

  Future<ChatMessage> ask(String text, {AiProvider? provider}) async {
    await app.s.chat.add(chat, ChatMessage(fromUser: true, text: text), app.now);
    final events = await app.agent(provider).respond(chat).toList();
    return (events.last as AgentReply).message;
  }

  PendingAction action(ChatMessage m) => PendingAction((m.payload['action'] as Map).cast<String, dynamic>());
  Future<int> count() async => (await app.s.transactions.totals(TxFilter())).count;

  group('questions answered from real records', () {
    final cases = {
      'How much did I spend on food this month?': 'PKR 8,000 on Food & Dining in March 2026',
      'How much did I spend this month?': 'PKR 8,900',
      'Where does most of my money go?': 'Food & Dining: PKR 8,000',
      'Compare my spending with last month.': 'PKR 2,900 more',
      'What were my five biggest expenses?': 'Dinner, PKR 5,000',
      'How much did I save this year?': 'savings rate',
      'How much did I spend on transportation last week?': 'PKR 900 on Transportation from 9 Mar to 15 Mar 2026',
      'Show me my latest transactions': 'Lunch',
      'What is my balance?': 'PKR 85,100',
      'Analyze my financial health': 'out of 100',
      'How much can I save this month?': 'estimate',
      'How much budget do I have left?': 'No budgets',
      'How much did I spend on food in February?': 'PKR 6,000',
      'Am I overspending?': 'No budgets',
    };
    cases.forEach((q, expected) => test(q, () async => expect((await ask(q)).text, contains(expected))));

    test('follow-up keeps the topic', () async {
      await ask('How much did I spend on food this month?');
      expect((await ask('What about last month?')).text, contains('PKR 6,000 on Food & Dining in February 2026'));
      expect((await ask('and transportation?')).text, contains('Transportation in February 2026'));
    });
    test('affordability checks budgets', () async {
      await app.s.budgets.save(const Budget(name: 'Overall spending', limitMinor: 1200000));
      expect((await ask('Can I afford to spend 5,000 PKR today without exceeding my budget?')).text, contains('Not without going over'));
      expect((await ask('Can I spend 1,000 today?')).text, contains('Yes'));
    });
  });

  group('changes need approval', () {
    test('expense is previewed, saved once, then undone', () async {
      final before = await count();
      final m = await ask('I spent 500 rupees on lunch.');
      final f = Map.fromEntries(action(m).fields.map((x) => MapEntry(x.$1, x.$2)));
      expect(f, containsPair('Amount', 'PKR 500'));
      expect(f, containsPair('Category', 'Food & Dining'));
      expect(await count(), before);
      final agent = app.agent();
      await agent.approve(m.id);
      await expectLater(agent.approve(m.id), throwsA(anything));
      expect(await count(), before + 1);
      await agent.undo(m.id);
      expect(await count(), before);
    });
    test('cancelled actions can never run', () async {
      final m = await ask('Record 2,000 rupees for fuel yesterday.');
      expect(action(m).fields, contains(('Date', 'Yesterday')));
      final agent = app.agent();
      await agent.cancel(m.id);
      await expectLater(agent.approve(m.id), throwsA(anything));
    });
    test('salary, transfer and budgets are understood', () async {
      expect(action(await ask('Add 50,000 rupees as my salary.')).fields, containsAll([('Type', 'Income'), ('Category', 'Salary')]));
      final t = action(await ask('Transfer 5,000 rupees from cash to my bank account.'));
      expect(t.fields, containsAll([('From', 'Cash'), ('To', 'Bank Account')]));
      final m = await ask('Create a monthly food budget of 15,000 PKR.');
      expect(action(m).fields, containsAll([('Budget', 'Food & Dining'), ('Limit', 'PKR 15,000')]));
      await app.agent().approve(m.id);
      expect(action(await ask('Increase my food budget to 20,000')).fields, contains(('New limit', 'PKR 20,000')));
      expect(action(await ask('Set my transportation limit to 5,000.')).tool, 'create_budget');
    });
    test('unclear requests get a question, not a record', () async {
      expect((await ask('I spent 700')).payload['action'], isNull);
      expect((await ask('Transfer 500')).text, contains('Which accounts'));
      expect((await ask('I bought lunch')).text, contains('How much'));
    });
    test('delete and edit find the transaction first', () async {
      final m = await ask('Delete the dinner expense');
      expect(action(m).tool, 'delete_transaction');
      final before = await count();
      final agent = app.agent();
      await agent.approve(m.id);
      expect(await count(), before - 1);
      await agent.undo(m.id);
      expect(await count(), before);
      final e = await ask('Change my last expense to 3,500');
      expect(action(e).fields, contains(('Amount', 'PKR 3,000 → PKR 3,500')));
    });
    test('goals', () async {
      final m = await ask('Create a goal of 100,000 for a new laptop');
      expect(action(m).fields, contains(('Goal', 'New laptop')));
      await app.agent().approve(m.id);
      expect(action(await ask('Add 5,000 to my new laptop goal')).tool, 'contribute_to_goal');
    });
  });

  group('several transactions in one message', () {
    List<(Object?, Object?)> rows(ChatMessage m) =>
        [for (final x in action(m).items) (x['label'], '${x['amount']} | ${(x['detail'] as String).split(' · ').first}')];

    test('salary, rent, debt and shawarma', () async {
      final before = await count();
      final m = await ask('I got 30,000 salary and I spent it like that I gave 15,000 rent and 4,000 to the debt I owe to my friend and ate a shawarma of 200 rupees');
      expect(rows(m), [
        ('Salary', '+PKR 30,000 | Salary'),
        ('Rent', '-PKR 15,000 | Rent'),
        ('Debt I owe to my friend', '-PKR 4,000 | Debt & Loans'),
        ('Shawarma', '-PKR 200 | Food & Dining'),
      ]);
      expect(action(m).fields, [('Income', 'PKR 30,000'), ('Spending', 'PKR 19,200')]);
      expect(await count(), before);
      final agent = app.agent();
      await agent.approve(m.id);
      expect(await count(), before + 4);
      await agent.undo(m.id);
      expect(await count(), before);
    });
    final cases = {
      'rent 15000, food 2000, petrol 3000': ['-PKR 15,000 | Rent', '-PKR 2,000 | Food & Dining', '-PKR 3,000 | Fuel'],
      'I spent 500 on lunch and tea and 200 on the bus': ['-PKR 500 | Food & Dining', '-PKR 200 | Transportation'],
      'Bought 2 burgers for 600 and gave 1k to charity': ['-PKR 600 | Food & Dining', '-PKR 1,000 | Charity'],
      'My father gave me 5,000 pocket money. I paid 1,200 for internet': ['+PKR 5,000 | Pocket Money', '-PKR 1,200 | Internet'],
      'I paid 15000 rent 2000 groceries 300 rickshaw': ['-PKR 15,000 | Rent', '-PKR 2,000 | Groceries', '-PKR 300 | Rickshaw'],
    };
    cases.forEach((q, expected) => test(q, () async => expect(rows(await ask(q)).map((r) => r.$2), expected)));

    test('one item can be left out before approving', () async {
      final before = await count();
      final m = await ask('rent 15000, food 2000');
      final agent = app.agent();
      await agent.removeItem(m.id, 0);
      await agent.approve(m.id);
      expect(await count(), before + 1);
    });
    test('separate calls from a model become one batch', () async {
      Map<String, dynamic> call(String cat, int n) => {'functionCall': {'id': cat, 'name': 'create_transaction', 'args': {'type': 'expense', 'amount': n, 'category': cat}}};
      final p = GeminiProvider(const AiConfig(apiKey: 'k'), client: MockClient((_) async => http.Response(
          'data: ${jsonEncode({'candidates': [{'content': {'parts': [call('Rent', 5), call('Fuel', 6)]}, 'finishReason': 'STOP'}]})}\n\n', 200)));
      expect(action(await ask('x', provider: p)).items.length, 2);
    });
    test('a bad item saves nothing', () async {
      final before = await count();
      final r = await app.tools.run(const ToolCall('1', 'create_transactions', {'transactions': [
        {'type': 'expense', 'amount': 5, 'category': 'Rent'}, {'type': 'expense', 'amount': 5, 'category': 'Yachts'}]}));
      expect(r.data['error'], contains('Transaction 2'));
      expect(await count(), before);
    });
  });

  group('new categories', () {
    test('the assistant can make one, and undo removes it', () async {
      Future<bool> exists() async => (await app.s.categories.all()).any((c) => c.name == 'Pottery');
      final m = await ask('I spent 900 on pottery');
      expect(action(m).fields, contains(('Category', 'Pottery (new category)')));
      expect(await exists(), isFalse);
      final agent = app.agent();
      await agent.approve(m.id);
      expect(await exists(), isTrue);
      await agent.undo(m.id);
      expect(await exists(), isFalse);
    });
    test('can be asked for directly', () async {
      expect(action(await ask('Create a category called Pets')).fields, contains(('Name', 'Pets')));
      expect(action(await ask('add a tuition fees category in the income section')).fields, containsAll([('Name', 'Tuition Fees'), ('Used for', 'Income')]));
    });
    test('pocket money is income', () async {
      expect(action(await ask('My father gave me 5,000 pocket money')).fields, containsAll([('Type', 'Income'), ('Category', 'Pocket Money')]));
    });
  });

  group('tool validation', () {
    Future<Object?> error(String name, Map<String, dynamic> args) async =>
        (await app.tools.run(ToolCall('1', name, args))).data['error'];
    test('rejects wrong, missing and invented arguments', () async {
      expect(await error('drop_table', {}), contains('Unknown tool'));
      expect(await error('create_transaction', {'type': 'expense'}), contains('Missing "amount"'));
      expect(await error('create_transaction', {'type': 'expense', 'amount': '500'}), contains('must be a number'));
      expect(await error('create_transaction', {'type': 'expense', 'amount': -5, 'category': 'Rent'}), contains('greater than zero'));
      expect(await error('create_transaction', {'type': 'expense', 'amount': 5, 'category': 'Yachts'}), contains('no category called'));
      expect(await error('create_transaction', {'type': 'expense', 'amount': 5, 'category': 'Rent', 'date': '2026-02-30'}), contains('real date'));
      expect(await error('create_transaction', {'type': 'expense', 'amount': 5, 'category': 'Rent', 'date': '2027-01-01'}), contains('future'));
      expect(await error('get_monthly_expenses', {'period': 'forever'}), contains('must be one of'));
      expect(await error('get_monthly_expenses', {'sql': 'x'}), contains('Unknown argument'));
      expect(await error('delete_transaction', {'id': 999}), contains('No transaction'));
    });
    test('descriptions stay on the phone when sharing is off', () async {
      final t = ToolRegistry(app.s, () => app.now, shareDescriptions: false);
      final r = await t.run(const ToolCall('1', 'get_transaction_history', {}));
      expect(jsonEncode(r.data), isNot(contains('Lunch')));
    });
  });

  test('number guard catches invented figures', () {
    final facts = [{'spent_pkr': 8000, 'share': 89.9}];
    expect(unverifiedFigures('You spent PKR 8,000 (about 90%) in March 2026 over 12 days.', facts), isEmpty);
    expect(unverifiedFigures('You spent PKR 8k.', facts), isEmpty);
    expect(unverifiedFigures('You spent PKR 9,500, up 40%.', facts), ['9,500', '40%']);
  });

  group('Gemini client', () {
    String sse(List<Map<String, dynamic>> parts) =>
        'data: ${jsonEncode({'candidates': [{'content': {'role': 'model', 'parts': parts}, 'finishReason': 'STOP'}]})}\r\n\r\n';
    GeminiProvider gemini(http.Client c) =>
        GeminiProvider(const AiConfig(apiKey: 'test-key'), client: c, retryBase: Duration.zero);

    test('runs a tool, returns the signed turn untouched, and streams the answer', () async {
      final bodies = <Map<String, dynamic>>[];
      final p = gemini(MockClient((r) async {
        expect(r.url.toString(), isNot(contains('test-key')));
        expect(r.headers['x-goog-api-key'], 'test-key');
        bodies.add(jsonDecode(r.body) as Map<String, dynamic>);
        return http.Response(
            bodies.length == 1
                ? sse([{'functionCall': {'id': 'abc', 'name': 'get_category_spending', 'args': {'category': 'food', 'period': 'this_month'}}, 'thoughtSignature': 'SIG'}])
                : sse([{'text': 'You spent PKR 8,000 '}, {'text': 'on food.'}]),
            200, headers: {'content-type': 'text/event-stream; charset=utf-8'});
      }));
      final m = await ask('How much on food?', provider: p);
      expect(m.text, 'You spent PKR 8,000 on food.');
      expect(m.payload['unverified'], isNull);
      final c = bodies[1]['contents'] as List;
      expect((c[1] as Map)['parts'][0]['thoughtSignature'], 'SIG');
      expect((c[2] as Map)['parts'][0]['functionResponse']['id'], 'abc');
      expect((c[2] as Map)['parts'][0]['functionResponse']['response']['spent_pkr'], 8000);
    });
    test('invented figures are flagged', () async {
      final p = gemini(MockClient((_) async => http.Response(sse([{'text': 'You spent PKR 77,777.'}]), 200)));
      expect((await ask('hello?', provider: p)).payload['unverified'], ['77,777']);
    });
    test('model-proposed changes still wait for approval', () async {
      final before = await count();
      final p = gemini(MockClient((_) async => http.Response(
          sse([{'functionCall': {'name': 'create_transaction', 'args': {'type': 'expense', 'amount': 500, 'category': 'Food & Dining'}}}]), 200)));
      final m = await ask('lunch 500', provider: p);
      expect(action(m).status, 'pending');
      expect(await count(), before);
    });
    test('3.8 hands over at once when busy or out of quota, and is then left alone', () async {
      for (final (status, body, reason) in [
        (503, '{}', 'too busy'),
        (429, '{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}', 'for today'),
      ]) {
        final models = <String>[];
        final p = GeminiProvider(const AiConfig(apiKey: 'k', model: AiConfig.strongModel), retryBase: Duration.zero, client: MockClient((r) async {
          models.add(r.url.path.split('/').last.split(':').first);
          return models.last == AiConfig.strongModel ? http.Response(body, status) : http.Response(sse([{'text': 'Hi'}]), 200);
        }));
        final m = await ask('hi there friend', provider: p);
        expect(m.text, 'Hi');
        expect(m.payload['notice'], allOf(contains('Gemini 3.8 Flash'), contains(reason), contains('Flash-Lite answered')));
        await ask('hi again friend', provider: p);
        expect(models, [AiConfig.strongModel, AiConfig.fallbackModel, AiConfig.fallbackModel]);
      }
    });
    test('the lighter model retries a busy server', () async {
      var n = 0;
      final p = gemini(MockClient((_) async => ++n < 3 ? http.Response('{}', 503) : http.Response(sse([{'text': 'Hi'}]), 200)));
      expect((await ask('hi there friend', provider: p)).text, 'Hi');
      expect(n, 3);
    });
    test('offline falls back to the phone and says so', () async {
      final p = gemini(MockClient((_) async => throw http.ClientException('no route')));
      final m = await ask('How much did I spend on food this month?', provider: p);
      expect(m.text, contains('PKR 8,000'));
      expect(m.payload['notice'], contains('offline'));
    });
    test('a rejected key is not retried', () async {
      var n = 0;
      final p = gemini(MockClient((_) async {
        n++;
        return http.Response('{"error":{"code":400,"message":"API_KEY_INVALID"}}', 400);
      }));
      expect((await ask('What is my balance?', provider: p)).payload['notice'], contains('API key'));
      expect(n, 1);
    });
    test('structured JSON answers', () async {
      final p = gemini(MockClient((r) async {
        expect((jsonDecode(r.body) as Map)['generationConfig']['responseMimeType'], 'application/json');
        return http.Response(jsonEncode({'candidates': [{'content': {'parts': [{'text': '{"summary":"ok"}'}]}}]}), 200);
      }));
      expect(await p.generateJson(system: '', prompt: '', schema: const {}), {'summary': 'ok'});
    });
  });

  test('context sent to the model is bounded', () {
    final long = [for (var i = 0; i < 100; i++) ChatMessage(fromUser: i.isEven, text: 'x' * 3000)];
    final c = FinanceAgent.buildContext(long);
    expect(c.length, lessThanOrEqualTo(10));
    expect(c.fold(0, (a, t) => a + t.text.length), lessThanOrEqualTo(7600));
    expect(c.first.role, AiRole.user);
  });
}
