import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/services/nearby_service.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
  });

  group(
    'Live metro geocoding & nearby fetch',
    skip: !const bool.fromEnvironment('RUN_LIVE_API_TESTS') ||
            const bool.fromEnvironment('SKIP_LIVE_API_TESTS')
        ? 'Live network test opt-in (pass --dart-define=RUN_LIVE_API_TESTS=true)'
        : false,
    () {
  test('Dynamic Reverse Geocoding and City Resolution across Indian Metros', () async {
    // 1. Bangalore
    final blrDetails = await NearbyService.getAreaDetails(12.9716, 77.5946);
    final blrLoc = await NearbyService.resolveCityLocations(12.9716, 77.5946);
    expect(blrDetails.displayName.toLowerCase().contains('bengaluru'), isTrue);
    expect(blrLoc.cityName, equals('Bengaluru'));
    expect(blrLoc.swiggyCity, equals('bangalore'));
    expect(blrLoc.eazyCitySlug, equals('bengaluru'));
    expect(blrLoc.districtPath, equals('bangalore/restaurants'));

    // 2. Mumbai
    final bomDetails = await NearbyService.getAreaDetails(19.0596, 72.8295);
    final bomLoc = await NearbyService.resolveCityLocations(19.0596, 72.8295);
    expect(bomDetails.displayName.toLowerCase().contains('mumbai'), isTrue);
    expect(bomLoc.cityName, equals('Mumbai'));
    expect(bomLoc.swiggyCity, equals('mumbai'));
    expect(bomLoc.eazyCitySlug, equals('mumbai'));

    // 3. Goa
    final goaDetails = await NearbyService.getAreaDetails(15.4909, 73.8278);
    final goaLoc = await NearbyService.resolveCityLocations(15.4909, 73.8278);
    expect(goaDetails.state.toLowerCase().contains('goa') || goaDetails.displayName.toLowerCase().contains('panj'), isTrue);
    expect(goaLoc.cityName, equals('Goa'));
    expect(goaLoc.swiggyCity, equals('goa'));
    expect(goaLoc.eazyCitySlug, equals('goa'));

    // 4. Pune
    final puneDetails = await NearbyService.getAreaDetails(18.5204, 73.8567);
    final puneLoc = await NearbyService.resolveCityLocations(18.5204, 73.8567);
    expect(puneDetails.displayName.toLowerCase().contains('pune'), isTrue);
    expect(puneLoc.cityName, equals('Pune'));
    expect(puneLoc.swiggyCity, equals('pune'));
  });

  test('Bangalore live fetch returns Bangalore venues and 0 Faridabad venues', () async {
    final places = await NearbyService.fetchNearbyRestaurants(lat: 12.9716, lng: 77.5946);
    expect(places.isNotEmpty, isTrue);

    final hasFaridabad = places.any((r) =>
      r.city.toLowerCase().contains('faridabad') ||
      r.area.toLowerCase().contains('faridabad') ||
      r.name.toLowerCase().contains('anardana')
    );
    expect(hasFaridabad, isFalse);
  });

  test('Goa live fetch returns Goa venues and 0 Bangalore/Faridabad venues', () async {
    final places = await NearbyService.fetchNearbyRestaurants(lat: 15.4909, lng: 73.8278);
    expect(places.isNotEmpty, isTrue);

    final hasWrongCity = places.any((r) =>
      r.city.toLowerCase().contains('faridabad') ||
      r.area.toLowerCase().contains('faridabad') ||
      r.city.toLowerCase().contains('bengaluru') ||
      r.city.toLowerCase().contains('bangalore') ||
      r.name.toLowerCase().contains('anardana')
    );
    expect(hasWrongCity, isFalse);
  });
  });
}
