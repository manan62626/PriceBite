import 'dart:convert';

enum OfferType {
  walkIn,
  preBook;

  String get displayName => this == OfferType.preBook ? 'Pre-book' : 'Walk-in';

  static OfferType fromString(String? val) {
    if (val != null && val.toLowerCase().contains('pre')) {
      return OfferType.preBook;
    }
    return OfferType.walkIn;
  }
}

/// Represents the offer details and fee structure for one dining platform.
class DineOutQuote {
  final String id;
  final String platformName; // "District", "Swiggy Dineout", "EazyDiner", or custom
  final OfferType offerType;
  final double platformOfferPercent;
  final double? platformOfferCap; // null or >0
  final double platformFlatDiscount; // flat ₹ restaurant discount when percent == 0
  final String? bankName;
  final double bankOfferPercent;
  final double? bankOfferCap; // null or >0
  final double bankFlatDiscount; // flat ₹ bank/wallet/UPI discount when percent == 0
  final double? bankOfferMinBill; // null or >0
  final double convenienceFee;
  final double creditsApplied; // existing wallet credits redeemed on bill
  final double coverCharge; // refundable/redeemable booking cover charge
  final double bookingAmount;
  final bool isBookingAdjusted; // switch: "adjusted against bill"
  final double cashbackValue; // in ₹

  const DineOutQuote({
    required this.id,
    required this.platformName,
    this.offerType = OfferType.walkIn,
    this.platformOfferPercent = 0.0,
    this.platformOfferCap,
    this.platformFlatDiscount = 0.0,
    this.bankName,
    this.bankOfferPercent = 0.0,
    this.bankOfferCap,
    this.bankFlatDiscount = 0.0,
    this.bankOfferMinBill,
    this.convenienceFee = 0.0,
    this.creditsApplied = 0.0,
    this.coverCharge = 0.0,
    this.bookingAmount = 0.0,
    this.isBookingAdjusted = true,
    this.cashbackValue = 0.0,
  });

  DineOutQuote copyWith({
    String? id,
    String? platformName,
    OfferType? offerType,
    double? platformOfferPercent,
    double? platformOfferCap,
    bool clearPlatformCap = false,
    double? platformFlatDiscount,
    String? bankName,
    double? bankOfferPercent,
    double? bankOfferCap,
    bool clearBankCap = false,
    double? bankFlatDiscount,
    double? bankOfferMinBill,
    bool clearBankMinBill = false,
    double? convenienceFee,
    double? creditsApplied,
    double? coverCharge,
    double? bookingAmount,
    bool? isBookingAdjusted,
    double? cashbackValue,
  }) {
    return DineOutQuote(
      id: id ?? this.id,
      platformName: platformName ?? this.platformName,
      offerType: offerType ?? this.offerType,
      platformOfferPercent: platformOfferPercent ?? this.platformOfferPercent,
      platformOfferCap: clearPlatformCap ? null : (platformOfferCap ?? this.platformOfferCap),
      platformFlatDiscount: platformFlatDiscount ?? this.platformFlatDiscount,
      bankName: bankName ?? this.bankName,
      bankOfferPercent: bankOfferPercent ?? this.bankOfferPercent,
      bankOfferCap: clearBankCap ? null : (bankOfferCap ?? this.bankOfferCap),
      bankFlatDiscount: bankFlatDiscount ?? this.bankFlatDiscount,
      bankOfferMinBill: clearBankMinBill ? null : (bankOfferMinBill ?? this.bankOfferMinBill),
      convenienceFee: convenienceFee ?? this.convenienceFee,
      creditsApplied: creditsApplied ?? this.creditsApplied,
      coverCharge: coverCharge ?? this.coverCharge,
      bookingAmount: bookingAmount ?? this.bookingAmount,
      isBookingAdjusted: isBookingAdjusted ?? this.isBookingAdjusted,
      cashbackValue: cashbackValue ?? this.cashbackValue,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'platformName': platformName,
      'offerType': offerType.name,
      'platformOfferPercent': platformOfferPercent,
      'platformOfferCap': platformOfferCap,
      if (platformFlatDiscount > 0) 'platformFlatDiscount': platformFlatDiscount,
      'bankName': bankName,
      'bankOfferPercent': bankOfferPercent,
      'bankOfferCap': bankOfferCap,
      if (bankFlatDiscount > 0) 'bankFlatDiscount': bankFlatDiscount,
      'bankOfferMinBill': bankOfferMinBill,
      'convenienceFee': convenienceFee,
      if (creditsApplied > 0) 'creditsApplied': creditsApplied,
      if (coverCharge > 0) 'coverCharge': coverCharge,
      'bookingAmount': bookingAmount,
      'isBookingAdjusted': isBookingAdjusted,
      'cashbackValue': cashbackValue,
    };
  }

  factory DineOutQuote.fromMap(Map<String, dynamic> map) {
    return DineOutQuote(
      id: map['id'] as String? ?? DateTime.now().microsecondsSinceEpoch.toString(),
      platformName: map['platformName'] as String? ?? 'District',
      offerType: OfferType.fromString(map['offerType'] as String?),
      platformOfferPercent: (map['platformOfferPercent'] as num?)?.toDouble() ?? 0.0,
      platformOfferCap: (map['platformOfferCap'] as num?)?.toDouble(),
      platformFlatDiscount: (map['platformFlatDiscount'] as num?)?.toDouble() ?? 0.0,
      bankName: map['bankName'] as String?,
      bankOfferPercent: (map['bankOfferPercent'] as num?)?.toDouble() ?? 0.0,
      bankOfferCap: (map['bankOfferCap'] as num?)?.toDouble(),
      bankFlatDiscount: (map['bankFlatDiscount'] as num?)?.toDouble() ?? 0.0,
      bankOfferMinBill: (map['bankOfferMinBill'] as num?)?.toDouble(),
      convenienceFee: (map['convenienceFee'] as num?)?.toDouble() ?? 0.0,
      creditsApplied: (map['creditsApplied'] as num?)?.toDouble() ?? 0.0,
      coverCharge: (map['coverCharge'] as num?)?.toDouble() ?? 0.0,
      bookingAmount: (map['bookingAmount'] as num?)?.toDouble() ?? 0.0,
      isBookingAdjusted: map['isBookingAdjusted'] as bool? ?? true,
      cashbackValue: (map['cashbackValue'] as num?)?.toDouble() ?? 0.0,
    );
  }

  String toJson() => json.encode(toMap());

  factory DineOutQuote.fromJson(String source) =>
      DineOutQuote.fromMap(json.decode(source) as Map<String, dynamic>);
}
