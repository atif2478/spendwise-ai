# SpendWise AI

Offline-first expense tracker for Android and iOS, in Pakistani rupees, with an optional AI assistant. Start with [SETUP.md](SETUP.md).

## How it fits together

```
lib/
  core/       money (integer paisa) and dates
  domain/     plain models
  data/       SQLite schema, repositories, input rules
  services/   analytics, budgets, recurring, forecasts, insights, backup, PDF
  ai/         provider contract, Gemini client, on-device assistant, tools, agent
  platform/   interfaces to camera, files, notifications, secure storage
  app/        state (Riverpod), settings, housekeeping, app lock
  ui/         theme, charts, screens
backend_proxy/  Cloudflare Worker that keeps the Gemini key off phones
test/           finance and AI tests on a real in-memory SQLite database
```

`core`, `domain`, `data`, `services` and `ai` contain no UI code, so they are tested without a phone.

## Rules the code enforces

- **Transfers** never count as income or spending. **Refunds** reduce spending in their category. **Goal money** is an allocation, not an expense.
- **Recurring payments** are posted once each: a pointer tracks the next one, and a unique database index blocks duplicates.
- **Deleted categories** with history are hidden, so past transactions keep their labels.
- **Other currencies** use a rate you set on the account. A transaction keeps the rupee value it had when it was saved.

## How the assistant works

1. The provider (Gemini or the on-device rules) picks tools from `ai/tools.dart`. It never sees or writes SQL.
2. Arguments are checked against each tool's schema, then real names and dates are resolved.
3. Reading tools return figures calculated on the phone. Changing tools only return a **preview**; `FinanceAgent.approve` is the one place that saves, after the user taps the button.
4. Any figure in an online answer that can't be found in the tool results is flagged to the user.
5. If Gemini is unreachable, the question is answered on the phone, and the app says so.

Each request carries at most 10 recent messages (about 6,000 characters). To add another AI vendor, implement `AiProvider` and select it in `aiProviderProvider`.

## Fonts

Inter and Noto Naskh Arabic, both under the SIL Open Font License (`assets/fonts/`).
