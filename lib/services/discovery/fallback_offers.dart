import '../../core/fee_config.dart';
import '../../core/models.dart';

/// Fallback offer wrapper used ONLY when a platform HTML page could not be scraped.
/// Never fabricates bank/wallet coupons, cashback %, or fake caps; callers mark quotes `isEstimated: true`.
PageOffers buildFallbackOffersForSite(
  Site site, {
  String name = 'Restaurant',
  double? customPercent,
  double? customWalkinPercent,
  double? customBookingPercent,
  String? customOfferTitle,
}) {
  switch (site) {
    case Site.district:
      final walkinPct = customWalkinPercent ?? (customBookingPercent == null ? customPercent : null) ?? 0.0;
      final bookingPct = customBookingPercent ?? 0.0;
      final hasDiscount = walkinPct > 0 || bookingPct > 0;
      return PageOffers(
        site: Site.district,
        name: name,
        offers: hasDiscount
            ? [
                if (walkinPct > 0)
                  Offer(
                    site: Site.district,
                    mode: Mode.walkin,
                    title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF District Walk-in',
                    percent: walkinPct,
                    fee: FeeConfig.districtWalkinFee,
                    note: 'Estimated ${walkinPct.toStringAsFixed(0)}% OFF (verifying live checkout)',
                  ),
                if (bookingPct > 0)
                  Offer(
                    site: Site.district,
                    mode: Mode.booking,
                    title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF District Pre-book',
                    percent: bookingPct,
                    fee: 0.0,
                    note: 'Estimated ${bookingPct.toStringAsFixed(0)}% OFF on pre-booked table (₹0 fee)',
                  ),
              ]
            : const [],
        bank: const [],
        earnPercent: 0.0,
      );
    case Site.swiggy:
      final walkinPct = customWalkinPercent ?? (customBookingPercent == null ? customPercent : null) ?? 0.0;
      final bookingPct = customBookingPercent ?? 0.0;
      final hasDiscount = walkinPct > 0 || bookingPct > 0;
      return PageOffers(
        site: Site.swiggy,
        name: name,
        offers: hasDiscount
            ? [
                if (walkinPct > 0)
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.walkin,
                    title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF Dineout Pay',
                    percent: walkinPct,
                    fee: FeeConfig.swiggyWalkinFee,
                    note: 'Estimated ${walkinPct.toStringAsFixed(0)}% OFF (verifying live checkout)',
                  ),
                if (bookingPct > 0)
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.booking,
                    title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF Pre-booking',
                    percent: bookingPct,
                    fee: 0.0,
                    note: 'Estimated ${bookingPct.toStringAsFixed(0)}% OFF on booking slots (₹0 convenience fee)',
                  ),
              ]
            : const [],
        bank: const [],
        earnPercent: 0.0,
      );
    case Site.eazydiner:
      final walkinPct = customWalkinPercent ?? (customBookingPercent == null ? customPercent : null) ?? 0.0;
      final bookingPct = customBookingPercent ?? 0.0;
      return PageOffers(
        site: Site.eazydiner,
        name: name,
        offers: [
          if (walkinPct > 0)
            Offer(
              site: Site.eazydiner,
              mode: Mode.walkin,
              title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF PayEazy',
              percent: walkinPct,
              fee: FeeConfig.eazyDinerWalkinFee,
              note: 'Estimated ${walkinPct.toStringAsFixed(0)}% OFF via PayEazy (verifying live checkout)',
            ),
          if (bookingPct > 0)
            Offer(
              site: Site.eazydiner,
              mode: Mode.booking,
              title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF Prime Booking',
              percent: bookingPct,
              fee: 0.0,
              note: 'Estimated ${bookingPct.toStringAsFixed(0)}% OFF on table reservation (₹0 fee)',
            ),
        ],
        bank: const [],
        earnPercent: 0.0,
      );
    case Site.magicpin:
      final walkinPct = customWalkinPercent ?? customPercent ?? 0.0;
      final bookingPct = customBookingPercent ?? 0.0;
      final offers = <Offer>[];
      if (walkinPct > 0) {
        offers.add(Offer(
          site: Site.magicpin,
          mode: Mode.walkin,
          title: customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF Magicpay Dining',
          percent: walkinPct,
          fee: FeeConfig.magicpinWalkinFee,
          note: 'Flat ${walkinPct.toStringAsFixed(0)}% instant OFF via Magicpay',
        ));
      }
      if (bookingPct > 0) {
        offers.add(Offer(
          site: Site.magicpin,
          mode: Mode.booking,
          title: 'Flat ${bookingPct.toStringAsFixed(0)}% OFF Table Reservation',
          percent: bookingPct,
          fee: 0.0,
          note: 'Book & Save on Magicpin (₹0 booking fee)',
        ));
      }
      return PageOffers(
        site: Site.magicpin,
        name: name,
        offers: offers,
        bank: const [],
        earnPercent: 0.0,
      );
  }
}
