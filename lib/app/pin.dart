import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/platform_services.dart';
import 'providers.dart';

/// Optional app lock. Only a salted, stretched hash is kept, in secure storage.
class PinService {
  PinService(this._secrets);
  final SecretStore _secrets;
  static const _name = 'app_pin';

  static String _hash((String, String) a) {
    List<int> h = utf8.encode('${a.$1}:${a.$2}');
    for (var i = 0; i < 50000; i++) {
      h = sha256.convert(h).bytes;
    }
    return base64Encode(h);
  }

  Future<bool> get isSet async => await _secrets.read(_name) != null;

  Future<void> set(String pin) async {
    final r = Random.secure();
    final salt = base64Encode([for (var i = 0; i < 16; i++) r.nextInt(256)]);
    await _secrets.write(_name, '$salt|${await compute(_hash, (salt, pin))}');
  }

  Future<bool> check(String pin) async {
    final v = (await _secrets.read(_name))?.split('|');
    return v == null || v.length != 2 || await compute(_hash, (v[0], pin)) == v[1];
  }

  Future<void> remove() => _secrets.delete(_name);
}

final pinServiceProvider = Provider<PinService>((ref) => PinService(ref.watch(platformProvider).secrets));

/// Whether the lock screen is showing.
class AppLock extends Notifier<bool> {
  AppLock([this._initial = false]);
  final bool _initial;
  @override
  bool build() => _initial;
  void lock() => state = true;
  void unlock() => state = false;
}

final lockProvider = NotifierProvider<AppLock, bool>(AppLock.new);
