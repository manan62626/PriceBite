export 'dine_out_quote.dart' show OfferType;

class OfferDetail {
  final double percentage; // e.g. 20.0 for 20%
  final double capAmount; // 0.0 means uncapped
  final double coverAmount; // upfront booking/cover amount
  final bool adjustedAgainstBill;
  final double convenienceFee;
  final String couponCode;
  final double couponPercentage;
  final double couponCap;
  final double minBill;
  final String description;
  final bool isVoucher;

  const OfferDetail({
    this.percentage = 0.0,
    this.capAmount = 0.0,
    this.coverAmount = 0.0,
    this.adjustedAgainstBill = true,
    this.convenienceFee = 0.0,
    this.couponCode = '',
    this.couponPercentage = 0.0,
    this.couponCap = 0.0,
    this.minBill = 0.0,
    this.description = '',
    this.isVoucher = false,
  });

  OfferDetail copyWith({
    double? percentage,
    double? capAmount,
    double? coverAmount,
    bool? adjustedAgainstBill,
    double? convenienceFee,
    String? couponCode,
    double? couponPercentage,
    double? couponCap,
    double? minBill,
    String? description,
    bool? isVoucher,
  }) {
    return OfferDetail(
      percentage: percentage ?? this.percentage,
      capAmount: capAmount ?? this.capAmount,
      coverAmount: coverAmount ?? this.coverAmount,
      adjustedAgainstBill: adjustedAgainstBill ?? this.adjustedAgainstBill,
      convenienceFee: convenienceFee ?? this.convenienceFee,
      couponCode: couponCode ?? this.couponCode,
      couponPercentage: couponPercentage ?? this.couponPercentage,
      couponCap: couponCap ?? this.couponCap,
      minBill: minBill ?? this.minBill,
      description: description ?? this.description,
      isVoucher: isVoucher ?? this.isVoucher,
    );
  }

  Map<String, dynamic> toJson() => {
        'percentage': percentage,
        'capAmount': capAmount,
        'coverAmount': coverAmount,
        'adjustedAgainstBill': adjustedAgainstBill,
        'convenienceFee': convenienceFee,
        'couponCode': couponCode,
        'couponPercentage': couponPercentage,
        'couponCap': couponCap,
        'minBill': minBill,
        'description': description,
        'isVoucher': isVoucher,
      };

  factory OfferDetail.fromJson(Map<String, dynamic> json) => OfferDetail(
        percentage: (json['percentage'] as num?)?.toDouble() ?? 0.0,
        capAmount: (json['capAmount'] as num?)?.toDouble() ?? 0.0,
        coverAmount: (json['coverAmount'] as num?)?.toDouble() ?? 0.0,
        adjustedAgainstBill: json['adjustedAgainstBill'] as bool? ?? true,
        convenienceFee: (json['convenienceFee'] as num?)?.toDouble() ?? 0.0,
        couponCode: json['couponCode'] as String? ?? '',
        couponPercentage: (json['couponPercentage'] as num?)?.toDouble() ?? 0.0,
        couponCap: (json['couponCap'] as num?)?.toDouble() ?? 0.0,
        minBill: (json['minBill'] as num?)?.toDouble() ?? 0.0,
        description: json['description'] as String? ?? '',
        isVoucher: json['isVoucher'] as bool? ?? false,
      );
}

class BankOfferDetail {
  final String bankName; // e.g. "HDFC Bank Cards"
  final double percentage; // e.g. 15.0
  final double capAmount; // e.g. 500.0
  final double minBill; // e.g. 2000.0

  const BankOfferDetail({
    this.bankName = '',
    this.percentage = 0.0,
    this.capAmount = 0.0,
    this.minBill = 0.0,
  });

  Map<String, dynamic> toJson() => {
        'bankName': bankName,
        'percentage': percentage,
        'capAmount': capAmount,
        'minBill': minBill,
      };

  factory BankOfferDetail.fromJson(Map<String, dynamic> json) =>
      BankOfferDetail(
        bankName: json['bankName'] as String? ?? '',
        percentage: (json['percentage'] as num?)?.toDouble() ?? 0.0,
        capAmount: (json['capAmount'] as num?)?.toDouble() ?? 0.0,
        minBill: (json['minBill'] as num?)?.toDouble() ?? 0.0,
      );
}

class PlatformDiningOffer {
  final String platformKey; // 'district', 'swiggy', 'eazydiner', 'magicpin'
  final String platformName; // 'District', 'Swiggy Dineout', 'EazyDiner', 'Magicpin'
  final OfferDetail preBook;
  final OfferDetail walkIn;
  final BankOfferDetail bankOffer;
  final String payBillDeepLink;
  final String payBillWebUrl;

