import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/linking.dart';
import 'core/models.dart';
import 'models/restaurant_deal.dart';
import 'models/saved_dine_out_comparison.dart';
import 'screens/dine_out_history_screen.dart';
import 'screens/home_restaurants_screen.dart';
import 'screens/live_compare_screen.dart';
import 'screens/saved_restaurants_screen.dart';
import 'services/app_update_service.dart';
import 'services/history_storage_service.dart';
import 'services/share_receiver_service.dart';
import 'theme/app_theme.dart';
import 'widgets/background_webview_runner.dart';
import 'widgets/pricebite_logo.dart';
import 'widgets/update_dialog.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PriceBiteApp());
}

class PriceBiteApp extends StatefulWidget {
  const PriceBiteApp({super.key});

  @override
  State<PriceBiteApp> createState() => _PriceBiteAppState();
}

class _PriceBiteAppState extends State<PriceBiteApp> {
  static const _themePrefKey = 'pricebite_theme_mode_v1';
  ThemeMode _themeMode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    _loadThemeMode();
  }

  Future<void> _loadThemeMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_themePrefKey);
      if (!mounted || saved == null) return;
      final match = ThemeMode.values.where((m) => m.name == saved);
      if (match.isNotEmpty && match.first != _themeMode) {
        setState(() => _themeMode = match.first);
      }
    } catch (_) {}
  }

  Future<void> _saveThemeMode(ThemeMode mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_themePrefKey, mode.name);
    } catch (_) {}
  }

  void _toggleTheme() {
    final next = switch (_themeMode) {
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
      ThemeMode.system => ThemeMode.light,
    };
    setState(() => _themeMode = next);
    unawaited(_saveThemeMode(next));
  }

  IconData _getThemeIcon() {
    switch (_themeMode) {
      case ThemeMode.light:
        return Icons.light_mode_rounded;
      case ThemeMode.dark:
        return Icons.dark_mode_rounded;
      case ThemeMode.system:
        return Icons.brightness_auto_rounded;
    }
  }

  String _getThemeTooltip() {
    switch (_themeMode) {
      case ThemeMode.light:
        return 'Theme: Light (tap for Dark)';
      case ThemeMode.dark:
        return 'Theme: Dark (tap for System)';
      case ThemeMode.system:
        return 'Theme: System (tap for Light)';
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PriceBite',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: _themeMode,
      home: MainNavigationScaffold(
        themeMode: _themeMode,
        onToggleTheme: _toggleTheme,
        themeIcon: _getThemeIcon(),
        themeTooltip: _getThemeTooltip(),
      ),
    );
  }
}

class MainNavigationScaffold extends StatefulWidget {
  final ThemeMode themeMode;
  final VoidCallback onToggleTheme;
  final IconData themeIcon;
  final String themeTooltip;

  const MainNavigationScaffold({
    super.key,
    required this.themeMode,
    required this.onToggleTheme,
    required this.themeIcon,
    required this.themeTooltip,
  });

  @override
  State<MainNavigationScaffold> createState() => _MainNavigationScaffoldState();
}

class _MainNavigationScaffoldState extends State<MainNavigationScaffold> {
  int _currentIndex = 0;
  final HistoryStorageService _storageService = const HistoryStorageService();
  StreamSubscription<PlatformLink>? _shareSub;
  StreamSubscription<RestaurantDeepLink>? _deepLinkSub;
  Timer? _updateTimer;

