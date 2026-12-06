import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import '../models/models.dart';

/// Handles client-side PII protection (NIK/KTP/SIM masking, role-based access
/// guards, local storage authenticated encryption, and retention policy helpers).
class PrivacySecurityService {
  static const int defaultRetentionDays = 365;
  static const String _encPrefix = 'enc:v1:';
  static const String _localSecret = 'rentdesk-local-cache-pdp-key-2026-v1';

  static final Random _random = Random.secure();

  // ==========================================
  // ROLE-BASED ACCESS CONTROL (PII VISIBILITY)
  // ==========================================

  /// Only Front Desk (Kasir) and Manager (Owner) may view customer identity documents.
  static bool canViewCustomerPii(UserRole role) {
    return role == UserRole.frontDesk || role == UserRole.manager;
  }

  /// Only Manager (Owner) may run retention purge / customer PII anonymization.
  static bool canManageRetention(UserRole role) {
    return role == UserRole.manager;
  }

  // ==========================================
  // IDENTITY MASKING (SHOULDER-SURFING GUARD)
  // ==========================================

  static String maskIdentityNumber(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '-';
    if (trimmed == 'REDACTED' || trimmed.startsWith('ANON-')) return trimmed;
    if (trimmed.length <= 4) return '•' * trimmed.length;
    if (trimmed.length <= 8) {
      return '${trimmed.substring(0, 2)}${'•' * (trimmed.length - 4)}${trimmed.substring(trimmed.length - 2)}';
    }
    return '${trimmed.substring(0, 4)}${'•' * (trimmed.length - 8)}${trimmed.substring(trimmed.length - 4)}';
  }

  static String maskNik(String nik) => maskIdentityNumber(nik);
  static String maskSim(String sim) => maskIdentityNumber(sim);
  static String maskPhone(String phone) => maskIdentityNumber(phone);

  static String formatNikForRole(Customer customer, UserRole role, {bool revealed = false}) {
    if (!canViewCustomerPii(role)) {
      return '[TERPROTEKSI - HAK AKSES TERBATAS]';
    }
    if (customer.isPiiAnonymized) {
      return customer.nik;
    }
    return revealed ? customer.nik : maskNik(customer.nik);
  }

  static String formatSimForRole(Customer customer, UserRole role, {bool revealed = false}) {
    if (!canViewCustomerPii(role)) {
      return '[TERPROTEKSI]';
    }
    if (customer.isPiiAnonymized) {
      return customer.simNumber;
    }
    return revealed ? customer.simNumber : maskSim(customer.simNumber);
  }

  static String formatPhoneForRole(Customer customer, UserRole role, {bool revealed = false}) {
    if (!canViewCustomerPii(role)) {
      return '[TERPROTEKSI]';
    }
    if (customer.isPiiAnonymized) {
      return customer.phoneNumber;
    }
    return revealed ? customer.phoneNumber : maskPhone(customer.phoneNumber);
  }

  // ==========================================
  // CRYPTOGRAPHIC SEALING FOR LOCAL CACHE
  // ==========================================

  static String hashNik(String nik) {
    return sha256.convert(utf8.encode(nik.trim())).toString();
  }

  /// Encrypts sensitive PII strings using a salted SHA-256 CTR stream + HMAC-SHA256 tag
  /// so raw NIK/SIM values are never persisted in plaintext inside local cache.
  static String encryptPiiValue(String plainText) {
    if (plainText.isEmpty || plainText.startsWith(_encPrefix)) return plainText;
    final salt = List<int>.generate(16, (_) => _random.nextInt(256));
    final plainBytes = utf8.encode(plainText);
    final keystream = _deriveKeystream(salt, plainBytes.length);

    final cipherBytes = List<int>.generate(
      plainBytes.length,
      (i) => plainBytes[i] ^ keystream[i],
    );

    final saltHex = _bytesToHex(salt);
    final cipherB64 = base64Encode(cipherBytes);
    final mac = Hmac(sha256, utf8.encode(_localSecret))
        .convert(utf8.encode('$saltHex:$cipherB64'))
        .toString();

    return '$_encPrefix$saltHex:$cipherB64:$mac';
  }