  const PlatformDiningOffer({
    required this.platformKey,
    required this.platformName,
    required this.preBook,
    required this.walkIn,
    this.bankOffer = const BankOfferDetail(),
    required this.payBillDeepLink,
    required this.payBillWebUrl,
  });

  PlatformDiningOffer copyWith({
    String? platformKey,
    String? platformName,
    OfferDetail? preBook,
    OfferDetail? walkIn,
    BankOfferDetail? bankOffer,
    String? payBillDeepLink,
    String? payBillWebUrl,
  }) {
    return PlatformDiningOffer(
      platformKey: platformKey ?? this.platformKey,
      platformName: platformName ?? this.platformName,
      preBook: preBook ?? this.preBook,
      walkIn: walkIn ?? this.walkIn,
      bankOffer: bankOffer ?? this.bankOffer,
      payBillDeepLink: payBillDeepLink ?? this.payBillDeepLink,
      payBillWebUrl: payBillWebUrl ?? this.payBillWebUrl,
    );
  }

  Map<String, dynamic> toJson() => {
        'platformKey': platformKey,
        'platformName': platformName,
        'preBook': preBook.toJson(),
        'walkIn': walkIn.toJson(),
        'bankOffer': bankOffer.toJson(),
        'payBillDeepLink': payBillDeepLink,
        'payBillWebUrl': payBillWebUrl,
      };

  factory PlatformDiningOffer.fromJson(Map<String, dynamic> json) =>
      PlatformDiningOffer(
        platformKey: json['platformKey'] as String? ?? '',
        platformName: json['platformName'] as String? ?? '',
        preBook: json['preBook'] != null
            ? OfferDetail.fromJson(json['preBook'] as Map<String, dynamic>)
            : const OfferDetail(),
        walkIn: json['walkIn'] != null
            ? OfferDetail.fromJson(json['walkIn'] as Map<String, dynamic>)
            : const OfferDetail(),
        bankOffer: json['bankOffer'] != null
            ? BankOfferDetail.fromJson(
                json['bankOffer'] as Map<String, dynamic>)
            : const BankOfferDetail(),
        payBillDeepLink: json['payBillDeepLink'] as String? ?? '',
        payBillWebUrl: json['payBillWebUrl'] as String? ?? '',
      );
}

class Restaurant {
  final String id;
  final String name;
  final String cuisine;
  final String area;
  final String city;
  final double distanceKm;
  final double? lat;
  final double? lng;
  final bool hasVerifiedCoords;
  final double rating;
  final int reviewsCount;
  final double priceForTwo;
  final String iconEmoji;
  final bool isTrending;
  final String? imageUrl;
  final List<String> galleryImages;
  final List<String> menuImages;
  final String? phone;
  final bool? isOpenNow;
  final List<String> tags;
  final List<String> aliases;
  final String? googlePlaceId;
  final String? googleMapsUri;
  final Map<String, PlatformDiningOffer> platformOffers;

  const Restaurant({
    required this.id,
    required this.name,
    required this.cuisine,
    required this.area,
    required this.city,
    required this.distanceKm,
    this.lat,
    this.lng,
    this.hasVerifiedCoords = false,
    required this.rating,
    this.reviewsCount = 1200,
    required this.priceForTwo,
    this.iconEmoji = '🍽️',
    this.isTrending = false,
    this.imageUrl,
    this.galleryImages = const [],
    this.menuImages = const [],
    this.phone,
    this.isOpenNow,
    this.tags = const [],
    this.aliases = const [],
    this.googlePlaceId,
    this.googleMapsUri,
    required this.platformOffers,
  });

  Restaurant copyWith({
    String? id,
    String? name,
    String? cuisine,
    String? area,
    String? city,
    double? distanceKm,
    double? lat,
    double? lng,
    bool? hasVerifiedCoords,
    double? rating,
    int? reviewsCount,
    double? priceForTwo,
    String? iconEmoji,
    bool? isTrending,
    String? imageUrl,
    List<String>? galleryImages,
    List<String>? menuImages,
    String? phone,
    bool? isOpenNow,
    List<String>? tags,
    List<String>? aliases,
    String? googlePlaceId,
    String? googleMapsUri,
    Map<String, PlatformDiningOffer>? platformOffers,
  }) =>
      Restaurant(
        id: id ?? this.id,
        name: name ?? this.name,
        cuisine: cuisine ?? this.cuisine,
        area: area ?? this.area,
        city: city ?? this.city,
        distanceKm: distanceKm ?? this.distanceKm,
        lat: lat ?? this.lat,
        lng: lng ?? this.lng,
        hasVerifiedCoords: hasVerifiedCoords ?? this.hasVerifiedCoords,
        rating: rating ?? this.rating,
        reviewsCount: reviewsCount ?? this.reviewsCount,
        priceForTwo: priceForTwo ?? this.priceForTwo,
        iconEmoji: iconEmoji ?? this.iconEmoji,
        isTrending: isTrending ?? this.isTrending,
        imageUrl: imageUrl ?? this.imageUrl,
        galleryImages: galleryImages ?? this.galleryImages,
        menuImages: menuImages ?? this.menuImages,
        phone: phone ?? this.phone,
        isOpenNow: isOpenNow ?? this.isOpenNow,
        tags: tags ?? this.tags,
        aliases: aliases ?? this.aliases,
        googlePlaceId: googlePlaceId ?? this.googlePlaceId,
        googleMapsUri: googleMapsUri ?? this.googleMapsUri,
        platformOffers: platformOffers ?? this.platformOffers,
      );

