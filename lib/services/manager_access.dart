import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Gate for the Manajer UI view mode.
///
/// The PIN is a *screen* lock, not a data boundary: every role already reads
/// the same owner-scoped rows through Supabase RLS, and the build-time default
/// is visible in `main.dart.js`. It exists so a Kasir/Mekanik session on an
/// unlocked screen cannot wander into the Manajer tabs.
///
/// What is persisted (locally and in `manager_settings`) is only the SHA-256
/// hash of the PIN - never the plaintext.
class ManagerAccess {
  ManagerAccess._();

  /// Build-time default / override:
  ///   flutter run --dart-define=MANAGER_PIN=...
  /// An empty value fails closed (nobody can open the Manajer view).
  static const String fallbackPin = String.fromEnvironment(
    'MANAGER_PIN',
    defaultValue: 'manajer123',
  );

  /// Minimum length for a user-chosen PIN.
  static const int minLength = 4;

  /// The hash this device currently enforces. `null` means "no custom PIN
  /// yet", i.e. [fallbackPin] applies.
  static String? _activeHash;

  static String? get activeHash => _activeHash;

  /// Whether a custom PIN (instead of the build-time default) is in effect.
  static bool get hasCustomPin => _activeHash != null && _activeHash!.isNotEmpty;

  static void setActiveHash(String? hash) {
    final trimmed = hash?.trim() ?? '';
    _activeHash = trimmed.isEmpty ? null : trimmed;
  }

  /// Clears the in-memory hash (tests / explicit reset).
  static void reset() => _activeHash = null;

  static String hashPin(String pin) =>
      sha256.convert(utf8.encode(pin.trim())).toString();

  /// Synchronous on purpose: [AppState.login] is synchronous, and the hash is
  /// loaded into memory once at startup.
  static bool verify(String? input) {
    final candidate = (input ?? '').trim();
    if (candidate.isEmpty) return false;

    final custom = _activeHash;
    if (custom == null) {
      // Fail closed if the build was configured with an empty PIN.
      return fallbackPin.isNotEmpty && candidate == fallbackPin;
    }
    return hashPin(candidate) == custom;
  }

  /// Validation for the change-PIN form. Returns `null` when the change is
  /// acceptable, otherwise a user-facing Indonesian message.
  static String? validatePinChange({
    required String currentPin,
    required String newPin,
    required String confirmPin,
  }) {
    if (!verify(currentPin)) return 'PIN saat ini tidak valid.';
    final trimmedNew = newPin.trim();
    if (trimmedNew.length < minLength) {
      return 'PIN baru minimal $minLength karakter.';
    }
    if (trimmedNew != confirmPin.trim()) {
      return 'Konfirmasi PIN baru tidak cocok.';
    }
    if (verify(trimmedNew)) {
      return 'PIN baru harus berbeda dari PIN saat ini.';
    }
    return null;
  }
}
