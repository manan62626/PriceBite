import 'dart:convert';
import '../logic/dine_out_calculator.dart';
import 'dine_out_quote.dart';

/// Represents a saved dine-out price comparison stored on the user's device.
class SavedDineOutComparison {
  final String id;
  final String? restaurantId;
  final Map<String, dynamic>? restaurantJson;
  final String restaurantName;
  final double totalBill;
  final double notEligibleAmount;
  final int splitCount;
  final DateTime? bookingDate;
  final String? bookingSlot;
  final DateTime createdAt;
  final List<DineOutQuote> quotes;

  const SavedDineOutComparison({
    required this.id,
    this.restaurantId,
    this.restaurantJson,
    required this.restaurantName,
    required this.totalBill,
    required this.notEligibleAmount,
    this.splitCount = 1,
    this.bookingDate,
    this.bookingSlot,
    required this.createdAt,
    required this.quotes,
  });

  /// Evaluates and returns the calculation result for this saved comparison.
  DineOutComparisonResult get evaluation {
    return DineOutCalculator.evaluate(
      restaurantName: restaurantName,
      totalBill: totalBill,
      notEligibleAmount: notEligibleAmount,
      quotes: quotes,
    );
  }

  /// The winning platform breakdown.
  DineOutBreakdown? get winnerBreakdown => evaluation.winner;

  /// Maximum savings vs paying the restaurant directly.
  double get maxSavingsVsBill => evaluation.maxSavingsVsBill;

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      if (restaurantId != null && restaurantId!.isNotEmpty) 'restaurantId': restaurantId,
      if (restaurantJson != null) 'restaurantJson': restaurantJson,
      'restaurantName': restaurantName,
      'totalBill': totalBill,
      'notEligibleAmount': notEligibleAmount,
      if (splitCount > 1) 'splitCount': splitCount,
      if (bookingDate != null) 'bookingDate': bookingDate!.toIso8601String(),
      if (bookingSlot != null && bookingSlot!.isNotEmpty) 'bookingSlot': bookingSlot,
      'createdAt': createdAt.toIso8601String(),
      'quotes': quotes.map((q) => q.toMap()).toList(),
    };
  }

  factory SavedDineOutComparison.fromMap(Map<String, dynamic> map) {
    return SavedDineOutComparison(
      id: map['id'] as String? ?? DateTime.now().microsecondsSinceEpoch.toString(),
      restaurantId: map['restaurantId'] as String?,
      restaurantJson: (map['restaurantJson'] as Map?)?.cast<String, dynamic>(),
      restaurantName: map['restaurantName'] as String? ?? 'Restaurant',
      totalBill: (map['totalBill'] as num?)?.toDouble() ?? 0.0,
      notEligibleAmount: (map['notEligibleAmount'] as num?)?.toDouble() ?? 0.0,
      splitCount: (map['splitCount'] as num?)?.toInt() ?? 1,
      bookingDate: map['bookingDate'] != null
          ? DateTime.tryParse(map['bookingDate'] as String)
          : null,
      bookingSlot: map['bookingSlot'] as String?,
      createdAt: map['createdAt'] != null
          ? DateTime.tryParse(map['createdAt'] as String) ?? DateTime.now()
          : DateTime.now(),
      quotes: (map['quotes'] as List<dynamic>?)
              ?.map((item) => DineOutQuote.fromMap(item as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }

  String toJson() => json.encode(toMap());

  factory SavedDineOutComparison.fromJson(String source) =>
      SavedDineOutComparison.fromMap(json.decode(source) as Map<String, dynamic>);
}
