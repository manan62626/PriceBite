import 'package:flutter/material.dart';
import '../models/restaurant_deal.dart';

class RestaurantRepository {
  /// Empty list by default - all restaurants are loaded 100% dynamically from live GPS & platform APIs.
  static List<Restaurant> get nearbyRestaurants => const [];

  static Restaurant createCustomRestaurant({
    required String name,
    required String area,
  }) {
    final cleanId = 'search_${name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '_')}';
    return Restaurant(
      id: cleanId,
      name: name,
      cuisine: 'Multi-Cuisine, Dining',
      area: area.isNotEmpty ? area : 'Nearby',
      city: '',
      distanceKm: 0.0,
      rating: 4.2,
      reviewsCount: 150,
      priceForTwo: 1200.0,
      iconEmoji: cuisineEmoji('Multi-Cuisine'),
      isTrending: false,
      tags: ['Walk-in', 'Pre-book'],
      platformOffers: const {},
    );
  }

  static String cuisineEmoji(String cuisine) {
    final c = cuisine.toLowerCase();
    if (c.contains('cafe') || c.contains('coffee') || c.contains('beverage')) return '☕';
    if (c.contains('bar') || c.contains('pub') || c.contains('brew') || c.contains('beer')) return '🍻';
    if (c.contains('pizza') || c.contains('italian')) return '🍕';
    if (c.contains('chinese') || c.contains('asian') || c.contains('japanese') || c.contains('sushi') || c.contains('noodle')) return '🥢';
    if (c.contains('burger') || c.contains('fast') || c.contains('sandwich')) return '🍔';
    if (c.contains('bakery') || c.contains('dessert') || c.contains('sweet') || c.contains('cake') || c.contains('ice cream')) return '🍰';
    if (c.contains('indian') || c.contains('mughlai') || c.contains('tandoor') || c.contains('north') || c.contains('biryani')) return '🍛';
    if (c.contains('bbq') || c.contains('grill') || c.contains('barbecue') || c.contains('kebab')) return '🍖';
    if (c.contains('seafood') || c.contains('fish')) return '🐟';
    if (c.contains('tea') || c.contains('chai')) return '🫖';
    return '🍽️';
  }

  static Color cuisineColor(String cuisine) {
    final c = cuisine.toLowerCase();
    if (c.contains('cafe') || c.contains('coffee')) return const Color(0xFF6D4C41);
    if (c.contains('bar') || c.contains('pub') || c.contains('brew')) return const Color(0xFF5E35B1);
    if (c.contains('pizza') || c.contains('italian')) return const Color(0xFF2E7D32);
    if (c.contains('chinese') || c.contains('asian')) return const Color(0xFFC62828);
    if (c.contains('burger') || c.contains('fast')) return const Color(0xFFE65100);
    if (c.contains('bakery') || c.contains('dessert') || c.contains('sweet')) return const Color(0xFFAD1457);
    if (c.contains('indian') || c.contains('mughlai') || c.contains('north') || c.contains('biryani')) return const Color(0xFFBF360C);
    if (c.contains('bbq') || c.contains('grill')) return const Color(0xFF4E342E);
    if (c.contains('seafood') || c.contains('fish')) return const Color(0xFF0277BD);
    return const Color(0xFF1E3A2F);
  }
}
