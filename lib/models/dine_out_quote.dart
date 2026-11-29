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
  final String? bankName;
  final double bankOfferPercent;
  final double? bankOfferCap; // null or >0
  final double? bankOfferMinBill; // null or >0
  final double convenienceFee;
  final double bookingAmount;
  final bool isBookingAdjusted; // switch: "adjusted against bill"
  final double cashbackValue; // in ₹

  const DineOutQuote({
    required this.id,
    required this.platformName,
    this.offerType = OfferType.walkIn,
    this.platformOfferPercent = 0.0,
    this.platformOfferCap,
    this.bankName,
    this.bankOfferPercent = 0.0,
    this.bankOfferCap,
    this.bankOfferMinBill,
    this.convenienceFee = 0.0,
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
    String? bankName,
    double? bankOfferPercent,
    double? bankOfferCap,
    bool clearBankCap = false,
    double? bankOfferMinBill,
    bool clearBankMinBill = false,
    double? convenienceFee,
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
      bankName: bankName ?? this.bankName,
      bankOfferPercent: bankOfferPercent ?? this.bankOfferPercent,
      bankOfferCap: clearBankCap ? null : (bankOfferCap ?? this.bankOfferCap),
      bankOfferMinBill: clearBankMinBill ? null : (bankOfferMinBill ?? this.bankOfferMinBill),
      convenienceFee: convenienceFee ?? this.convenienceFee,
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
      'bankName': bankName,
      'bankOfferPercent': bankOfferPercent,
      'bankOfferCap': bankOfferCap,
      'bankOfferMinBill': bankOfferMinBill,
      'convenienceFee': convenienceFee,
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
      bankName: map['bankName'] as String?,
      bankOfferPercent: (map['bankOfferPercent'] as num?)?.toDouble() ?? 0.0,
      bankOfferCap: (map['bankOfferCap'] as num?)?.toDouble(),
      bankOfferMinBill: (map['bankOfferMinBill'] as num?)?.toDouble(),
      convenienceFee: (map['convenienceFee'] as num?)?.toDouble() ?? 0.0,
      bookingAmount: (map['bookingAmount'] as num?)?.toDouble() ?? 0.0,
      isBookingAdjusted: map['isBookingAdjusted'] as bool? ?? true,
      cashbackValue: (map['cashbackValue'] as num?)?.toDouble() ?? 0.0,
    );
  }

  String toJson() => json.encode(toMap());

  factory DineOutQuote.fromJson(String source) =>
      DineOutQuote.fromMap(json.decode(source) as Map<String, dynamic>);
}
