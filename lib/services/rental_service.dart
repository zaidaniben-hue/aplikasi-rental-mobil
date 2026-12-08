import '../models/models.dart';

/// Outcome of a rental business-rule check. `error == null` means valid.
class RentalValidation {
  final String? error;

  const RentalValidation([this.error]);

  bool get isOk => error == null;
}

/// Pure business-rule validation for the rental lifecycle.
///
/// These checks used to live inline in `AppState`, interleaved with state
/// mutation. Keeping them here makes the rules testable without a
/// `ChangeNotifier`, seeded app state, or a database. The PostgreSQL RPCs
/// remain the authoritative enforcement; this is the fast, friendly mirror.
class RentalService {
  const RentalService._();

  static RentalValidation validateBooking({
    required Customer? customer,
    required Vehicle? vehicle,
    required bool isVehicleAvailable,
  }) {
    if (customer == null) {
      return const RentalValidation(
        'Pelanggan tidak ditemukan. Muat ulang data lalu coba lagi.',
      );
    }
    if (customer.isBlacklisted) {
      return RentalValidation(
        'DITOLAK: Pelanggan terdaftar dalam Daftar Hitam (Blacklist).\nAlasan: ${customer.blacklistReason}',
      );
    }
    if (vehicle == null) {
      return const RentalValidation(
        'Unit kendaraan tidak ditemukan. Muat ulang data lalu coba lagi.',
      );
    }
    if (!isVehicleAvailable) {
      return const RentalValidation(
        'KONFLIK JADWAL: Unit kendaraan sudah dibooking/disewa pada rentang tanggal tersebut.',
      );
    }
    return const RentalValidation();
  }

  static RentalValidation validateCheckout({
    required Rental? rental,
    required Vehicle? vehicle,
    required int fuelLevel,
    required int odometerStart,
  }) {
    if (rental == null) {
      return const RentalValidation('Transaksi sewa tidak ditemukan.');
    }
    if (rental.rentalStatus == 'ACTIVE') {
      return const RentalValidation('Transaksi ini sudah dalam status AKTIF.');
    }
    if (rental.rentalStatus == 'COMPLETED' || rental.rentalStatus == 'CANCELLED') {
      return RentalValidation(
        'Transaksi berstatus ${rental.rentalStatus} tidak dapat di-checkout.',
      );
    }
    if (vehicle == null) {
      return const RentalValidation(
        'Unit kendaraan untuk transaksi ini tidak ditemukan.',
      );
    }
    if (fuelLevel < 1 || fuelLevel > 8) {
      return const RentalValidation(
        'Level bahan bakar harus berada pada skala 1/8 hingga 8/8.',
      );
    }
    if (odometerStart < vehicle.odometerCurrent) {
      return RentalValidation(
        'Odometer awal ($odometerStart km) tidak boleh lebih kecil dari odometer terakhir (${vehicle.odometerCurrent} km).',
      );
    }
    return const RentalValidation();
  }

  static RentalValidation validateCheckin({
    required Rental? rental,
    required Vehicle? vehicle,
    required int fuelLevelEnd,
    required int odometerEnd,
    required int checkoutOdometer,
  }) {
    if (rental == null) {
      return const RentalValidation('Transaksi sewa tidak ditemukan.');
    }
    if (vehicle == null) {
      return const RentalValidation(
        'Unit kendaraan untuk transaksi ini tidak ditemukan.',
      );
    }
    if (rental.rentalStatus != 'ACTIVE') {
      return RentalValidation(
        'Pengembalian hanya dapat diproses untuk sewa berstatus AKTIF (status saat ini: ${rental.rentalStatus}).',
      );
    }
    if (fuelLevelEnd < 1 || fuelLevelEnd > 8) {
      return const RentalValidation(
        'Level bahan bakar harus berada pada skala 1/8 hingga 8/8.',
      );
    }
    if (odometerEnd < checkoutOdometer) {
      return RentalValidation(
        'Odometer akhir tidak boleh lebih kecil dari odometer awal ($checkoutOdometer km)',
      );
    }
    return const RentalValidation();
  }
}
