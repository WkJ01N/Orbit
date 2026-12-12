import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:orbit/services/wemust_rsa.dart';

// Synthetic key made from the Mersenne primes 2^521 - 1 and 2^607 - 1.
const _spkiKey =
    'MIGsMA0GCSqGSIb3DQEBAQUAA4GaADCBlgKBjgD/////////////////////////////////'
    '/////////////////////////////////////////////////////3/////////////+AAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAECAwEAAQ==';
const _pkcs1Key =
    'MIGWAoGOAP//////////////////////////////////////////////////////////////'
    '////////////////////////f/////////////4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAQIDAQAB';

final _primeP = (BigInt.one << 521) - BigInt.one;
final _primeQ = (BigInt.one << 607) - BigInt.one;
final _modulus = _primeP * _primeQ;
final _privateExponent = BigInt.from(
  65537,
).modInverse((_primeP - BigInt.one) * (_primeQ - BigInt.one));
const _keyLength = 141;

void main() {
  test('accepts SPKI with whitespace and bare PKCS#1 DER keys', () {
    const plaintext = '測試123';
    final spkiWithWhitespace =
        '${_spkiKey.substring(0, 40)} \r\n\t'
        '${_spkiKey.substring(40)}\n';
    final fromSpki = encryptWemustRsaPkcs1v15ForTesting(
      plaintext,
      spkiWithWhitespace,
      random: _SequentialRandom(),
    );
    final fromPkcs1 = encryptWemustRsaPkcs1v15ForTesting(
      plaintext,
      _pkcs1Key,
      random: _SequentialRandom(),
    );

    expect(fromPkcs1, fromSpki);
    expect(base64Decode(fromSpki), hasLength(_keyLength));
  });

  test('modular decryption recovers the full Type 2 padded block', () {
    const plaintext = '測試🔐';
    final message = utf8.encode(plaintext);
    final padding = List.generate(
      _keyLength - message.length - 3,
      (i) => i + 1,
    );
    final ciphertext = encryptWemustRsaPkcs1v15ForTesting(
      plaintext,
      _spkiKey,
      random: _SequentialRandom(),
    );

    expect(_decrypt(ciphertext), [0, 2, ...padding, 0, ...message]);
  });

  test('allows the maximum UTF-8 length and rejects longer input', () {
    final plaintext = 'é' * ((_keyLength - 11) ~/ 2);
    final ciphertext = encryptWemustRsaPkcs1v15(plaintext, _pkcs1Key);
    final padded = _decrypt(ciphertext);

    expect(padded.take(2), [0, 2]);
    expect(padded.sublist(2, 10), everyElement(inInclusiveRange(1, 255)));
    expect(padded[10], 0);
    expect(utf8.decode(padded.sublist(11)), plaintext);
    expect(
      () => encryptWemustRsaPkcs1v15('${plaintext}a', _pkcs1Key),
      throwsArgumentError,
    );
  });

  test('rejects invalid public modulus and exponent parameters', () {
    final key = base64Decode(_pkcs1Key);
    final exponentStart = key.length - 5;
    final evenModulus = Uint8List.fromList(key)..[exponentStart - 1] = 2;
    for (final invalid in [
      evenModulus,
      for (final exponent in [1, 2])
        [
          key[0],
          key[1],
          key[2] - 2,
          ...key.sublist(3, exponentStart),
          2,
          1,
          exponent,
        ],
    ]) {
      expect(
        () => encryptWemustRsaPkcs1v15('sample', base64Encode(invalid)),
        throwsFormatException,
      );
    }
  });

  test('rejects invalid Base64 and incomplete or trailing DER data', () {
    final keyBytes = base64Decode(_spkiKey);
    final invalidKeys = [
      '!!!',
      base64Encode(keyBytes.sublist(0, keyBytes.length - 1)),
      base64Encode([...keyBytes, 0]),
    ];

    for (final key in invalidKeys) {
      expect(
        () => encryptWemustRsaPkcs1v15('sample', key),
        throwsFormatException,
      );
    }
  });
}

Uint8List _decrypt(String ciphertext) {
  var encrypted = BigInt.zero;
  for (final byte in base64Decode(ciphertext)) {
    encrypted = encrypted * BigInt.from(256) + BigInt.from(byte);
  }
  final hex = encrypted
      .modPow(_privateExponent, _modulus)
      .toRadixString(16)
      .padLeft(_keyLength * 2, '0');
  return Uint8List.fromList([
    for (var offset = 0; offset < hex.length; offset += 2)
      int.parse(hex.substring(offset, offset + 2), radix: 16),
  ]);
}

class _SequentialRandom implements Random {
  int _draws = 0;

  @override
  int nextInt(int max) => _draws++ % max;

  @override
  bool nextBool() => throw UnsupportedError('Only nextInt is used in padding.');

  @override
  double nextDouble() =>
      throw UnsupportedError('Only nextInt is used in padding.');
}
