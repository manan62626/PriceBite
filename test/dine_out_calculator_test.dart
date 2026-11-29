import 'package:flutter_test/flutter_test.dart';
import 'package:pricebite/logic/dine_out_calculator.dart';
import 'package:pricebite/models/dine_out_quote.dart';

void main() {
  group('DineOutCalculator Unit Tests', () {
    test('Calculates basic platform offer with no cap or bank offer', () {
      // Bill: ₹2000, Not Eligible: ₹0 => Eligible: ₹2000
      // Platform offer: 20% => Platform discount: ₹400
      // After platform: ₹1600
      // Bank discount: ₹0
      // Convenience: ₹0 => Payable: ₹1600
      // Total spent: ₹1600
      // Cashback: ₹0 => Effective cost: ₹1600
      // Savings vs bill: ₹400
      const quote = DineOutQuote(
        id: '1',
        platformName: 'District',
        platformOfferPercent: 20,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 2000,
        notEligible: 0,
        quote: quote,
      );

      expect(result.eligible, 2000.0);
      expect(result.platformDiscount, 400.0);
      expect(result.afterPlatform, 1600.0);
      expect(result.bankDiscount, 0.0);
      expect(result.payable, 1600.0);
      expect(result.totalSpent, 1600.0);
      expect(result.effectiveCost, 1600.0);
      expect(result.savingsVsBill, 400.0);
    });

    test('Respects notEligible amount (e.g. alcohol) for platform offer', () {
      // Bill: ₹3000, Not Eligible: ₹1000 => Eligible: ₹2000
      // Platform offer: 25% => 25% of ₹2000 = ₹500
      // After platform: 3000 - 500 = ₹2500
      const quote = DineOutQuote(
        id: '1',
        platformName: 'Swiggy Dineout',
        platformOfferPercent: 25,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 3000,
        notEligible: 1000,
        quote: quote,
      );

      expect(result.eligible, 2000.0);
      expect(result.platformDiscount, 500.0);
      expect(result.afterPlatform, 2500.0);
    });

    test('Caps platform offer when discount exceeds cap', () {
      // Bill: ₹5000, Eligible: ₹5000
      // Platform offer: 30% = ₹1500, but cap is ₹500
      // Platform discount: ₹500
      // After platform: ₹4500
      const quote = DineOutQuote(
        id: '1',
        platformName: 'EazyDiner',
        platformOfferPercent: 30,
        platformOfferCap: 500,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 5000,
        notEligible: 0,
        quote: quote,
      );

      expect(result.platformDiscount, 500.0);
      expect(result.afterPlatform, 4500.0);
    });

    test('Applies bank discount on afterPlatform amount when minimum bill is satisfied', () {
      // Bill: ₹4000, Platform: 20% (₹800) => After platform: ₹3200
      // Bank offer: 15% with cap ₹300, min bill ₹2500
      // After platform ₹3200 >= min bill ₹2500 => bankMinBillMet is true
      // 15% of ₹3200 = ₹480 => capped at ₹300
      // Payable: 3200 - 300 = ₹2900
      const quote = DineOutQuote(
        id: '1',
        platformName: 'District',
        platformOfferPercent: 20,
        bankName: 'HDFC Bank',
        bankOfferPercent: 15,
        bankOfferCap: 300,
        bankOfferMinBill: 2500,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 4000,
        notEligible: 0,
        quote: quote,
      );

      expect(result.platformDiscount, 800.0);
      expect(result.afterPlatform, 3200.0);
      expect(result.bankMinBillMet, true);
      expect(result.bankDiscount, 300.0);
      expect(result.payable, 2900.0);
      expect(result.effectiveCost, 2900.0);
    });

    test('Does NOT apply bank discount if afterPlatform is below minimum bill', () {
      // Bill: ₹2000, Platform: 20% (₹400) => After platform: ₹1600
      // Bank min bill: ₹2000
      // Since ₹1600 < ₹2000, bank discount must be 0
      const quote = DineOutQuote(
        id: '1',
        platformName: 'Swiggy Dineout',
        platformOfferPercent: 20,
        bankName: 'ICICI Bank',
        bankOfferPercent: 10,
        bankOfferMinBill: 2000,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 2000,
        notEligible: 0,
        quote: quote,
      );

      expect(result.afterPlatform, 1600.0);
      expect(result.bankMinBillMet, false);
      expect(result.bankDiscount, 0.0);
      expect(result.payable, 1600.0);
    });

    test('Includes convenience fee and unadjusted booking amount correctly', () {
      // Bill: ₹1000, Platform: 10% (₹100) => After platform: ₹900
      // Convenience fee: ₹25 => Payable: ₹925
      // Booking amount: ₹100, isBookingAdjusted: false => totalSpent: 925 + 100 = 1025
      // Cashback: ₹50 => effectiveCost: 1025 - 50 = 975
      const quote = DineOutQuote(
        id: '1',
        platformName: 'EazyDiner',
        platformOfferPercent: 10,
        convenienceFee: 25,
        bookingAmount: 100,
        isBookingAdjusted: false,
        cashbackValue: 50,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 1000,
        notEligible: 0,
        quote: quote,
      );

      expect(result.payable, 925.0);
      expect(result.totalSpent, 1025.0);
      expect(result.effectiveCost, 975.0);
      expect(result.savingsVsBill, 25.0);
    });

    test('Booking amount adjusted against bill adds 0 to totalSpent', () {
      // Bill: ₹1000, Platform: 10% (₹100) => After platform: ₹900
      // Booking amount: ₹200, isBookingAdjusted: true => adds 0 to totalSpent
      const quote = DineOutQuote(
        id: '1',
        platformName: 'District',
        platformOfferPercent: 10,
        bookingAmount: 200,
        isBookingAdjusted: true,
      );

      final result = DineOutCalculator.calculateBreakdown(
        bill: 1000,
        notEligible: 0,
        quote: quote,
      );

      expect(result.payable, 900.0);
      expect(result.totalSpent, 900.0);
    });

    test('evaluate ranks platforms by effectiveCost and identifies the winner', () {
      const district = DineOutQuote(
        id: 'district',
        platformName: 'District',
        platformOfferPercent: 15, // 15% of 3000 = 450. After: 2550
        bankName: 'HDFC Bank',
        bankOfferPercent: 10, // 10% of 2550 = 255. Payable: 2295
      );

      const swiggyDineout = DineOutQuote(
        id: 'swiggy',
        platformName: 'Swiggy Dineout',
        platformOfferPercent: 20, // 20% of 3000 = 600. After: 2400
        bankName: 'Axis Bank',
        bankOfferPercent: 10, // 10% of 2400 = 240. Payable: 2160 (Cheapest!)
      );

      const eazydiner = DineOutQuote(
        id: 'eazydiner',
        platformName: 'EazyDiner',
        platformOfferPercent: 25, // 25% of 3000 = 750, but cap ₹400 => 400. After: 2600
        platformOfferCap: 400,
        convenienceFee: 30, // Payable: 2630
        cashbackValue: 100, // Effective: 2530
      );

      final comp = DineOutCalculator.evaluate(
        restaurantName: 'Toit',
        totalBill: 3000,
        notEligibleAmount: 0,
        quotes: [district, swiggyDineout, eazydiner],
      );

      expect(comp.winner?.quote.platformName, 'Swiggy Dineout');
      expect(comp.winner?.effectiveCost, 2160.0);
      expect(comp.maxSavingsVsBill, 840.0); // 3000 - 2160
      expect(comp.rankedBreakdowns.length, 3);
      expect(comp.rankedBreakdowns[0].quote.platformName, 'Swiggy Dineout');
      expect(comp.rankedBreakdowns[1].quote.platformName, 'District');
      expect(comp.rankedBreakdowns[2].quote.platformName, 'EazyDiner');
    });
  });
}
