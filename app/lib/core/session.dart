// Account lifecycle: register / login / recover / change password, and
// persistence of the session (tokens + data key) in the OS secure store.

import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'crypto.dart';
import 'platform_info.dart';

class Session {
  Session({
    required this.serverUrl,
    required this.userId,
    required this.username,
    required this.tokens,
    required this.dek,
  });

  final String serverUrl;
  final int userId;
  final String username;
  Tokens tokens;
  final List<int> dek;

  Map<String, Object?> toJson() => {
    'server_url': serverUrl,
    'user_id': userId,
    'username': username,
    'access': tokens.access,
    'refresh': tokens.refresh,
    'dek': b64(dek),
  };

  static Session fromJson(Map<String, dynamic> j) => Session(
    serverUrl: j['server_url'],
    userId: j['user_id'],
    username: j['username'],
    tokens: Tokens(j['access'], j['refresh']),
    dek: unb64(j['dek']),
  );
}

class SessionStore {
  static const _key = 'ideas_tracker_session';
  static const _offlineKey = 'ideas_tracker_offline_storage_key';
  static const _storage = FlutterSecureStorage();

  static Future<Session?> load() async {
    if (kIsWeb) {
      // Older web versions persisted the session and its decryption key in
      // browser storage. Clear those entries and require a fresh online login.
      await _storage.delete(key: _key);
      await _storage.delete(key: 'offline_mode');
      await _storage.delete(key: 'last_server');
      return null;
    }
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return null;
      return Session.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(Session s) => kIsWeb
      ? Future<void>.value()
      : _storage.write(key: _key, value: jsonEncode(s.toJson()));

  static Future<void> clear() async {
    await _storage.delete(key: _key);
    if (kIsWeb) {
      await _storage.delete(key: 'offline_mode');
      await _storage.delete(key: 'last_server');
    }
  }

  static Future<List<int>> offlineDataKey() async {
    if (kIsWeb) throw StateError('网页端不支持离线空间');
    final stored = await _storage.read(key: _offlineKey);
    if (stored != null) {
      final key = unb64(stored);
      if (key.length != 32) throw const FormatException('本机离线数据密钥无效');
      return key;
    }
    final key = randomBytes(32);
    await _storage.write(key: _offlineKey, value: b64(key));
    return key;
  }

  /// Whether the user chose to use the app without an account.
  static Future<bool> offlineMode() async {
    if (kIsWeb) return false;
    try {
      return await _storage.read(key: 'offline_mode') == '1';
    } catch (_) {
      return false;
    }
  }

  static Future<void> setOfflineMode(bool on) {
    if (kIsWeb || !on) return _storage.delete(key: 'offline_mode');
    return _storage.write(key: 'offline_mode', value: '1');
  }

  static Future<String?> lastServer() =>
      kIsWeb ? Future.value(null) : _storage.read(key: 'last_server');
  static Future<void> setLastServer(String url) => kIsWeb
      ? Future<void>.value()
      : _storage.write(key: 'last_server', value: url);
}

class RegisterResult {
  RegisterResult(this.session, this.recoveryKey);
  final Session session;
  final String recoveryKey; // human-readable, shown once
}

class AuthService {
  static Session _sessionFrom(
    String server,
    Map<String, dynamic> j,
    List<int> dek,
  ) => Session(
    serverUrl: server,
    userId: j['user_id'] as int,
    username: j['username'] as String,
    tokens: Tokens(j['access_token'], j['refresh_token']),
    dek: dek,
  );

  static Future<RegisterResult> register(
    String server,
    String username,
    String password,
    String inviteCode,
  ) async {
    final salt = randomBytes(16);
    final keys = await deriveKeys(password, salt, defaultKdfParams);
    final dek = randomBytes(32);
    final recovery = randomBytes(32);
    final api = Api(server);
    try {
      final j = await api.postJson('/auth/register', {
        'username': username,
        'invite_code': inviteCode.trim(),
        'device_name': deviceName(),
        'kdf_salt': b64(salt),
        'kdf_params': defaultKdfParams,
        'auth_key': b64(keys.authKey),
        'wrapped_dek': await seal(keys.kek, dek, utf8.encode(aadDek)),
        'recovery_auth_key': b64(await hkdf(recovery, infoRecAuth)),
        'wrapped_dek_recovery': await seal(
          await hkdf(recovery, infoRecKek),
          dek,
          utf8.encode(aadDek),
        ),
      }, auth: false);
      return RegisterResult(
        _sessionFrom(server, j, dek),
        formatRecoveryKey(recovery),
      );
    } finally {
      api.close();
    }
  }

