import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart' show CompressFormat, FlutterImageCompress;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:image_picker/image_picker.dart' as picker;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart' as sharing;
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'platform_services.dart';

PlatformServices createDeviceServices() => PlatformServices(
    receipts: DeviceReceipts(), files: DeviceFiles(), notifier: DeviceNotifier(), secrets: DeviceSecrets());

Future<Directory> _folder(String name) async {
  final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, name));
  return dir.create(recursive: true);
}

class DeviceReceipts implements ReceiptStore {
  @override
  Future<String?> pick({required bool camera}) async {
    final photo = await picker.ImagePicker().pickImage(
        source: camera ? picker.ImageSource.camera : picker.ImageSource.gallery, requestFullMetadata: false);
    if (photo == null) return null;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    Uint8List? bytes;
    var ext = 'webp';
    try {
      bytes = await FlutterImageCompress.compressWithFile(photo.path,
          minWidth: 1600, minHeight: 1600, quality: 78, format: CompressFormat.webp);
    } catch (_) {
      // Some devices have no WebP encoder; JPEG always works.
    }
    if (bytes == null || bytes.isEmpty) {
      ext = 'jpg';
      bytes = await FlutterImageCompress.compressWithFile(photo.path, minWidth: 1600, minHeight: 1600, quality: 78);
    }
    final name = 'receipt_$stamp.$ext';
    await write(name, bytes ?? await photo.readAsBytes());
    return name;
  }

  @override
  Future<Uint8List?> read(String name) async {
    final f = File(p.join((await _folder('receipts')).path, p.basename(name)));
    return await f.exists() ? f.readAsBytes() : null;
  }

  @override
  Future<void> write(String name, Uint8List bytes) async =>
      File(p.join((await _folder('receipts')).path, p.basename(name))).writeAsBytes(bytes, flush: true);

  @override
  Future<void> sweep(Set<String> keep) async {
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    await for (final f in (await _folder('receipts')).list()) {
      // The one-day grace period protects photos of a transaction being edited or undone.
      if (f is File && !keep.contains(p.basename(f.path)) && (await f.lastModified()).isBefore(cutoff)) {
        await f.delete();
      }
    }
  }
}

class DeviceFiles implements FileGateway {
  @override
  Future<void> share(String name, Uint8List bytes, String mimeType) async {
    final file = File(p.join((await getTemporaryDirectory()).path, name));
    await file.writeAsBytes(bytes, flush: true);
    await sharing.SharePlus.instance
        .share(sharing.ShareParams(files: [sharing.XFile(file.path, mimeType: mimeType)], title: name));
  }

  @override
  Future<String?> openBackup() async {
    final file = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'SpendWise backup', extensions: ['json'], mimeTypes: ['application/json', 'text/plain', 'application/octet-stream'], uniformTypeIdentifiers: ['public.json']),
    ]);
    return file?.readAsString();
  }

  @override
  Future<void> saveLocal(String name, String text) async {
    final dir = await _folder('backups');
    // Write, then rename: an interrupted backup never replaces a good one.
    final temp = File(p.join(dir.path, '.$name.part'));
    await temp.writeAsString(text, flush: true);
    await temp.rename(p.join(dir.path, name));
  }

  @override
  Future<List<LocalBackup>> listLocal() async {
    final out = <LocalBackup>[];
    await for (final f in (await _folder('backups')).list()) {
      if (f is File && f.path.endsWith('.json')) {
        final s = await f.stat();
        out.add(LocalBackup(p.basename(f.path), s.modified, s.size));
      }
    }
    return out..sort((a, b) => b.modified.compareTo(a.modified));
  }

  @override
  Future<String> readLocal(String name) async => File(p.join((await _folder('backups')).path, p.basename(name))).readAsString();
  @override
  Future<void> deleteLocal(String name) async => File(p.join((await _folder('backups')).path, p.basename(name))).delete();
}

class DeviceSecrets implements SecretStore {
  static const _s = FlutterSecureStorage();
  @override
  Future<String?> read(String key) async {
    try {
      return await _s.read(key: key);
    } catch (_) {
      return null; // Happens when a phone backup is restored onto a new device.
    }
  }

  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class DeviceNotifier implements NoticeService {
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails('money', 'Budgets and reminders',
        channelDescription: 'Budget alerts, upcoming payments and reminders',
        importance: Importance.high, priority: Priority.high, icon: 'ic_notification'),
    iOS: DarwinNotificationDetails(),
  );

  @override
  Future<void> init() async {
    tzdata.initializeTimeZones();
    try {
      tz.setLocalLocation(tz.getLocation((await FlutterTimezone.getLocalTimezone()).identifier));
    } catch (e) {
      debugPrint('Unknown time zone, using Karachi: $e');
      tz.setLocalLocation(tz.getLocation('Asia/Karachi'));
    }
    await _plugin.initialize(
        settings: const InitializationSettings(
      android: AndroidInitializationSettings('ic_notification'),
      // Permission is requested later, when the user turns a reminder on.
      iOS: DarwinInitializationSettings(requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false),
    ));
    _ready = true;
  }

  @override
  Future<bool> requestPermission() async {
    if (!_ready) return false;
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) return await android.requestNotificationsPermission() ?? true;
    final ios = _plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();
    return await ios?.requestPermissions(alert: true, badge: true, sound: true) ?? false;
  }

  @override
  Future<void> show(int id, String title, String body) async {
    if (_ready) await _plugin.show(id: id, title: title, body: body, notificationDetails: _details);
  }

  @override
  Future<void> schedule(int id, String title, String body, DateTime at, {NoticeRepeat repeat = NoticeRepeat.none}) async {
    if (!_ready) return;
    var when = tz.TZDateTime(tz.local, at.year, at.month, at.day, at.hour, at.minute);
    final now = tz.TZDateTime.now(tz.local);
    while (!when.isAfter(now)) {
      switch (repeat) {
        case NoticeRepeat.none:
          return;
        case NoticeRepeat.daily:
          when = tz.TZDateTime(tz.local, when.year, when.month, when.day + 1, at.hour, at.minute);
        case NoticeRepeat.weekly:
          when = tz.TZDateTime(tz.local, when.year, when.month, when.day + 7, at.hour, at.minute);
        case NoticeRepeat.monthly:
          when = tz.TZDateTime(tz.local, when.year, when.month + 1, at.day, at.hour, at.minute);
      }
    }
    await _plugin.zonedSchedule(
      id: id, title: title, body: body, scheduledDate: when, notificationDetails: _details,
      // Inexact alarms need no special permission and are precise enough for reminders.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: switch (repeat) {
        NoticeRepeat.none => null,
        NoticeRepeat.daily => DateTimeComponents.time,
        NoticeRepeat.weekly => DateTimeComponents.dayOfWeekAndTime,
        NoticeRepeat.monthly => DateTimeComponents.dayOfMonthAndTime,
      },
    );
  }

  @override
  Future<void> cancelScheduled() async {
    if (_ready) await _plugin.cancelAllPendingNotifications();
  }
}
