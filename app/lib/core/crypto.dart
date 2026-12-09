// End-to-end encryption. Mirrors server/tests/refclient.py exactly.
//
// password --Argon2id(salt)--> master
//   master --HKDF("ideas-tracker/auth")--> authKey   (sent to server)
//   master --HKDF("ideas-tracker/kek") --> kek       (never leaves device)
// kek wraps a random 256-bit DEK; the DEK encrypts every field value and blob.
// recoveryKey (random 256-bit, shown once) derives recovery-auth / recovery-kek.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute;

const infoAuth = 'ideas-tracker/auth';
const infoKek = 'ideas-tracker/kek';
const infoRecAuth = 'ideas-tracker/recovery-auth';
const infoRecKek = 'ideas-tracker/recovery-kek';
const aadDek = 'ideas-tracker/dek';

const defaultKdfParams = {'alg': 'argon2id', 'm': 19456, 't': 2, 'p': 1, 'v': 1};

final _rng = Random.secure();
final _aes = AesGcm.with256bits();

Uint8List randomBytes(int n) => Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

String b64(List<int> bytes) => base64.encode(bytes);
Uint8List unb64(String s) => base64.decode(s);

class DerivedKeys {
  DerivedKeys(this.authKey, this.kek);
  final Uint8List authKey;
  final Uint8List kek;
}

Future<Uint8List> hkdf(List<int> key, String info) async {
  final out = await Hkdf(
    hmac: Hmac.sha256(),
    outputLength: 32,
  ).deriveKey(secretKey: SecretKey(key), nonce: const <int>[], info: utf8.encode(info));
  return Uint8List.fromList(await out.extractBytes());
}

Future<Uint8List> argon2id(String password, List<int> salt, Map params) async {
  final algo = Argon2id(
    parallelism: params['p'] as int,
    memory: params['m'] as int,
    iterations: params['t'] as int,
    hashLength: 32,
  );
  final key = await algo.deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  return Uint8List.fromList(await key.extractBytes());
}

/// Argon2id is deliberately slow; run it off the UI isolate.
Future<DerivedKeys> deriveKeys(String password, List<int> salt, Map params) {
  final p = Map<String, dynamic>.from(params);
  final s = List<int>.from(salt);
  // compute(): a background isolate natively; on the web it runs inline.
  return compute((_) async {
    final master = await argon2id(password, s, p);
    return DerivedKeys(await hkdf(master, infoAuth), await hkdf(master, infoKek));
  }, null);
}

/// AES-256-GCM. Token format: "v1." + base64(nonce[12] || ciphertext || tag[16]).
Future<String> seal(List<int> key, List<int> plaintext, List<int> aad) async {
  final box = await _aes.encrypt(plaintext, secretKey: SecretKey(key), nonce: randomBytes(12), aad: aad);
  return 'v1.${b64(box.concatenation())}';
}

Future<Uint8List> open(List<int> key, String token, List<int> aad) async {
  if (!token.startsWith('v1.')) throw const FormatException('unknown ciphertext version');
  final raw = unb64(token.substring(3));
  final box = SecretBox.fromConcatenation(raw, nonceLength: 12, macLength: 16);
  final clear = await _aes.decrypt(box, secretKey: SecretKey(key), aad: aad);
  return Uint8List.fromList(clear);
}

List<int> fieldAad(String recordId, String field) => utf8.encode('$recordId\x1f$field');

Future<String> encryptValue(List<int> dek, String recordId, String field, Object? value) =>
    seal(dek, utf8.encode(jsonEncode(value)), fieldAad(recordId, field));

Future<Object?> decryptValue(List<int> dek, String recordId, String field, String token) async =>
    jsonDecode(utf8.decode(await open(dek, token, fieldAad(recordId, field))));

/// Blobs: raw nonce[12] || ciphertext || tag, AAD = blob id.
Future<Uint8List> encryptBlob(List<int> dek, String blobId, List<int> data) async {
  final box = await _aes.encrypt(
    data,
    secretKey: SecretKey(dek),
    nonce: randomBytes(12),
    aad: utf8.encode('blob:$blobId'),
  );
  return Uint8List.fromList(box.concatenation());
}

Future<Uint8List> decryptBlob(List<int> dek, String blobId, List<int> data) async {
  final box = SecretBox.fromConcatenation(data, nonceLength: 12, macLength: 16);
  return Uint8List.fromList(await _aes.decrypt(box, secretKey: SecretKey(dek), aad: utf8.encode('blob:$blobId')));
}

// ------------------------------------------------------------ recovery key text

const _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/// 32 bytes -> 52 base32 chars, grouped as XXXX-XXXX-...
String formatRecoveryKey(List<int> bytes) {
  final sb = StringBuffer();
  var buffer = 0, bits = 0;
  for (final b in bytes) {
    buffer = (buffer << 8) | b;
    bits += 8;
    while (bits >= 5) {
      sb.write(_b32[(buffer >> (bits - 5)) & 31]);
      bits -= 5;
    }
  }
  if (bits > 0) sb.write(_b32[(buffer << (5 - bits)) & 31]);
  final s = sb.toString();
  final groups = <String>[];
  for (var i = 0; i < s.length; i += 4) {
    groups.add(s.substring(i, min(i + 4, s.length)));
  }
  return groups.join('-');
}

Uint8List parseRecoveryKey(String text) {
  final s = text.toUpperCase().replaceAll(RegExp(r'[^A-Z2-7]'), '');
  final out = <int>[];
  var buffer = 0, bits = 0;
  for (final ch in s.split('')) {
    final v = _b32.indexOf(ch);
    buffer = ((buffer << 5) | v) & 0xFFFF;
    bits += 5;
    if (bits >= 8) {
      out.add((buffer >> (bits - 8)) & 0xFF);
      bits -= 8;
    }
  }
  if (out.length != 32) throw const FormatException('恢复密钥格式不正确');
  return Uint8List.fromList(out);
}
