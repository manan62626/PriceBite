import '../../core/models.dart';

/// Fallback offer/bank templates used ONLY when a platform HTML page could not be scraped.
/// Callers wrap resulting quotes with `isEstimated: true`.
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
      final walkinPct = customWalkinPercent ?? customPercent ?? 0.0;
      final bookingPct = customBookingPercent ?? (customPercent ?? 0.0);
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
                    cap: walkinPct >= 25 ? 1000.0 : 500.0,
                    fee: 29.0,
                    note: '${walkinPct.toStringAsFixed(0)}% instant OFF + 10% Cashback as District Credits',
                  ),
                if (bookingPct > 0)
                  Offer(
                    site: Site.district,
                    mode: Mode.booking,
                    title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF District Pre-book',
                    percent: bookingPct,
                    cap: 1000.0,
                    fee: 29.0,
                    note: 'Up to ${bookingPct.toStringAsFixed(0)}% OFF on pre-booked table',
                  ),
              ]
            : [
                const Offer(
                  site: Site.district,
                  mode: Mode.walkin,
                  title: 'District Pay (No active discount)',
                  percent: 0.0,
                  cap: 0.0,
                  fee: 29.0,
                  note: 'Pay bill via District (₹29 fee + Bank discounts)',
                ),
              ],
        bank: const [
          BankOffer(
            site: Site.district,
            title: 'HDFC Bank Cards 15% OFF',
            percent: 15.0,
            cap: 500.0,
            minBill: 2000.0,
            matchText: 'hdfc',
          ),
          BankOffer(
            site: Site.district,
            title: 'ICICI Bank Cards 10% OFF',
            percent: 10.0,
            cap: 300.0,
            minBill: 1500.0,
            matchText: 'icici',
          ),
          BankOffer(
            site: Site.district,
            title: 'IndusInd Bank Cards 15% OFF',
            percent: 15.0,
            cap: 500.0,
            minBill: 2000.0,
            matchText: 'indusind',
          ),
          BankOffer(
            site: Site.district,
            title: 'Axis Bank Cards 15% OFF',
            percent: 15.0,
            cap: 400.0,
            minBill: 2000.0,
            matchText: 'axis',
          ),
          BankOffer(
            site: Site.district,
            title: 'Kotak Bank Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'kotak',
          ),
          BankOffer(
            site: Site.district,
            title: 'SBI Credit Cards 10% OFF',
            percent: 10.0,
            cap: 300.0,
            minBill: 1500.0,
            matchText: 'sbi',
          ),
          BankOffer(
            site: Site.district,
            title: 'UPI Payment 5% Cashback',
            percent: 5.0,
            cap: 100.0,
            minBill: 500.0,
            cashback: true,
            matchText: 'upi',
          ),
        ],
        earnPercent: 10.0,
      );
    case Site.swiggy:
      final walkinPct = customWalkinPercent ?? customPercent ?? 0.0;
      final bookingPct = customBookingPercent ?? (customPercent ?? 0.0);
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
                    cap: 600.0,
                    fee: 25.0,
                    note: '${walkinPct.toStringAsFixed(0)}% instant OFF + 10% DineCash back',
                  ),
                if (bookingPct > 0)
                  Offer(
                    site: Site.swiggy,
                    mode: Mode.booking,
                    title: customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF Pre-booking',
                    percent: bookingPct,
                    cap: 800.0,
                    fee: 25.0,
                    note: '${bookingPct.toStringAsFixed(0)}% OFF on booking slots',
                  ),
                const Offer(
                  site: Site.swiggy,
                  mode: Mode.booking,
                  title: '30% OFF with Swiggy One',
                  percent: 30.0,
                  cap: 1000.0,
                  fee: 25.0,
                  needsOne: true,
                  note: 'Exclusive 30% OFF for Swiggy One members',
                ),
              ]
            : [
                const Offer(
                  site: Site.swiggy,
                  mode: Mode.walkin,
                  title: 'Dineout Pay (No active discount)',
                  percent: 0.0,
                  cap: 0.0,
                  fee: 25.0,
                  note: 'Pay bill via Swiggy Dineout (₹25 fee + Bank discounts)',
                ),
              ],
        bank: const [
          BankOffer(
            site: Site.swiggy,
            title: 'HDFC Swiggy Card 10% OFF',
            percent: 10.0,
            cap: 500.0,
            minBill: 1000.0,
            matchText: 'hdfc',
          ),
          BankOffer(
            site: Site.swiggy,
            title: 'ICICI Bank Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'icici',
          ),
          BankOffer(
            site: Site.swiggy,
            title: 'IndusInd Bank Cards 15% OFF',
            percent: 15.0,
            cap: 400.0,
            minBill: 2000.0,
            matchText: 'indusind',
          ),
          BankOffer(
            site: Site.swiggy,
            title: 'Axis Bank 15% OFF',
            percent: 15.0,
            cap: 400.0,
            minBill: 2000.0,
            matchText: 'axis',
          ),
          BankOffer(
            site: Site.swiggy,
            title: 'Kotak Bank Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'kotak',
          ),
          BankOffer(
            site: Site.swiggy,
            title: 'SBI Credit Cards 10% OFF',
            percent: 10.0,
            cap: 300.0,
            minBill: 1500.0,
            matchText: 'sbi',
          ),
          BankOffer(
            site: Site.swiggy,
            title: 'UPI DineCash 5% Cashback',
            percent: 5.0,
            cap: 100.0,
            minBill: 500.0,
            cashback: true,
            matchText: 'upi',
          ),
        ],
        earnPercent: 10.0,
      );
    case Site.eazydiner:
      final walkinPct = customWalkinPercent ?? customPercent ?? 0.0;
      final bookingPct = customBookingPercent ?? (customPercent ?? 0.0);
      return PageOffers(
        site: Site.eazydiner,
        name: name,
        offers: [
          Offer(
            site: Site.eazydiner,
            mode: Mode.walkin,
            title: walkinPct > 0
                ? (customOfferTitle ?? '${walkinPct.toStringAsFixed(0)}% OFF PayEazy')
                : 'PayEazy Walk-in',
            percent: walkinPct,
            cap: 1000.0,
            fee: 15.0,
            note: walkinPct > 0
                ? 'Flat ${walkinPct.toStringAsFixed(0)}% OFF via PayEazy'
                : 'Pay bill via EazyDiner (₹15 fee + Bank discounts)',
          ),
          Offer(
            site: Site.eazydiner,
            mode: Mode.booking,
            title: bookingPct > 0
                ? (customOfferTitle ?? '${bookingPct.toStringAsFixed(0)}% OFF Prime Booking')
                : 'EazyDiner Reservation',
            percent: bookingPct,
            cap: 1000.0,
            fee: 0.0,
            note: bookingPct > 0
                ? 'Up to ${bookingPct.toStringAsFixed(0)}% OFF on table reservation'
                : 'Table reservation via EazyDiner',
          ),
        ],
        bank: const [
          BankOffer(
            site: Site.eazydiner,
            title: 'IndusInd EazyDiner Card 25% OFF',
            percent: 25.0,
            cap: 1000.0,
            minBill: 2000.0,
            matchText: 'indusind',
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'ICICI Bank 15% OFF',
            percent: 15.0,
            cap: 500.0,
            minBill: 2000.0,
            matchText: 'icici',
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'Axis Bank Cards 15% OFF',
            percent: 15.0,
            cap: 400.0,
            minBill: 2000.0,
            matchText: 'axis',
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'HDFC Bank Cards 10% OFF',
            percent: 10.0,
            cap: 300.0,
            minBill: 1500.0,
            matchText: 'hdfc',
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'Kotak Bank Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'kotak',
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'SBI Credit Cards 10% OFF',
            percent: 10.0,
            cap: 300.0,
            minBill: 1500.0,
            matchText: 'sbi',
          ),
          BankOffer(
            site: Site.eazydiner,
            title: 'PayEazy UPI 5% Cashback',
            percent: 5.0,
            cap: 100.0,
            minBill: 500.0,
            cashback: true,
            matchText: 'upi',
          ),
        ],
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
          cap: 500.0,
          fee: 5.0,
          note: 'Flat ${walkinPct.toStringAsFixed(0)}% instant OFF via Magicpay + 10% Magic Points',
        ));
      } else {
        offers.add(const Offer(
          site: Site.magicpin,
          mode: Mode.walkin,
          title: 'Magicpay (No active discount)',
          percent: 0.0,
          fee: 5.0,
          note: 'Pay bill via Magicpin (₹5 fee + Magic Points)',
        ));
      }
      if (bookingPct > 0) {
        offers.add(Offer(
          site: Site.magicpin,
          mode: Mode.booking,
          title: 'Flat ${bookingPct.toStringAsFixed(0)}% OFF Table Reservation',
          percent: bookingPct,
          cap: 10000.0,
          fee: 5.0,
          note: 'Book & Save on Magicpin (Table reservation discount)',
        ));
      }
      return PageOffers(
        site: Site.magicpin,
        name: name,
        offers: offers,
        bank: const [
          BankOffer(
            site: Site.magicpin,
            title: 'ICICI Bank 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1000.0,
            matchText: 'icici',
          ),
          BankOffer(
            site: Site.magicpin,
            title: 'HDFC Bank Cards 10% OFF',
            percent: 10.0,
            cap: 300.0,
            minBill: 1500.0,
            matchText: 'hdfc',
          ),
          BankOffer(
            site: Site.magicpin,
            title: 'IndusInd Bank Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'indusind',
          ),
          BankOffer(
            site: Site.magicpin,
            title: 'Axis Bank Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'axis',
          ),
          BankOffer(
            site: Site.magicpin,
            title: 'Kotak Bank Cards 10% OFF',
            percent: 10.0,
            cap: 200.0,
            minBill: 1200.0,
            matchText: 'kotak',
          ),
          BankOffer(
            site: Site.magicpin,
            title: 'SBI Credit Cards 10% OFF',
            percent: 10.0,
            cap: 250.0,
            minBill: 1500.0,
            matchText: 'sbi',
          ),
          BankOffer(
            site: Site.magicpin,
            title: 'UPI Magicpay 5% Cashback',
            percent: 5.0,
            cap: 100.0,
            minBill: 500.0,
            cashback: true,
            matchText: 'upi',
          ),
        ],
        earnPercent: 10.0,
      );
  }
}
