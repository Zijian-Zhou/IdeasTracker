// Hybrid logical clock: "<13-digit ms>:<5-digit counter>:<16-hex node>".
// Strings compare lexicographically in causal/time order; the node id breaks ties.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

class Hlc {
  Hlc(this.node, {int ms = 0, int counter = 0})
      : _ms = ms,
        _counter = counter;

  final String node;
  int _ms;
  int _counter;

  String get state => '$_ms:$_counter';

  void restore(String state) {
    final parts = state.split(':');
    if (parts.length == 2) {
      _ms = int.tryParse(parts[0]) ?? 0;
      _counter = int.tryParse(parts[1]) ?? 0;
    }
  }

  String now() {
    final wall = DateTime.now().millisecondsSinceEpoch;
    if (wall > _ms) {
      _ms = wall;
      _counter = 0;
    } else {
      _counter++;
      if (_counter > 99999) {
        _ms++;
        _counter = 0;
      }
    }
    return format(_ms, _counter, node);
  }

  void observe(String hlc) {
    final ms = int.parse(hlc.substring(0, 13));
    final c = int.parse(hlc.substring(14, 19));
    if (ms > _ms || (ms == _ms && c > _counter)) {
      _ms = ms;
      _counter = c;
    }
  }

  static String format(int ms, int counter, String node) =>
      '${ms.toString().padLeft(13, '0')}:${counter.toString().padLeft(5, '0')}:$node';

  static int millis(String hlc) => int.parse(hlc.substring(0, 13));
}

/// One element of the XOR state hash (must equal server/app/statehash.py).
BigInt hashElement(String recordId, String field, String hlc) {
  final d = sha256.convert(utf8.encode('$recordId\x1f$field\x1f$hlc')).bytes;
  return bytesToBigInt(d);
}

BigInt bytesToBigInt(List<int> bytes) {
  var r = BigInt.zero;
  for (final b in bytes) {
    r = (r << 8) | BigInt.from(b);
  }
  return r;
}

String bigIntToHex(BigInt v) => v.toRadixString(16).padLeft(64, '0');

BigInt hexToBigInt(String s) => BigInt.parse(s, radix: 16);

Uint8List bigIntToBytes(BigInt v) {
  final out = Uint8List(32);
  var x = v;
  for (var i = 31; i >= 0; i--) {
    out[i] = (x & BigInt.from(0xff)).toInt();
    x = x >> 8;
  }
  return out;
}
