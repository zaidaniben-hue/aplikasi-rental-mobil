/// One vehicle category offered by the app.
///
/// [code] is the value stored in `vehicles.category` (a PostgreSQL enum), while
/// [label] is what the UI shows. Keeping them together prevents the add dialog
/// and the filters from drifting apart when a category is added.
class VehicleCategory {
  final String code;
  final String label;

  const VehicleCategory(this.code, this.label);
}

/// Canonical category list. The order is the order used in dropdowns.
const List<VehicleCategory> vehicleCategories = [
  VehicleCategory('CITY_CAR', 'City Car'),
  VehicleCategory('MPV', 'MPV'),
  VehicleCategory('SUV', 'SUV'),
  VehicleCategory('SEDAN', 'Sedan'),
  VehicleCategory('SPORT', 'Sport'),
  VehicleCategory('MINIBUS', 'Minibus'),
];

/// Human-readable label for a stored category code.
///
/// Unknown values (e.g. a row written before this list existed) fall back to
/// the raw code instead of throwing, so old data still renders.
String vehicleCategoryLabel(String code) {
  for (final category in vehicleCategories) {
    if (category.code == code) return category.label;
  }
  return code;
}
