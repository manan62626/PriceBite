class PlatformAccount {
  final String platformKey; // 'district', 'swiggy', 'eazydiner'
  final String displayName;
  final bool isLoggedIn;
  final String userName;
  final String phoneNumber;
  final double availableCredits;
  final String creditName; // e.g. 'Swiggy Dinecash'
  final String membership; // e.g. 'Swiggy One', 'EazyDiner Prime', 'District VIP'
  final List<String> savedCards;
  final DateTime lastUpdated;

  const PlatformAccount({
    required this.platformKey,
    required this.displayName,
    this.isLoggedIn = false,
    this.userName = '',
    this.phoneNumber = '',
    this.availableCredits = 0.0,
    required this.creditName,
    this.membership = 'None',
    this.savedCards = const [],
    required this.lastUpdated,
  });

  PlatformAccount copyWith({
    String? platformKey,
    String? displayName,
    bool? isLoggedIn,
    String? userName,
    String? phoneNumber,
    double? availableCredits,
    String? creditName,
    String? membership,
    List<String>? savedCards,
    DateTime? lastUpdated,
  }) {
    return PlatformAccount(
      platformKey: platformKey ?? this.platformKey,
      displayName: displayName ?? this.displayName,
      isLoggedIn: isLoggedIn ?? this.isLoggedIn,
      userName: userName ?? this.userName,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      availableCredits: availableCredits ?? this.availableCredits,
      creditName: creditName ?? this.creditName,
      membership: membership ?? this.membership,
      savedCards: savedCards ?? this.savedCards,
      lastUpdated: lastUpdated ?? this.lastUpdated,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'platformKey': platformKey,
      'displayName': displayName,
      'isLoggedIn': isLoggedIn,
      'userName': userName,
      'phoneNumber': phoneNumber,
      'availableCredits': availableCredits,
      'creditName': creditName,
      'membership': membership,
      'savedCards': savedCards,
      'lastUpdated': lastUpdated.toIso8601String(),
    };
  }

  factory PlatformAccount.fromJson(Map<String, dynamic> json) {
    return PlatformAccount(
      platformKey: json['platformKey'] as String? ?? 'swiggy',
      displayName: json['displayName'] as String? ?? 'Platform',
      isLoggedIn: json['isLoggedIn'] as bool? ?? false,
      userName: json['userName'] as String? ?? '',
      phoneNumber: json['phoneNumber'] as String? ?? '',
      availableCredits: (json['availableCredits'] as num?)?.toDouble() ?? 0.0,
      creditName: json['creditName'] as String? ?? 'Credits',
      membership: json['membership'] as String? ?? 'None',
      savedCards: (json['savedCards'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      lastUpdated: json['lastUpdated'] != null
          ? DateTime.tryParse(json['lastUpdated'] as String) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  static PlatformAccount defaultDistrict() => PlatformAccount(
        platformKey: 'district',
        displayName: 'District (by Zomato)',
        isLoggedIn: false,
        userName: 'User',
        phoneNumber: '',
        availableCredits: 0.0,
        creditName: 'District Credits',
        membership: 'District VIP',
        savedCards: ['HDFC Regalia Gold', 'ICICI Sapphiro'],
        lastUpdated: DateTime.now(),
      );

  static PlatformAccount defaultSwiggy() => PlatformAccount(
        platformKey: 'swiggy',
        displayName: 'Swiggy Dineout',
        isLoggedIn: false,
        userName: 'User',
        phoneNumber: '',
        availableCredits: 0.0,
        creditName: 'Swiggy Dinecash',
        membership: 'Swiggy One',
        savedCards: ['HDFC Swiggy Credit Card', 'Axis Bank Atlas'],
        lastUpdated: DateTime.now(),
      );

  static PlatformAccount defaultEazyDiner() => PlatformAccount(
        platformKey: 'eazydiner',
        displayName: 'EazyDiner',
        isLoggedIn: false,
        userName: 'User',
        phoneNumber: '',
        availableCredits: 0.0,
        creditName: 'EazyPoints & Wallet',
        membership: 'EazyDiner Prime',
        savedCards: ['IndusInd EazyDiner Card', 'SBI Cashback'],
        lastUpdated: DateTime.now(),
      );

  static PlatformAccount defaultMagicpin() => PlatformAccount(
        platformKey: 'magicpin',
        displayName: 'Magicpin',
        isLoggedIn: false,
        userName: 'User',
        phoneNumber: '',
        availableCredits: 0.0,
        creditName: 'Magicredits',
        membership: 'Magicpin Pro',
        savedCards: ['UPI', 'HDFC Bank Cards'],
        lastUpdated: DateTime.now(),
      );
}
