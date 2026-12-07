/// Single, pure-Dart mirror of the server-side rental math.
///
/// The authoritative pricing/settlement path is PostgreSQL (`create_booking`,
/// `checkout_rental`, `checkin_rental`). This helper exists only so the
/// offline-first UI can show an estimate immediately. After sync the server
/// values replace these estimates.
class RentalOvertime {
  final double hours;
  final double fee;

  const RentalOvertime({required this.hours, required this.fee});
}

class RentalSettlement {
  final int durationDays;
  final double baseAmount;
  final double overtimeHours;
  final double overtimeFee;
  final int fuelShortfallBars;
  final double fuelFee;
  final double damageFee;
  final double totalAmount;
  final double downPayment;
  final double depositAmount;
  final double refundDeposit;
  final double netDue;
  final bool needsMaintenance;

  const RentalSettlement({
    required this.durationDays,
    required this.baseAmount,
    required this.overtimeHours,
    required this.overtimeFee,
    required this.fuelShortfallBars,
    required this.fuelFee,
    required this.damageFee,
    required this.totalAmount,
    required this.downPayment,
    required this.depositAmount,
    required this.refundDeposit,
    required this.netDue,
    required this.needsMaintenance,
  });
}

class RentalPricing {
  static const int gracePeriodMinutes = 60;
  static const double overtimeRatePerHour = 0.10;
  static const double overtimeFullDayThresholdHours = 5;
  static const double defaultFuelCostPerBar = 35000;
  static const double maintenanceDamageThreshold = 500000;

  /// Matches `CEIL(EXTRACT(EPOCH FROM (end - start)) / 86400)` in Postgres.
  static int durationDays(DateTime start, DateTime end) {
    final seconds = end.difference(start).inSeconds;
    if (seconds <= 0) return 1;
    final days = (seconds / Duration.secondsPerDay).ceil();
    return days < 1 ? 1 : days;
  }

  static double baseAmount({
    required DateTime startTime,
    required DateTime plannedEndTime,
    required double dailyRate,
  }) {
    return durationDays(startTime, plannedEndTime) * dailyRate;
  }

  /// 60-minute grace, then 10% of the daily rate per started hour.
  /// More than 5 overtime hours is billed as one full day.
  static RentalOvertime overtime({
    required DateTime plannedEndTime,
    required DateTime actualEndTime,
    required double dailyRate,
  }) {
    final overtimeSeconds =
        actualEndTime.difference(plannedEndTime).inSeconds -
            (gracePeriodMinutes * 60);

    if (overtimeSeconds <= 0) {
      return const RentalOvertime(hours: 0, fee: 0);
    }

    final hours = (overtimeSeconds / Duration.secondsPerHour).ceilToDouble();
    final fee = hours > overtimeFullDayThresholdHours
        ? dailyRate
        : hours * dailyRate * overtimeRatePerHour;

    return RentalOvertime(hours: hours, fee: fee);
  }

  static int fuelShortfallBars({
    required int startFuelLevel,
    required int endFuelLevel,
  }) {
    final shortfall = startFuelLevel - endFuelLevel;
    return shortfall > 0 ? shortfall : 0;
  }

  static double fuelFee({
    required int startFuelLevel,
    required int endFuelLevel,
    double costPerBar = defaultFuelCostPerBar,
  }) {
    final shortfall = fuelShortfallBars(
      startFuelLevel: startFuelLevel,
      endFuelLevel: endFuelLevel,
    );
    return shortfall * (costPerBar < 0 ? 0 : costPerBar);
  }

  static RentalSettlement settle({
    required DateTime startTime,
    required DateTime plannedEndTime,
    required DateTime actualEndTime,
    required double dailyRate,
    required double baseAmount,
    required double downPayment,
    required double depositAmount,
    required int startFuelLevel,
    required int endFuelLevel,
    required double damageFee,
    double fuelCostPerBar = defaultFuelCostPerBar,
    bool vehicleNeedsMaintenance = false,
  }) {
    final overtimeResult = overtime(
      plannedEndTime: plannedEndTime,
      actualEndTime: actualEndTime,
      dailyRate: dailyRate,
    );

    final shortfall = fuelShortfallBars(
      startFuelLevel: startFuelLevel,
      endFuelLevel: endFuelLevel,
    );
    final fuelCost = shortfall * (fuelCostPerBar < 0 ? 0.0 : fuelCostPerBar);
    final damage = damageFee < 0 ? 0.0 : damageFee;

    final total = baseAmount + overtimeResult.fee + fuelCost + damage;
    final prepaid = downPayment + depositAmount;

    var netDue = total - prepaid;
    var refund = 0.0;
    if (netDue < 0) {
      refund = netDue.abs();
      netDue = 0.0;
    }

    return RentalSettlement(
      durationDays: durationDays(startTime, plannedEndTime),
      baseAmount: baseAmount,
      overtimeHours: overtimeResult.hours,
      overtimeFee: overtimeResult.fee,
      fuelShortfallBars: shortfall,
      fuelFee: fuelCost,
      damageFee: damage,
      totalAmount: total,
      downPayment: downPayment,
      depositAmount: depositAmount,
      refundDeposit: refund,
      netDue: netDue,
      needsMaintenance: vehicleNeedsMaintenance ||
          damage > maintenanceDamageThreshold,
    );
  }
}
