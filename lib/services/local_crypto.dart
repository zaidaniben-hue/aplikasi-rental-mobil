import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Authenticated encryption for the on-device cache.
///
/// The whole snapshot / sync queue is serialized to JSON and encrypted with
/// AES-256-GCM. A random 96-bit nonce is generated per write and the account
/// scope is bound in as additional authenticated data, so a cache blob copied
/// into another account's slot fails authentication instead of decrypting.
class LocalCrypto {
  static const String envelopePrefix = 'enc:v3:';
  static const int keyLengthBytes = 32;
  static const int _nonceLengthBytes = 12;
  static const int _tagLengthBits = 128;

  static final Random _random = Random.secure();

  static Uint8List generateKey() => _randomBytes(keyLengthBytes);

  static bool isEnvelope(String value) => value.startsWith(envelopePrefix);

  static String encodeKey(Uint8List key) => base64Encode(key);

  static Uint8List? decodeKey(String encoded) {
    try {
      final bytes = base64Decode(encoded);
      return bytes.length == keyLengthBytes ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  static String encrypt(
    String plainText, {
    required Uint8List key,
    required String associatedData,
  }) {
    final nonce = _randomBytes(_nonceLengthBytes);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(
        true,
        AEADParameters(
          KeyParameter(key),
          _tagLengthBits,
          nonce,
          Uint8List.fromList(utf8.encode(associatedData)),
        ),
      );

    final cipherText = cipher.process(Uint8List.fromList(utf8.encode(plainText)));
    return '$envelopePrefix${base64Encode(nonce)}:${base64Encode(cipherText)}';
  }

  /// Returns `null` when the payload is malformed, the key is wrong, the
  /// associated data does not match, or the GCM tag fails verification.
  static String? decrypt(
    String envelope, {
    required Uint8List key,
    required String associatedData,
  }) {
    if (!isEnvelope(envelope)) return null;
    try {
      final parts = envelope.substring(envelopePrefix.length).split(':');
      if (parts.length != 2) return null;

      final nonce = base64Decode(parts[0]);
      final cipherText = base64Decode(parts[1]);
      if (nonce.length != _nonceLengthBytes || cipherText.length <= _tagLengthBits ~/ 8) {
        return null;
      }

      final cipher = GCMBlockCipher(AESEngine())
        ..init(
          false,
          AEADParameters(
            KeyParameter(key),
            _tagLengthBits,
            nonce,
            Uint8List.fromList(utf8.encode(associatedData)),
          ),
        );

      final plainBytes = cipher.process(cipherText);
      return utf8.decode(plainBytes);
    } catch (_) {
      return null;
    }
  }

  static Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _random.nextInt(256);
    }
    return bytes;
  }
}
