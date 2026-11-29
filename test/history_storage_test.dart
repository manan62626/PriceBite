import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/models/dine_out_quote.dart';
import 'package:pricebite/models/saved_dine_out_comparison.dart';
import 'package:pricebite/services/history_storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('HistoryStorageService Unit Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('getSavedDineOutComparisons returns empty list initially', () async {
      const service = HistoryStorageService();
      final list = await service.getSavedDineOutComparisons();
      expect(list, isEmpty);
    });

    test('saveDineOutComparison persists and retrieves comparison correctly', () async {
      const service = HistoryStorageService();

      final comparison = SavedDineOutComparison(
        id: 'comp_1',
        restaurantName: 'Toit',
        totalBill: 3500,
        notEligibleAmount: 500,
        createdAt: DateTime(2026, 11, 2, 21, 0),
        quotes: const [
          DineOutQuote(
            id: 'd1',
            platformName: 'District',
            platformOfferPercent: 20,
            platformOfferCap: 500,
          ),
          DineOutQuote(
            id: 'd2',
            platformName: 'Swiggy Dineout',
            platformOfferPercent: 25,
            bankName: 'HDFC Bank',
            bankOfferPercent: 10,
          ),
        ],
      );

      final success = await service.saveDineOutComparison(comparison);
      expect(success, isTrue);

      final saved = await service.getSavedDineOutComparisons();
      expect(saved.length, 1);
      expect(saved.first.restaurantName, 'Toit');
      expect(saved.first.quotes.length, 2);
      expect(saved.first.totalBill, 3500.0);
    });

    test('deleteDineOutComparison removes specific item', () async {
      const service = HistoryStorageService();

      final c1 = SavedDineOutComparison(
        id: 'c1',
        restaurantName: 'Social',
        totalBill: 2000,
        notEligibleAmount: 0,
        createdAt: DateTime.now(),
        quotes: const [],
      );
      final c2 = SavedDineOutComparison(
        id: 'c2',
        restaurantName: 'Bastian',
        totalBill: 5000,
        notEligibleAmount: 1000,
        createdAt: DateTime.now(),
        quotes: const [],
      );

      await service.saveDineOutComparison(c1);
      await service.saveDineOutComparison(c2);

      var list = await service.getSavedDineOutComparisons();
      expect(list.length, 2);

      await service.deleteDineOutComparison('c1');
      list = await service.getSavedDineOutComparisons();
      expect(list.length, 1);
      expect(list.first.id, 'c2');
    });
  });
}
