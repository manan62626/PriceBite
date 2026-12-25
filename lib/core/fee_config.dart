import 'models.dart';

/// Single source of truth for default platform convenience fees and numeric parsing helpers.
class FeeConfig {
  FeeConfig._();

  static const double districtWalkinFee = 29.0;
  static const double swiggyWalkinFee = 25.0; // ₹21.18 fee + ₹3.82 GST
  static const double eazyDinerWalkinFee = 20.0; // Live PayEazy checkout convenience fee
  static const double magicpinWalkinFee = 5.0;

  static double defaultWalkinFee(Site site) => switch (site) {
        Site.district => districtWalkinFee,
        Site.swiggy => swiggyWalkinFee,
        Site.eazydiner => eazyDinerWalkinFee,
        Site.magicpin => magicpinWalkinFee,
      };

  static double defaultBookingFee(Site site) => 0.0;

  static double defaultFee(Site site, Mode mode) =>
      mode == Mode.booking ? defaultBookingFee(site) : defaultWalkinFee(site);

  static final RegExp _amountRe = RegExp(r'\d[\d,]*(?:\.\d+)?');

  /// Parses Indian rupee amounts safely, preserving comma-separated thousands
  /// (e.g. `"₹1,200 for two"` -> `1200.0`). Returns `null` when missing or non-positive.
  static double? parseRupeeAmount(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw > 0 ? raw.toDouble() : null;
    final m = _amountRe.firstMatch(raw.toString());
    if (m == null) return null;
    final val = double.tryParse(m.group(0)!.replaceAll(',', ''));
    return (val != null && val > 0) ? val : null;
  }

  /// Parses a venue rating strictly in `(0, 5]`; returns `0.0` when unknown/invalid.
  static double parseRating(dynamic raw) {
    final val = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}'.trim());
    if (val == null || val <= 0 || val > 5.0) return 0.0;
    return val;
  }
}
