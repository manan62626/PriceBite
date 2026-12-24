import 'dart:async';
import 'package:geolocator/geolocator.dart';
import '../models/restaurant_deal.dart';
import 'discovery/location_resolver.dart';
import 'discovery/platform_feed_fetchers.dart';

export 'discovery/location_resolver.dart' show LocationDetails, LocationSearchResult;

/// Orchestrates dynamic location resolution, cross-platform dining discovery,
/// duplicate restaurant merging, and cross-platform restaurant search.
class NearbyService {
  static Future<Position?> getCurrentPosition({bool forceFresh = false}) =>
      LocationResolver.getCurrentPosition(forceFresh: forceFresh);

  static Future<LocationDetails> getAreaDetails(double lat, double lng) =>
      LocationResolver.getAreaDetails(lat, lng);

  static Future<String?> getAreaName(double lat, double lng) =>
      LocationResolver.getAreaName(lat, lng);

  static Future<({
    String cityName,
    String eazyCitySlug,
    String? eazyLocationSlug,
    String swiggyCity,
    String districtPath,
  })> resolveCityLocations(double lat, double lng) =>
      LocationResolver.resolveCityLocations(lat, lng);

  static Future<({String citySlug, String? locationSlug})> resolveEazyLocation(
    double lat,
    double lng,
  ) =>
      LocationResolver.resolveEazyLocation(lat, lng);

  static Future<List<LocationSearchResult>> searchLocations(
    String query, {
    double? biasLat,
    double? biasLng,
  }) =>
      LocationResolver.searchLocations(query, biasLat: biasLat, biasLng: biasLng);

  static Future<LocationSearchResult?> resolveSearchResultCoordinates(
    LocationSearchResult hit,
  ) =>
      LocationResolver.resolveSearchResultCoordinates(hit);

  static Future<({
    String restaurantQuery,
    String? locationHint,
    double? targetLat,
    double? targetLng,
  })> parseQueryWithLocation(
    String rawQuery, {
    double? biasLat,
    double? biasLng,
  }) =>
      LocationResolver.parseQueryWithLocation(rawQuery, biasLat: biasLat, biasLng: biasLng);

  static bool matchesLocationHint({
    required String? locationHint,
    String area = '',
    String city = '',
    String urlSlug = '',
    double? lat,
    double? lng,
  }) =>
      LocationResolver.matchesLocationHint(
        locationHint: locationHint,
        area: area,
        city: city,
        urlSlug: urlSlug,
        lat: lat,
        lng: lng,
      );

  static Future<List<Restaurant>> fetchMagicpinDiningRestaurants({
    required double lat,
    required double lng,
  }) =>
      PlatformFeedFetchers.fetchMagicpinDiningRestaurants(lat: lat, lng: lng);

  static Future<List<Restaurant>> fetchEazyDinerRestaurants({
    required double lat,
    required double lng,
  }) =>
      PlatformFeedFetchers.fetchEazyDinerRestaurants(lat: lat, lng: lng);

  static Future<List<Restaurant>> fetchSwiggyDineoutRestaurants({
    required double lat,
    required double lng,
  }) =>
      PlatformFeedFetchers.fetchSwiggyDineoutRestaurants(lat: lat, lng: lng);

  static Future<List<Restaurant>> fetchDistrictDiningRestaurants({
    required double lat,
    required double lng,
  }) =>
      PlatformFeedFetchers.fetchDistrictDiningRestaurants(lat: lat, lng: lng);

  static Future<List<Restaurant>> fetchNearbyRestaurants({
    required double lat,
    required double lng,
    int radiusMeters = 8000,
  }) async {
    try {
      final quad = await Future.wait([
        fetchMagicpinDiningRestaurants(lat: lat, lng: lng),
        fetchEazyDinerRestaurants(lat: lat, lng: lng),
        fetchSwiggyDineoutRestaurants(lat: lat, lng: lng),
        fetchDistrictDiningRestaurants(lat: lat, lng: lng),
      ]);
      return await PlatformFeedFetchers.mergeAndPersist(
        magicpinRestaurants: quad[0],
        eazyRestaurants: quad[1],
        swiggyRestaurants: quad[2],
        districtRestaurants: quad[3],
        distanceRefLat: lat,
        distanceRefLng: lng,
      );
    } catch (_) {
      return [];
    }
  }

  static Future<List<Restaurant>> searchRestaurants(
    String rawQuery, {
    required double userLat,
    required double userLng,
  }) =>
      PlatformFeedFetchers.searchRestaurants(
        rawQuery,
        userLat: userLat,
        userLng: userLng,
      );

  static Future<List<Restaurant>> searchPureVegNearby({
    required double lat,
    required double lng,
  }) =>
      PlatformFeedFetchers.searchPureVegNearby(lat: lat, lng: lng);
}
