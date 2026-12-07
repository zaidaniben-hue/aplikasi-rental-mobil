import 'package:flutter_test/flutter_test.dart';
import 'package:rentdesk/services/rental_pricing.dart';

void main() {
  group('RentalPricing.durationDays', () {
    final start = DateTime(2026, 1, 1, 8);

    test('uses exact timestamps and rounds partial days up', () {
      expect(
        RentalPricing.durationDays(start, start.add(const Duration(hours: 1))),
        1,
      );
      expect(
        RentalPricing.durationDays(start, start.add(const Duration(hours: 24))),
        1,
      );
      expect(
        RentalPricing.durationDays(start, start.add(const Duration(hours: 24, seconds: 1))),
        2,
      );
      expect(
        RentalPricing.durationDays(start, start.add(const Duration(hours: 47))),
        2,
      );
      expect(
        RentalPricing.durationDays(start, start.add(const Duration(hours: 48))),
        2,
      );
      expect(
        RentalPricing.durationDays(start, start.add(const Duration(hours: 49))),
        3,
      );
    });
  });

  group('RentalPricing.overtime', () {
    final planned = DateTime(2026, 1, 2, 10);
    const dailyRate = 500000.0;

    test('is free inside the 60-minute grace period', () {
      final result = RentalPricing.overtime(
        plannedEndTime: planned,
        actualEndTime: planned.add(const Duration(minutes: 60)),
        dailyRate: dailyRate,
      );
      expect(result.hours, 0);
      expect(result.fee, 0);
    });

    test('charges 10% per started overtime hour', () {
      final result = RentalPricing.overtime(
        plannedEndTime: planned,
        actualEndTime: planned.add(const Duration(minutes: 61)),
        dailyRate: dailyRate,
      );
      expect(result.hours, 1);
      expect(result.fee, 50000);
    });

    test('caps above five overtime hours at one full day', () {
      final fiveHours = RentalPricing.overtime(
        plannedEndTime: planned,
        actualEndTime: planned.add(const Duration(minutes: 60 + 300)),
        dailyRate: dailyRate,
      );
      expect(fiveHours.hours, 5);
      expect(fiveHours.fee, 250000);

      final sixHours = RentalPricing.overtime(
        plannedEndTime: planned,
        actualEndTime: planned.add(const Duration(minutes: 60 + 301)),
        dailyRate: dailyRate,
      );
      expect(sixHours.hours, 6);
      expect(sixHours.fee, dailyRate);
    });
  });

  group('RentalPricing.settle', () {
    final start = DateTime(2026, 1, 1, 10);
    final plannedEnd = start.add(const Duration(days: 1));

    test('adds overtime, fuel and damage, then applies down payment + deposit', () {
      final settlement = RentalPricing.settle(
        startTime: start,
        plannedEndTime: plannedEnd,
        actualEndTime: plannedEnd.add(const Duration(hours: 2)),
        dailyRate: 500000,
        baseAmount: 500000,
        downPayment: 200000,
        depositAmount: 300000,
        startFuelLevel: 8,
        endFuelLevel: 6,
        damageFee: 100000,
      );

      expect(settlement.durationDays, 1);
      expect(settlement.overtimeHours, 1);
      expect(settlement.overtimeFee, 50000);
      expect(settlement.fuelShortfallBars, 2);
      expect(settlement.fuelFee, 70000);
      expect(settlement.totalAmount, 720000);
      expect(settlement.refundDeposit, 0);
      expect(settlement.netDue, 220000);
      expect(settlement.needsMaintenance, isFalse);
    });

    test('refunds unused prepaid money and flags heavy damage for maintenance', () {
      final settlement = RentalPricing.settle(
        startTime: start,
        plannedEndTime: plannedEnd,
        actualEndTime: plannedEnd,
        dailyRate: 500000,
        baseAmount: 500000,
        downPayment: 500000,
        depositAmount: 500000,
        startFuelLevel: 8,
        endFuelLevel: 8,
        damageFee: 600000,
      );

      expect(settlement.totalAmount, 1100000);
      expect(settlement.refundDeposit, 0);
      expect(settlement.netDue, 100000);
      expect(settlement.needsMaintenance, isTrue);

      final overPrepaid = RentalPricing.settle(
        startTime: start,
        plannedEndTime: plannedEnd,
        actualEndTime: plannedEnd,
        dailyRate: 500000,
        baseAmount: 500000,
        downPayment: 500000,
        depositAmount: 700000,
        startFuelLevel: 8,
        endFuelLevel: 8,
        damageFee: 0,
      );
      expect(overPrepaid.netDue, 0);
      expect(overPrepaid.refundDeposit, 700000);
    });
  });
}
