import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/linking.dart';
import 'models/saved_dine_out_comparison.dart';
import 'screens/dine_out_history_screen.dart';
import 'screens/home_restaurants_screen.dart';
import 'screens/live_compare_screen.dart';
import 'services/app_update_service.dart';
import 'services/history_storage_service.dart';
import 'services/share_receiver_service.dart';
import 'theme/app_theme.dart';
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
  ThemeMode _themeMode = ThemeMode.system;

  void _toggleTheme() {
    setState(() {
      if (_themeMode == ThemeMode.light) {
        _themeMode = ThemeMode.dark;
      } else if (_themeMode == ThemeMode.dark) {
        _themeMode = ThemeMode.system;
      } else {
        _themeMode = ThemeMode.light;
      }
    });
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
  Timer? _updateTimer;
  UpdateCheckResult? _availableUpdate;

  @override
  void initState() {
    super.initState();
    ShareReceiverService.initialize();
    _shareSub = ShareReceiverService.onLinkReceived.listen((link) {
      if (mounted) {
        ShareReceiverService.showSharedLinkSheet(context, link);
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final initialLink = await ShareReceiverService.getInitialSharedLink();
      if (initialLink != null && mounted) {
        ShareReceiverService.showSharedLinkSheet(context, initialLink);
      }
    });

    _updateTimer = Timer(const Duration(milliseconds: 1200), _checkUpdatesQuietly);
  }

  Future<void> _checkUpdatesQuietly() async {
    final res = await AppUpdateService.checkForUpdate();
    if (!mounted) return;
    if (res.hasUpdate) {
      setState(() => _availableUpdate = res);
      if (!res.isSkipped) {
        await AppUpdateDialog.showForUpdate(context, res);
      }
    }
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    _shareSub?.cancel();
    super.dispose();
  }

  void _onReopenComparison(SavedDineOutComparison comparison) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LiveCompareScreen(
          restaurantId: comparison.id,
          restaurantName: comparison.restaurantName,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasUpdate = _availableUpdate?.hasUpdate == true;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.restaurant_rounded,
                color: Colors.white,
                size: 20,
              ),
            ),
            const SizedBox(width: 8),
            const Text(
              'PriceBite',
              style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: -0.5),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Check for Updates',
            onPressed: () {
              if (hasUpdate && _availableUpdate != null) {
                AppUpdateDialog.showForUpdate(context, _availableUpdate!);
              } else {
                AppUpdateDialog.checkManually(context);
              }
            },
            icon: Badge(
              isLabelVisible: hasUpdate,
              backgroundColor: const Color(0xFF0D8F4F),
              child: const Icon(Icons.system_update_rounded),
            ),
          ),
          IconButton(
            icon: Icon(widget.themeIcon),
            tooltip: widget.themeTooltip,
            onPressed: widget.onToggleTheme,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: IndexedStack(
        index: _currentIndex,
        children: [
          const HomeRestaurantsScreen(),
          DineOutHistoryScreen(
            storageService: _storageService,
            onReopenComparison: _onReopenComparison,
          ),
        ],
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
            icon: Icon(Icons.history_rounded),
            selectedIcon: Icon(Icons.history_rounded),
            label: 'History',
          ),
        ],
      ),
    );
  }
}