  @override
  void initState() {
    super.initState();
    ShareReceiverService.initialize();
    _shareSub = ShareReceiverService.onLinkReceived.listen((link) {
      if (mounted) {
        ShareReceiverService.showSharedLinkSheet(context, link);
      }
    });
    _deepLinkSub = ShareReceiverService.onDeepLinkReceived.listen(_openSharedRestaurant);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final initialDeepLink = await ShareReceiverService.getInitialDeepLink();
      if (initialDeepLink != null && mounted) {
        _openSharedRestaurant(initialDeepLink);
      } else {
        final initialLink = await ShareReceiverService.getInitialSharedLink();
        if (initialLink != null && mounted) {
          ShareReceiverService.showSharedLinkSheet(context, initialLink);
        }
      }
      await _showPostUpdateMessageOnce();
    });

    if (AppUpdateService.isInAppUpdateSupported) {
      _updateTimer = Timer(const Duration(milliseconds: 900), _checkUpdatesQuietly);
    }
  }

  void _openSharedRestaurant(RestaurantDeepLink link) {
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LiveCompareScreen(
          restaurantId: link.restaurantId,
          restaurantName: link.restaurantName,
          restaurantEmoji: link.restaurantEmoji,
          restaurantArea: link.area,
          restaurantCity: link.city,
          restaurantLat: link.lat,
          restaurantLng: link.lng,
        ),
      ),
    );
  }

  Future<void> _showPostUpdateMessageOnce() async {
    final msg = await AppUpdateService.consumeJustUpdatedMessage();
    if (msg != null && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              msg,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            duration: const Duration(seconds: 3),
            behavior: SnackBarBehavior.floating,
            backgroundColor: const Color(0xFF0D8F4F),
          ),
        );
    }
  }

  Future<void> _checkUpdatesQuietly() async {
    final res = await AppUpdateService.checkForUpdate();
    if (!mounted) return;
    if (res.hasUpdate && res.latestRelease != null) {
      await AppUpdateDialog.showForUpdate(context, res);
    }
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    _shareSub?.cancel();
    _deepLinkSub?.cancel();
    super.dispose();
  }

  void _onReopenComparison(SavedDineOutComparison comparison) {
    final snapshot = comparison.restaurantJson != null
        ? Restaurant.fromJson(comparison.restaurantJson!)
        : null;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LiveCompareScreen(
          restaurantId: comparison.restaurantId ?? snapshot?.id ?? comparison.id,
          restaurantName: snapshot?.name ?? comparison.restaurantName,
          restaurant: snapshot,
          restaurantEmoji: snapshot?.iconEmoji ?? '🍽️',
          restaurantArea: snapshot?.area,
          restaurantCity: snapshot?.city,
          restaurantLat: snapshot?.lat,
          restaurantLng: snapshot?.lng,
          initialBill: comparison.totalBill > 0 ? comparison.totalBill : null,
          initialMode: (comparison.bookingDate != null || (comparison.bookingSlot ?? '').isNotEmpty)
              ? Mode.booking
              : null,
          initialBookingDate: comparison.bookingDate,
          initialBookingSlot: (comparison.bookingSlot != null &&
                  BookingSlot.values.any((s) => s.name == comparison.bookingSlot))
              ? BookingSlot.values.byName(comparison.bookingSlot!)
              : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PriceBiteLogo(size: 32),
            const SizedBox(width: 10),
            const Text(
              'PriceBite',
              style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: -0.5),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(widget.themeIcon),
            tooltip: widget.themeTooltip,
            onPressed: widget.onToggleTheme,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: StartupPlatformSyncHost(
        child: IndexedStack(
          index: _currentIndex,
          children: [
            const HomeRestaurantsScreen(),
            const SavedRestaurantsScreen(),
            DineOutHistoryScreen(
              storageService: _storageService,
              onReopenComparison: _onReopenComparison,
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          HapticFeedback.selectionClick();
          setState(() {
            _currentIndex = index;
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.explore_outlined),
            selectedIcon: Icon(Icons.explore_rounded),
            label: 'Restaurants',
          ),
          NavigationDestination(
            icon: Icon(Icons.favorite_outline_rounded),
            selectedIcon: Icon(Icons.favorite_rounded),
            label: 'Saved',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_rounded),
            selectedIcon: Icon(Icons.history_rounded),
            label: 'History',
          ),
        ],
      ),
    );
  }
}