  static Future<DerivedKeys> _keysFor(
    Api api,
    String username,
    String password,
  ) async {
    final pre = await api.getJson('/auth/prelogin', {'username': username});
    return deriveKeys(
      password,
      unb64(pre['kdf_salt']),
      pre['kdf_params'] as Map,
    );
  }

  static Future<Session> login(
    String server,
    String username,
    String password,
  ) async {
    final api = Api(server);
    try {
      final keys = await _keysFor(api, username, password);
      final j = await api.postJson('/auth/login', {
        'username': username,
        'auth_key': b64(keys.authKey),
        'device_name': deviceName(),
      }, auth: false);
      final dek = await open(keys.kek, j['wrapped_dek'], utf8.encode(aadDek));
      return _sessionFrom(server, j, dek);
    } finally {
      api.close();
    }
  }

  static Future<Session> recover(
    String server,
    String username,
    String recoveryText,
    String newPassword,
  ) async {
    final recovery = parseRecoveryKey(recoveryText);
    final api = Api(server);
    try {
      final mat = await api.getJson('/auth/recovery-material', {
        'username': username,
      });
      final List<int> dek;
      try {
        dek = await open(
          await hkdf(recovery, infoRecKek),
          mat['wrapped_dek_recovery'],
          utf8.encode(aadDek),
        );
      } catch (_) {
        throw ApiException(401, '恢复密钥不正确');
      }
      final salt = randomBytes(16);
      final keys = await deriveKeys(newPassword, salt, defaultKdfParams);
      final j = await api.postJson('/auth/recover', {
        'username': username,
        'recovery_auth_key': b64(await hkdf(recovery, infoRecAuth)),
        'kdf_salt': b64(salt),
        'kdf_params': defaultKdfParams,
        'auth_key': b64(keys.authKey),
        'wrapped_dek': await seal(keys.kek, dek, utf8.encode(aadDek)),
        'device_name': deviceName(),
      }, auth: false);
      return _sessionFrom(server, j, dek);
    } finally {
      api.close();
    }
  }

  /// Re-wraps the same data key under the new password; no data re-encryption needed.
  static Future<Session> changePassword(
    Api api,
    Session s,
    String oldPw,
    String newPw,
  ) async {
    final old = await _keysFor(api, s.username, oldPw);
    final salt = randomBytes(16);
    final keys = await deriveKeys(newPw, salt, defaultKdfParams);
    final j = await api.postJson('/auth/change-password', {
      'old_auth_key': b64(old.authKey),
      'kdf_salt': b64(salt),
      'kdf_params': defaultKdfParams,
      'auth_key': b64(keys.authKey),
      'wrapped_dek': await seal(keys.kek, s.dek, utf8.encode(aadDek)),
      'device_name': deviceName(),
    });
    return _sessionFrom(s.serverUrl, j, s.dek);
  }

  /// Generates a new recovery key for the data key this device holds and
  /// registers it with the server (the password proves it is the owner).
  /// The previous recovery key stops working. Returns the key to show once.
  static Future<String> regenerateRecoveryKey(
    Api api,
    Session s,
    String password,
  ) async {
    final keys = await _keysFor(api, s.username, password);
    final recovery = randomBytes(32);
    await api.postJson('/auth/recovery-key', {
      'auth_key': b64(keys.authKey),
      'recovery_auth_key': b64(await hkdf(recovery, infoRecAuth)),
      'wrapped_dek_recovery': await seal(
        await hkdf(recovery, infoRecKek),
        s.dek,
        utf8.encode(aadDek),
      ),
    });
    return formatRecoveryKey(recovery);
  }

  static Future<void> logout(Session s) async {
    final api = Api(s.serverUrl);
    try {
      await api.postJson('/auth/logout', {
        'refresh_token': s.tokens.refresh,
      }, auth: false);
    } catch (_) {
      // offline logout is fine; the token simply expires
    } finally {
      api.close();
    }
  }
}
