import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/tools.dart';
import '../platform/platform_services.dart';
import '../ui/screens/lock.dart';
import '../ui/screens/onboarding.dart';
import '../ui/screens/shell.dart';
import '../ui/theme.dart';
import 'coordinator.dart';
import 'pin.dart';
import 'providers.dart';
import 'settings.dart';

/// Loads what the first frame needs, then builds the app. Shared by the phone
/// entry point and by tests or previews with other services.
Future<Widget> bootstrap(FinanceServices services, PlatformServices platform, {DateTime Function()? clock}) async {
  final settings = AppSettings(await services.settings.all());
  final locked = await PinService(platform.secrets).isSet;
  return ProviderScope(
    overrides: [
      servicesProvider.overrideWithValue(services),
      platformProvider.overrideWithValue(platform),
      initialSettingsProvider.overrideWithValue(settings),
      lockProvider.overrideWith(() => AppLock(locked)),
      if (clock != null) clockProvider.overrideWithValue(clock),
    ],
    child: const SpendWiseApp(),
  );
}

class SpendWiseApp extends ConsumerStatefulWidget {
  const SpendWiseApp({super.key});
  @override
  ConsumerState<SpendWiseApp> createState() => _SpendWiseAppState();
}

class _SpendWiseAppState extends ConsumerState<SpendWiseApp> with WidgetsBindingObserver {
  DateTime? _leftAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.read(coordinatorProvider).start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.paused) _leftAt = DateTime.now();
    if (state != AppLifecycleState.resumed || _leftAt == null) return;
    // A short trip to the camera or share sheet should not lock the app.
    final away = DateTime.now().difference(_leftAt!);
    _leftAt = null;
    if (away > const Duration(minutes: 1) && await ref.read(pinServiceProvider).isSet) ref.read(lockProvider.notifier).lock();
    await ref.read(coordinatorProvider).resumed();
  }

  @override
  Widget build(BuildContext context) {
    final (theme, onboarded) = ref.watch(settingsProvider.select((s) => (s.theme, s.onboarded)));
    final locked = ref.watch(lockProvider);
    return MaterialApp(
      title: 'SpendWise AI', debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light), darkTheme: buildTheme(Brightness.dark),
      themeMode: switch (theme) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system },
      // The lock covers every screen, including open sheets, without losing them.
      builder: (_, child) => Stack(children: [
        ExcludeSemantics(excluding: locked, child: ExcludeFocus(excluding: locked, child: child!)),
        if (locked) const Positioned.fill(child: LockScreen()),
      ]),
      home: onboarded ? const Shell() : const OnboardingScreen(),
    );
  }
}
