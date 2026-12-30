import 'dart:typed_data';

/// Everything that touches the phone itself. The app depends on these
/// interfaces only, so tests and previews can supply simple stand-ins.
abstract interface class ReceiptStore {
  /// Opens the camera or gallery, compresses the photo, stores it privately and
  /// returns its file name. Null when the user cancels.
  Future<String?> pick({required bool camera});
  Future<Uint8List?> read(String name);
  Future<void> write(String name, Uint8List bytes);

  /// Deletes stored photos that no transaction refers to any more.
  Future<void> sweep(Set<String> keep);
}

class LocalBackup {
  const LocalBackup(this.name, this.modified, this.bytes);
  final String name;
  final DateTime modified;
  final int bytes;
}

abstract interface class FileGateway {
  /// Opens the system share sheet, from which a file can be saved or sent.
  Future<void> share(String name, Uint8List bytes, String mimeType);

  /// Lets the user choose a backup file; returns its text, or null if cancelled.
  Future<String?> openBackup();

  Future<void> saveLocal(String name, String text);
  Future<List<LocalBackup>> listLocal();
  Future<String> readLocal(String name);
  Future<void> deleteLocal(String name);
}

enum NoticeRepeat { none, daily, weekly, monthly }

abstract interface class NoticeService {
  Future<void> init();

  /// Asks for permission where the system requires it (Android 13+, iOS).
  Future<bool> requestPermission();
  Future<void> show(int id, String title, String body);
  Future<void> schedule(int id, String title, String body, DateTime at, {NoticeRepeat repeat = NoticeRepeat.none});
  Future<void> cancelScheduled();
}

/// Keychain on iOS, Keystore-backed storage on Android.
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class PlatformServices {
  const PlatformServices({required this.receipts, required this.files, required this.notifier, required this.secrets});
  final ReceiptStore receipts;
  final FileGateway files;
  final NoticeService notifier;
  final SecretStore secrets;
}
