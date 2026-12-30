enum AiMode {
  device('On this phone', 'Answers common questions with built-in rules. Nothing leaves your phone.'),
  online('Google Gemini', 'Understands freer wording. Relevant figures are sent to Google.'),
  off('Off', 'Hides the assistant\'s chat box.');

  const AiMode(this.label, this.detail);
  final String label;
  final String detail;
}

/// User preferences, stored as text in the settings table so they travel with
/// a backup. Secrets are not kept here.
class AppSettings {
  const AppSettings(this._v);
  final Map<String, String> _v;

  bool _b(String k, [bool or = false]) => _v[k] == null ? or : _v[k] == '1';

  /// system, light or dark.
  String get theme => _v['theme'] ?? 'system';
  bool get onboarded => _b('onboarded');
  String get name => _v['name'] ?? '';
  int get weekStart => int.tryParse(_v['week_start'] ?? '') ?? DateTime.monday;
  int? get defaultAccountId => int.tryParse(_v['default_account'] ?? '');

  AiMode get aiMode => AiMode.values.firstWhere((m) => m.name == _v['ai_mode'], orElse: () => AiMode.device);

  /// The user has read what online mode sends, and agreed.
  bool get aiConsent => _b('ai_consent');
  bool get shareDescriptions => _b('ai_descriptions', true);
  String get aiModel => _v['ai_model'] ?? '';

  bool get notifyBudgets => _b('notify_budgets', true);
  bool get notifyPayments => _b('notify_payments', true);
  bool get notifySubscriptions => _b('notify_subscriptions', true);
  bool get dailyReminder => _b('daily_reminder');

  /// Minutes after midnight.
  int get dailyReminderAt => int.tryParse(_v['daily_reminder_at'] ?? '') ?? 21 * 60;

  /// off, daily, weekly or monthly.
  String get backupEvery => _v['backup_every'] ?? 'off';
  String? get lastBackup => _v['last_backup'];
}
