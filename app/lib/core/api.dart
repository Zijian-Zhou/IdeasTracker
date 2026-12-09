import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Server error details (see server/core) shown to the user in Chinese.
const _messages = {
  'invalid username or password': '用户名或密码错误',
  'invite code required': '请填写注册码',
  'invalid invite code': '注册码无效',
  'invite code used': '注册码已被使用',
  'invite code expired': '注册码已过期',
  'registration disabled': '服务器已关闭注册',
  'username taken': '用户名已被占用',
  'account disabled': '账号已被管理员停用',
  'too many attempts, try later': '尝试次数过多，请稍后再试',
  'wrong password': '密码错误',
  'invalid recovery key': '恢复密钥不正确',
  'quota exceeded': '云端存储空间已满',
  'blob too large': '附件太大',
};

class ApiException implements Exception {
  ApiException(this.status, String message) : message = _messages[message] ?? message;
  final int status;
  final String message;

  bool get isAuth => status == 401;

  @override
  String toString() => message;
}

class OfflineException implements Exception {
  OfflineException(this.cause);
  final Object cause;
  @override
  String toString() => '无法连接服务器';
}

class Tokens {
  Tokens(this.access, this.refresh);
  String access;
  String refresh;
}

/// Thin HTTP wrapper with automatic access-token refresh.
class Api {
  Api(String baseUrl, {this.tokens, this.onTokens, this.onAuthLost}) : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), '');

  final String baseUrl;
  Tokens? tokens;
  final void Function(Tokens)? onTokens;
  final void Function()? onAuthLost;
  final http.Client _http = http.Client();
  Future<bool>? _refreshing;

  static const _timeout = Duration(seconds: 30);

  Uri _u(String path, [Map<String, String>? q]) => Uri.parse('$baseUrl/api/v1$path').replace(queryParameters: q);

  Map<String, String> _headers({bool json = true}) => {
    if (json) 'Content-Type': 'application/json',
    if (tokens != null) 'Authorization': 'Bearer ${tokens!.access}',
  };

  Future<http.Response> _send(Future<http.Response> Function() fn, {bool auth = true}) async {
    http.Response r;
    try {
      r = await fn().timeout(_timeout);
    } on TimeoutException catch (e) {
      throw OfflineException(e);
    } on http.ClientException catch (e) {
      throw OfflineException(e);
    } on Exception catch (e) {
      // SocketException / HandshakeException on native platforms.
      throw OfflineException(e);
    }
    if (r.statusCode == 401 && auth && tokens != null) {
      if (await _refresh()) {
        r = await fn().timeout(_timeout);
      } else {
        onAuthLost?.call();
      }
    }
    if (r.statusCode >= 400) {
      String msg = 'HTTP ${r.statusCode}';
      try {
        final d = jsonDecode(utf8.decode(r.bodyBytes))['detail'];
        if (d is String) msg = d;
        if (d is List && d.isNotEmpty) msg = '${d.first['msg']}';
      } catch (_) {}
      throw ApiException(r.statusCode, msg);
    }
    return r;
  }

  Future<bool> _refresh() {
    return _refreshing ??= () async {
      try {
        final r = await _http
            .post(
              _u('/auth/refresh'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'refresh_token': tokens!.refresh}),
            )
            .timeout(_timeout);
        if (r.statusCode != 200) return false;
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        tokens = Tokens(j['access_token'], j['refresh_token']);
        onTokens?.call(tokens!);
        return true;
      } catch (_) {
        return false;
      } finally {
        _refreshing = null;
      }
    }();
  }

  Future<Map<String, dynamic>> getJson(String path, [Map<String, String>? q]) async {
    final r = await _send(() => _http.get(_u(path, q), headers: _headers()));
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> postJson(String path, Object body, {bool auth = true}) async {
    final r = await _send(
      () => _http.post(_u(path), headers: _headers(), body: jsonEncode(body)),
      auth: auth,
    );
    if (r.body.isEmpty) return {};
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
  }

  Future<void> putBlob(String id, Uint8List data) async {
    await _send(
      () => _http.put(
        _u('/blobs/$id'),
        headers: {..._headers(json: false), 'Content-Type': 'application/octet-stream'},
        body: data,
      ),
    );
  }

  Future<Uint8List> getBlob(String id) async {
    final r = await _send(() => _http.get(_u('/blobs/$id'), headers: _headers(json: false)));
    return r.bodyBytes;
  }

  Future<void> deleteBlob(String id) async {
    await _send(() => _http.delete(_u('/blobs/$id'), headers: _headers(json: false)));
  }

  void close() => _http.close();
}