  /// Returns the maximum discount percentage available at this restaurant across all platforms
  double get maxDiscountPercentage {
    double maxVal = 0.0;
    for (final offer in platformOffers.values) {
      if (offer.preBook.percentage > maxVal) maxVal = offer.preBook.percentage;
      if (offer.walkIn.percentage > maxVal) maxVal = offer.walkIn.percentage;
    }
    return maxVal;
  }

  /// Returns the highest direct dine-in/pre-book discount percentage, ignoring voucher-only deals.
  double get maxDirectDiscountPercentage {
    double maxVal = 0.0;
    for (final offer in platformOffers.values) {
      if (!offer.preBook.isVoucher && offer.preBook.percentage > maxVal) {
        maxVal = offer.preBook.percentage;
      }
      if (!offer.walkIn.isVoucher && offer.walkIn.percentage > maxVal) {
        maxVal = offer.walkIn.percentage;
      }
    }
    return maxVal;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'cuisine': cuisine,
        'area': area,
        'city': city,
        'distanceKm': distanceKm,
        if (lat != null) 'lat': lat,
        if (lng != null) 'lng': lng,
        'hasVerifiedCoords': hasVerifiedCoords,
        'rating': rating,
        'reviewsCount': reviewsCount,
        'priceForTwo': priceForTwo,
        'iconEmoji': iconEmoji,
        'isTrending': isTrending,
        if (imageUrl != null && imageUrl!.isNotEmpty) 'imageUrl': imageUrl,
        if (galleryImages.isNotEmpty) 'galleryImages': galleryImages,
        if (menuImages.isNotEmpty) 'menuImages': menuImages,
        if (phone != null && phone!.isNotEmpty) 'phone': phone,
        if (isOpenNow != null) 'isOpenNow': isOpenNow,
        'tags': tags,
        if (aliases.isNotEmpty) 'aliases': aliases,
        if (googlePlaceId != null && googlePlaceId!.isNotEmpty) 'googlePlaceId': googlePlaceId,
        if (googleMapsUri != null && googleMapsUri!.isNotEmpty) 'googleMapsUri': googleMapsUri,
        'platformOffers':
            platformOffers.map((k, v) => MapEntry(k, v.toJson())),
      };

  factory Restaurant.fromJson(Map<String, dynamic> json) => Restaurant(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        cuisine: json['cuisine'] as String? ?? '',
        area: json['area'] as String? ?? '',
        city: json['city'] as String? ?? '',
        distanceKm: (json['distanceKm'] as num?)?.toDouble() ?? 0.0,
        lat: (json['lat'] as num?)?.toDouble(),
        lng: (json['lng'] as num?)?.toDouble(),
        hasVerifiedCoords: json['hasVerifiedCoords'] as bool? ?? false,
        rating: (json['rating'] as num?)?.toDouble() ?? 4.2,
        reviewsCount: (json['reviewsCount'] as num?)?.toInt() ?? 500,
        priceForTwo: (json['priceForTwo'] as num?)?.toDouble() ?? 1200.0,
        iconEmoji: json['iconEmoji'] as String? ?? '🍽️',
        isTrending: json['isTrending'] as bool? ?? false,
        imageUrl: json['imageUrl'] as String?,
        galleryImages: (json['galleryImages'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        menuImages: (json['menuImages'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        phone: json['phone'] as String?,
        isOpenNow: json['isOpenNow'] as bool?,
        tags: (json['tags'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        aliases: (json['aliases'] as List<dynamic>?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        googlePlaceId: json['googlePlaceId'] as String?,
        googleMapsUri: json['googleMapsUri'] as String?,
        platformOffers: (json['platformOffers'] as Map<String, dynamic>?)?.map(
              (k, v) => MapEntry(
                k,
                PlatformDiningOffer.fromJson(v as Map<String, dynamic>),
              ),
            ) ??
            const {},
      );
}
