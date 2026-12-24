enum Site { swiggy, eazydiner, district, magicpin }
enum Mode { walkin, booking }
enum BookingSlot { breakfast, lunch, dinner, all }
enum PaymentKind { card, upi, wallet }

extension BookingSlotInfo on BookingSlot {
  String get label => switch (this) {
        BookingSlot.breakfast => 'Breakfast',
        BookingSlot.lunch => 'Lunch',
        BookingSlot.dinner => 'Dinner',
        BookingSlot.all => 'All Slots',
      };

  String get timeRange => switch (this) {
        BookingSlot.breakfast => '7–11:30 AM',
        BookingSlot.lunch => '12–4 PM',
        BookingSlot.dinner => '5–11 PM',
        BookingSlot.all => 'Anytime',
      };

  String get shortLabel => switch (this) {
        BookingSlot.breakfast => 'Breakfast',
        BookingSlot.lunch => 'Lunch',
        BookingSlot.dinner => 'Dinner',
        BookingSlot.all => 'All',
      };

  /// Selects the active dining slot matching the given wall-clock time.
  static BookingSlot defaultForTime(DateTime now) {
    if (now.hour < 12) return BookingSlot.breakfast;
    if (now.hour < 17) return BookingSlot.lunch;
    return BookingSlot.dinner;
  }

  static bool isSameCalendarDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Disables past meal slots for today (e.g. Breakfast disabled at 3 PM).
  /// All slots remain enabled on tomorrow and future dates.
  bool isEnabledOnDate(DateTime date, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final selected = DateTime(date.year, date.month, date.day);
    if (selected.isBefore(today)) return false;
    if (selected.isAfter(today)) return true;
    return switch (this) {
      BookingSlot.breakfast => now.hour < 12,
      BookingSlot.lunch => now.hour < 17,
      BookingSlot.dinner => true,
      BookingSlot.all => true,
    };
  }
}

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
  final Set<BookingSlot> slots;
  final bool feeAdjustedAgainstBill;
  final bool feePerGuest;
  final bool primeEligible;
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
    this.slots = const {BookingSlot.all},
    this.feeAdjustedAgainstBill = false,
    this.feePerGuest = false,
    this.primeEligible = false,
    this.note = '',
  });

  bool matchesSlot(BookingSlot slot) {
    if (slot == BookingSlot.all ||
        slots.isEmpty ||
        slots.contains(BookingSlot.all)) {
      return true;
    }
    return slots.contains(slot);
  }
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
  final String matchText; // lowercase text matched against "my cards" / "wallets"
  final String? couponCode;
  final PaymentKind kind;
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
    this.couponCode,
    this.kind = PaymentKind.card,
  });

  static final RegExp _walletBrandRe = RegExp(
    r'\b(mobikwik|mbk|paytm|amazon\s*pay|amazonpay|phonepe|freecharge|lazypay|lazy\s*pay|simpl|cred\s*pay|credpay|navi\s*upi|navi|airtel|jiopay|ola\s*money|twid)\b',
    caseSensitive: false,
  );
  static final RegExp _cardBrandRe = RegExp(
    r'\b(credit\s*card|debit\s*card|hdfc|icici|axis|sbi|kotak|indusind|hsbc|amex|american\s*express|idfc|rbl|yes\s*bank|federal|idbi|dbs|bandhan|standard\s*chartered|scb|indian\s*bank|south\s*indian|central\s*bank|au\s*bank|au\s*small|mastercard|visa|rupay\s*(?:credit|debit|card))\b',
    caseSensitive: false,
  );

  static PaymentKind inferPaymentKind(
    String text, {
    List<String>? methods,
  }) {
    final lower = text.toLowerCase();
    final mLower = (methods ?? const []).map((m) => m.toLowerCase()).toSet();
    if (_walletBrandRe.hasMatch(lower) ||
        (mLower.contains('wallet') && !_cardBrandRe.hasMatch(lower))) {
      return PaymentKind.wallet;
    }
    if (!_cardBrandRe.hasMatch(lower) &&
        (mLower.contains('upi') ||
            RegExp(r'\b(upi|bhim)\b', caseSensitive: false).hasMatch(lower))) {
      return PaymentKind.upi;
    }
    return PaymentKind.card;
  }
}

class PageOffers {
  final Site site;
  final String? name;
  final double? lat, lng;
  final List<Offer> offers;
  final List<BankOffer> bank;
  final double earnPercent; // e.g. Swiggy DineCash, credited later
  final bool primeEligible;
  const PageOffers({
    required this.site,
    this.name,
    this.lat,
    this.lng,
    required this.offers,
    required this.bank,
    this.earnPercent = 0,
    this.primeEligible = false,
  });
}

class ParseError implements Exception {
  final String msg;
  ParseError(this.msg);
  @override
  String toString() => msg;
}
