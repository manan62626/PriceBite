enum Site { swiggy, eazydiner, district, magicpin }
enum Mode { walkin, booking }

extension SiteInfo on Site {
  String get label => switch (this) {
        Site.swiggy => 'Swiggy Dineout',
        Site.eazydiner => 'EazyDiner',
        Site.district => 'District',
        Site.magicpin => 'Magicpin',
      };
}

class Offer {
  final Site site;
  final Mode mode;
  final String title;
  final double percent; // 0 when the offer is a flat amount
  final double flat;
  final double? cap;
  final double minBill;
  final double fee; // booking fee
  final bool needsOne; // Swiggy One only
  final Set<int> days; // DateTime.weekday, 1 = Mon
  final String note;
  const Offer({
    required this.site,
    required this.mode,
    required this.title,
    this.percent = 0,
    this.flat = 0,
    this.cap,
    this.minBill = 0,
    this.fee = 0,
    this.needsOne = false,
    this.days = const {1, 2, 3, 4, 5, 6, 7},
    this.note = '',
  });
}

class BankOffer {
  final Site site;
  final String title;
  final double percent;
  final double flat;
  final double? cap;
  final double minBill;
  final double? maxBill;
  final bool cashback; // paid later, not an instant discount
  final bool newUserOnly;
  final String matchText; // lowercase text matched against "my cards"
  const BankOffer({
    required this.site,
    required this.title,
    this.percent = 0,
    this.flat = 0,
    this.cap,
    this.minBill = 0,
    this.maxBill,
    this.cashback = false,
    this.newUserOnly = false,
    required this.matchText,
  });
}

class PageOffers {
  final Site site;
  final String? name;
  final double? lat, lng;
  final List<Offer> offers;
  final List<BankOffer> bank;
  final double earnPercent; // e.g. Swiggy DineCash, credited later
  const PageOffers({
    required this.site,
    this.name,
    this.lat,
    this.lng,
    required this.offers,
    required this.bank,
    this.earnPercent = 0,
  });
}

class ParseError implements Exception {
  final String msg;
  ParseError(this.msg);
  @override
  String toString() => msg;
}
