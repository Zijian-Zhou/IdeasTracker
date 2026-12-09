// Vectors produced by server/tests/refclient.py — proves the Dart client and
// the Python reference implement byte-identical crypto.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ideas_tracker/core/crypto.dart';
import 'package:ideas_tracker/core/hlc.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final salt = Uint8List.fromList(List.generate(16, (i) => i));
  final dek = Uint8List.fromList(List.generate(32, (i) => 32 + i));

  test('argon2id + hkdf match python', () async {
    final k = await deriveKeys('correct horse 密码', salt, defaultKdfParams);
    expect(hex(k.authKey), '55dde06218b0c93a2188a98abb641d812e7bc413e66f25346270defb2f29cae2');
    expect(hex(k.kek), 'eb2a99c52e61a709b167840322538ebb0285456bceed928d198f1d968edc2e92');
  });

  test('decrypts python-sealed field value and wrapped dek', () async {
    final v = await decryptValue(
      dek,
      'rec-00000001',
      'title',
      'v1.j+5IHY9xlricYHOY2KUpV75lWHLptWqhZ6C5iBjINKtVxp5x7E5DsV6ItUvLe9u5BVH1Psjb',
    );
    expect(v, {
      'a': [1, '中文'],
    });
    final kek = Uint8List.fromList(
      List.generate(
        32,
        (i) => int.parse(
          'eb2a99c52e61a709b167840322538ebb0285456bceed928d198f1d968edc2e92'.substring(i * 2, i * 2 + 2),
          radix: 16,
        ),
      ),
    );
    final unwrapped = await open(
      kek,
      'v1.SIX4hFnZ9BCeX7V2cRemeAPxtqI0yiaUTsmJqDaXwgI5CpVnwhfvSG0ynXXG9daLCgp2mFQ8RzvCWUD4',
      utf8.encode(aadDek),
    );
    expect(unwrapped, dek);
  });

  test('wrong AAD (swapped field) is rejected', () async {
    final token = await encryptValue(dek, 'rec-00000001', 'title', 'x');
    expect(() => decryptValue(dek, 'rec-00000001', 'body', token), throwsA(anything));
  });

  test('state hash element matches python', () {
    expect(
      bigIntToHex(hashElement('rec-00000001', 'title', '1700000000000:00001:0123456789abcdef')),
      'b162fcd5ba503be2e281b72e9ef36511470c2bd0cc209bc632a4756e18390261',
    );
  });

  test('blob roundtrip', () async {
    final data = Uint8List.fromList(List.generate(1000, (i) => i % 256));
    final enc = await encryptBlob(dek, 'abc', data);
    expect(await decryptBlob(dek, 'abc', enc), data);
    expect(() => decryptBlob(dek, 'other', enc), throwsA(anything));
  });

  test('recovery key text roundtrip', () {
    final k = randomBytes(32);
    final text = formatRecoveryKey(k);
    expect(parseRecoveryKey(text.toLowerCase()), k);
  });

  test('hlc ordering', () {
    final c = Hlc('0123456789abcdef');
    final a = c.now(), b = c.now();
    expect(a.compareTo(b) < 0, true);
    c.observe('9999999999999:00000:fedcba9876543210');
    expect(c.now().compareTo('9999999999999:00000:fedcba9876543210') > 0, true);
  });
}
