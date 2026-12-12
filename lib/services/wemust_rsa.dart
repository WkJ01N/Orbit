import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Encrypts a WeMUST CAS field using the server's DER-encoded RSA public key.
String encryptWemustRsaPkcs1v15(String plainText, String publicKeyBase64) =>
    _encrypt(plainText, publicKeyBase64, Random.secure());

/// Internal test entry point for checking the exact padding bytes.
String encryptWemustRsaPkcs1v15ForTesting(
  String plainText,
  String publicKeyBase64, {
  required Random random,
}) => _encrypt(plainText, publicKeyBase64, random);

String _encrypt(String plainText, String publicKeyBase64, Random random) {
  final keyBytes = base64Decode(publicKeyBase64.replaceAll(RegExp(r'\s+'), ''));
  final (modulus, exponent) = _parsePublicKey(keyBytes);
  final keyLength = (modulus.bitLength + 7) ~/ 8;
  final message = utf8.encode(plainText);
  if (message.length > keyLength - 11) {
    throw ArgumentError('Plaintext is too long for this RSA key.');
  }

  // RFC 8017 EME-PKCS1-v1_5: 00 02 || nonzero padding || 00 || message.
  final encoded = Uint8List(keyLength);
  encoded[1] = 2;
  final messageOffset = keyLength - message.length;
  for (var offset = 2; offset < messageOffset - 1; offset++) {
    encoded[offset] = random.nextInt(255) + 1;
  }
  encoded.setRange(messageOffset, keyLength, message);

  var ciphertext = _unsignedInteger(encoded).modPow(exponent, modulus);
  final cipherBytes = Uint8List(keyLength);
  final byteMask = BigInt.from(0xff);
  for (var offset = keyLength - 1; offset >= 0; offset--) {
    cipherBytes[offset] = (ciphertext & byteMask).toInt();
    ciphertext >>= 8;
  }
  return base64Encode(cipherBytes);
}

const _sequenceTag = 0x30;
const _integerTag = 0x02;
const _bitStringTag = 0x03;
const _nullTag = 0x05;
const _objectIdentifierTag = 0x06;
const _rsaEncryptionOid = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 1];

(BigInt, BigInt) _parsePublicKey(Uint8List bytes) {
  var reader = _readSequence(bytes);
  if (reader.nextTag == _sequenceTag) {
    final algorithm = _DerReader(reader.read(_sequenceTag));
    final oid = algorithm.read(_objectIdentifierTag);
    if (oid.length != _rsaEncryptionOid.length ||
        !_matchesRsaEncryptionOid(oid)) {
      throw const FormatException('Unsupported public key algorithm.');
    }
    if (algorithm.nextTag == _nullTag && algorithm.read(_nullTag).isNotEmpty) {
      throw const FormatException('Invalid RSA algorithm parameters.');
    }
    algorithm.expectEnd();

    final keyBits = reader.read(_bitStringTag);
    reader.expectEnd();
    if (keyBits.isEmpty || keyBits.first != 0) {
      throw const FormatException('Invalid RSA public key bit string.');
    }
    reader = _readSequence(Uint8List.sublistView(keyBits, 1));
  }

  final modulus = reader.readPositiveInteger();
  final exponent = reader.readPositiveInteger();
  reader.expectEnd();
  if (modulus.isEven ||
      exponent.isEven ||
      exponent <= BigInt.one ||
      exponent >= modulus) {
    throw const FormatException('Invalid RSA public key parameters.');
  }
  return (modulus, exponent);
}

bool _matchesRsaEncryptionOid(Uint8List oid) {
  for (var index = 0; index < oid.length; index++) {
    if (oid[index] != _rsaEncryptionOid[index]) return false;
  }
  return true;
}

_DerReader _readSequence(Uint8List bytes) {
  final envelope = _DerReader(bytes);
  final sequence = _DerReader(envelope.read(_sequenceTag));
  envelope.expectEnd();
  return sequence;
}

BigInt _unsignedInteger(Uint8List bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

class _DerReader {
  _DerReader(this._bytes);

  final Uint8List _bytes;
  int _offset = 0;

  int? get nextTag => _offset < _bytes.length ? _bytes[_offset] : null;

  Uint8List read(int tag) {
    if (nextTag != tag || _bytes.length - _offset < 2) {
      throw const FormatException('Unexpected or truncated DER element.');
    }
    _offset++;
    final length = _readLength();
    if (length > _bytes.length - _offset) {
      throw const FormatException('Truncated DER element.');
    }
    final value = Uint8List.sublistView(_bytes, _offset, _offset + length);
    _offset += length;
    return value;
  }

  int _readLength() {
    final first = _bytes[_offset++];
    if (first < 0x80) return first;

    final lengthBytes = first & 0x7f;
    if (lengthBytes == 0 ||
        lengthBytes > 4 ||
        lengthBytes > _bytes.length - _offset ||
        _bytes[_offset] == 0) {
      throw const FormatException('Invalid DER length.');
    }
    var length = 0;
    for (var index = 0; index < lengthBytes; index++) {
      length = length * 256 + _bytes[_offset++];
    }
    if (length < 0x80) {
      throw const FormatException('Invalid DER length.');
    }
    return length;
  }

  BigInt readPositiveInteger() {
    final bytes = read(_integerTag);
    if (bytes.isEmpty ||
        bytes.first >= 0x80 ||
        (bytes.first == 0 && (bytes.length == 1 || bytes[1] < 0x80))) {
      throw const FormatException('Invalid RSA public key integer.');
    }
    return _unsignedInteger(bytes);
  }

  void expectEnd() {
    if (nextTag != null) {
      throw const FormatException('Unexpected trailing data in DER element.');
    }
  }
}
