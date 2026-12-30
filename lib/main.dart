import 'package:material_ui/material_ui.dart';

import 'ai/tools.dart';
import 'app/app.dart';
import 'data/database.dart';
import 'data/sqflite_database.dart';
import 'platform/device_services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final platform = createDeviceServices();
  // Alongside the database, so the first screen appears sooner.
  final notifier = platform.notifier.init().catchError((Object e) => debugPrint('Notifications are unavailable: $e'));
  try {
    final services = FinanceServices(await AppDatabase.open(await SqfliteDatabase.open()));
    final app = await bootstrap(services, platform);
    await notifier;
    runApp(app);
  } catch (e, st) {
    debugPrint('$e\n$st');
    runApp(const _StartupError());
  }
}

class _StartupError extends StatelessWidget {
  const _StartupError();
  @override
  Widget build(BuildContext context) => const MaterialApp(
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Text('SpendWise couldn\'t open its database. Nothing has been deleted. Restart your phone, and check that it has free storage.', textAlign: TextAlign.center),
            ),
          ),
        ),
      );
}
