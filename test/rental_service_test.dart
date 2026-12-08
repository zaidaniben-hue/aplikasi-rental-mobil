import 'package:flutter_test/flutter_test.dart';
import 'package:rentdesk/models/models.dart';
import 'package:rentdesk/services/rental_service.dart';

Vehicle _vehicle({int odometer = 10000}) => Vehicle(
      id: 'v1',
      plateNumber: 'B 1 TEST',
      vin: 'VIN-1',
      engineNumber: 'ENG-1',
      brand: 'Toyota',
      model: 'Avanza',
      yearMade: 2022,
      transmission: 'OTOMATIS',
      fuelType: 'BENSIN',
      category: 'MPV',
      odometerCurrent: odometer,
      status: VehicleStatus.tersedia,
      dailyRate: 400000,
    );

Customer _customer({bool blacklisted = false}) => Customer(
      id: 'c1',
      nik: '3201019908870004',
      fullName: 'Siti Rahma',
      simNumber: '870811223344',
      phoneNumber: '081987654321',
      isBlacklisted: blacklisted,
      blacklistReason: blacklisted ? 'Tidak mengembalikan unit' : null,
    );

Rental _rental({String status = 'BOOKED'}) => Rental(
      id: 'r1',
      transactionCode: 'RNT-1',
      vehicleId: 'v1',
      customerId: 'c1',
      startTime: DateTime.utc(2026, 1, 1),
      plannedEndTime: DateTime.utc(2026, 1, 3),
      dailyRate: 400000,
      durationDays: 2,
      baseAmount: 800000,
      totalAmount: 800000,
      rentalStatus: status,
    );

void main() {
  group('validateBooking', () {
    test('accepts a clean customer and available vehicle', () {
      expect(
        RentalService.validateBooking(
          customer: _customer(),
          vehicle: _vehicle(),
          isVehicleAvailable: true,
        ).isOk,
        isTrue,
      );
    });

    test('rejects a missing customer', () {
      final result = RentalService.validateBooking(
        customer: null,
        vehicle: _vehicle(),
        isVehicleAvailable: true,
      );
      expect(result.isOk, isFalse);
      expect(result.error, contains('Pelanggan tidak ditemukan'));
    });

    test('rejects a blacklisted customer with the reason', () {
      final result = RentalService.validateBooking(
        customer: _customer(blacklisted: true),
        vehicle: _vehicle(),
        isVehicleAvailable: true,
      );
      expect(result.error, contains('Blacklist'));
      expect(result.error, contains('Tidak mengembalikan unit'));
    });

    test('rejects an overlapping schedule', () {
      final result = RentalService.validateBooking(
        customer: _customer(),
        vehicle: _vehicle(),
        isVehicleAvailable: false,
      );
      expect(result.error, contains('KONFLIK JADWAL'));
    });
  });

  group('validateCheckout', () {
    test('accepts a booked rental with valid odometer and fuel', () {
      expect(
        RentalService.validateCheckout(
          rental: _rental(),
          vehicle: _vehicle(),
          fuelLevel: 8,
          odometerStart: 10000,
        ).isOk,
        isTrue,
      );
    });

    test('rejects a missing rental', () {
      expect(
        RentalService.validateCheckout(
          rental: null,
          vehicle: _vehicle(),
          fuelLevel: 8,
          odometerStart: 10000,
        ).error,
        contains('tidak ditemukan'),
      );
    });

    test('rejects a completed rental', () {
      expect(
        RentalService.validateCheckout(
          rental: _rental(status: 'COMPLETED'),
          vehicle: _vehicle(),
          fuelLevel: 8,
          odometerStart: 10000,
        ).error,
        contains('tidak dapat di-checkout'),
      );
    });

    test('rejects an odometer regression', () {
      expect(
        RentalService.validateCheckout(
          rental: _rental(),
          vehicle: _vehicle(odometer: 12000),
          fuelLevel: 8,
          odometerStart: 11000,
        ).error,
        contains('Odometer awal'),
      );
    });

    test('rejects an invalid fuel level', () {
      expect(
        RentalService.validateCheckout(
          rental: _rental(),
          vehicle: _vehicle(),
          fuelLevel: 9,
          odometerStart: 10000,
        ).error,
        contains('bahan bakar'),
      );
    });
  });

  group('validateCheckin', () {
    test('accepts an active rental with a valid end odometer', () {
      expect(
        RentalService.validateCheckin(
          rental: _rental(status: 'ACTIVE'),
          vehicle: _vehicle(),
          fuelLevelEnd: 6,
          odometerEnd: 10500,
          checkoutOdometer: 10000,
        ).isOk,
        isTrue,
      );
    });

    test('rejects a non-active rental', () {
      expect(
        RentalService.validateCheckin(
          rental: _rental(status: 'BOOKED'),
          vehicle: _vehicle(),
          fuelLevelEnd: 6,
          odometerEnd: 10500,
          checkoutOdometer: 10000,
        ).error,
        contains('AKTIF'),
      );
    });

    test('rejects an end odometer below the check-out reading', () {
      expect(
        RentalService.validateCheckin(
          rental: _rental(status: 'ACTIVE'),
          vehicle: _vehicle(),
          fuelLevelEnd: 6,
          odometerEnd: 9000,
          checkoutOdometer: 10000,
        ).error,
        contains('Odometer akhir'),
      );
    });
  });
}