  /// Decrypts an `enc:v1:...` string after verifying its HMAC-SHA256 integrity tag.
  static String decryptPiiValue(String storedValue) {
    if (!storedValue.startsWith(_encPrefix)) return storedValue;
    try {
      final parts = storedValue.substring(_encPrefix.length).split(':');
      if (parts.length != 3) return '';
      final saltHex = parts[0];
      final cipherB64 = parts[1];
      final expectedMac = parts[2];

      final actualMac = Hmac(sha256, utf8.encode(_localSecret))
          .convert(utf8.encode('$saltHex:$cipherB64'))
          .toString();
      if (actualMac != expectedMac) {
        return '';
      }

      final salt = _hexToBytes(saltHex);
      final cipherBytes = base64Decode(cipherB64);
      final keystream = _deriveKeystream(salt, cipherBytes.length);
      final plainBytes = List<int>.generate(
        cipherBytes.length,
        (i) => cipherBytes[i] ^ keystream[i],
      );
      return utf8.decode(plainBytes);
    } catch (_) {
      return '';
    }
  }

  static Map<String, dynamic> sealCustomerJson(Customer customer) {
    final json = customer.toJson();
    json['nik'] = encryptPiiValue(customer.nik);
    json['sim_number'] = encryptPiiValue(customer.simNumber);
    json['phone_number'] = encryptPiiValue(customer.phoneNumber);
    if (customer.ktpPhotoUrl != null && customer.ktpPhotoUrl!.isNotEmpty) {
      json['ktp_photo_url'] = encryptPiiValue(customer.ktpPhotoUrl!);
    }
    if (customer.address != null && customer.address!.isNotEmpty) {
      json['address'] = encryptPiiValue(customer.address!);
    }
    json['nik_hash'] = hashNik(customer.nik);
    return json;
  }

  static Customer unsealCustomerJson(Map<String, dynamic> raw) {
    final map = Map<String, dynamic>.from(raw);
    map['nik'] = decryptPiiValue(map['nik']?.toString() ?? '');
    map['sim_number'] = decryptPiiValue(map['sim_number']?.toString() ?? '');
    map['phone_number'] = decryptPiiValue(map['phone_number']?.toString() ?? '');
    if (map['ktp_photo_url'] != null) {
      map['ktp_photo_url'] = decryptPiiValue(map['ktp_photo_url'].toString());
    }
    if (map['address'] != null) {
      map['address'] = decryptPiiValue(map['address'].toString());
    }
    return Customer.fromJson(map);
  }

  // ==========================================
  // DATA RETENTION POLICY (UU PDP)
  // ==========================================

  static DateTime computeRetentionExpiry({DateTime? from}) {
    return (from ?? DateTime.now()).add(const Duration(days: defaultRetentionDays));
  }

  static bool isRetentionExpired(Customer customer, {DateTime? now}) {
    if (customer.isPiiAnonymized || customer.retentionExpiresAt == null) {
      return false;
    }
    return customer.retentionExpiresAt!.isBefore(now ?? DateTime.now());
  }

  static Customer anonymizeCustomer(Customer customer) {
    final shortId = customer.id.length >= 8 ? customer.id.substring(0, 8) : customer.id;
    return Customer(
      id: customer.id,
      nik: 'ANON-$shortId',
      fullName: 'Pelanggan Teranonimisasi',
      simNumber: 'REDACTED',
      phoneNumber: 'REDACTED',
      email: null,
      address: null,
      ktpPhotoUrl: null,
      isBlacklisted: customer.isBlacklisted,
      blacklistReason: customer.blacklistReason,
      piiConsentAt: customer.piiConsentAt,
      retentionExpiresAt: customer.retentionExpiresAt,
      isPiiAnonymized: true,
    );
  }

  static List<int> _deriveKeystream(List<int> salt, int length) {
    final out = <int>[];
    var counter = 0;
    final secretBytes = utf8.encode(_localSecret);
    while (out.length < length) {
      final blockInput = <int>[
        ...secretBytes,
        ...salt,
        (counter >> 24) & 0xFF,
        (counter >> 16) & 0xFF,
        (counter >> 8) & 0xFF,
        counter & 0xFF,
      ];
      out.addAll(sha256.convert(blockInput).bytes);
      counter++;
    }
    return out.sublist(0, length);
  }

  static String _bytesToHex(List<int> bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static List<int> _hexToBytes(String hex) {
    final result = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      result.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return result;
  }
}
