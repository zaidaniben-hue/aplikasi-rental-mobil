import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../models/models.dart';

/// Handles client-side PII protection (NIK/KTP/SIM masking, role-based access
/// guards, and retention policy helpers).
///
/// Cache-at-rest encryption lives in [LocalCrypto]/[LocalCacheService]; this
/// service only masks values for display and computes non-reversible hashes.
class PrivacySecurityService {
  static const int defaultRetentionDays = 365;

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

  /// Non-reversible fingerprint used for duplicate detection and cache scoping.
  static String hashNik(String nik) {
    return sha256.convert(utf8.encode(nik.trim())).toString();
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
}
