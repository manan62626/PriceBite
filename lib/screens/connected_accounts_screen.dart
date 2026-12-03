import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../models/connected_accounts.dart';
import '../services/account_storage_service.dart';
import '../services/app_update_service.dart';
import '../services/history_storage_service.dart';
import '../services/offer_service.dart';
import '../services/platform_session_service.dart';
import 'platform_webview_screen.dart';

class ConnectedAccountsScreen extends StatefulWidget {
  final VoidCallback? onAccountsUpdated;
  const ConnectedAccountsScreen({super.key, this.onAccountsUpdated});
  @override
  State<ConnectedAccountsScreen> createState() => _ConnectedAccountsScreenState();
}

class _ConnectedAccountsScreenState extends State<ConnectedAccountsScreen> {
  Map<String, PlatformAccount> _accounts = {};
  List<String> _bankCards = [];
  Settings _settings = Settings();
  bool _isLoading = true;
  double _lifetimeSavings = 0.0;
  int _lifetimeMeals = 0;
  AppVersionInfo? _installedVersion;
  final OfferService _offerService = OfferService();
  final HistoryStorageService _historyService = const HistoryStorageService();

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    final accounts = await AccountStorageService.loadAccounts();
    final cards = await AccountStorageService.loadUserBankCards();
    final settings = await _offerService.loadSettings();
    final lifetime = await _historyService.getLifetimeSavings();
    final ver = await AppUpdateService.getInstalledVersion();
    settings.cards = [
      ...cards.map((c) => c.toLowerCase()),
      'upi',
    ];
    if (mounted) {
      setState(() {
        _accounts = accounts;
        _bankCards = cards;
        _settings = settings;
        _lifetimeSavings = lifetime.totalSaved;
        _lifetimeMeals = lifetime.mealsCount;
        _installedVersion = ver;
        _isLoading = false;
      });
    }
  }

  Future<void> _connectPlatform(String platformKey) async {
    HapticFeedback.lightImpact();
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => PlatformWebViewScreen(
          platformKey: platformKey,
          mode: PlatformWebMode.connect,
        ),
      ),
    );
    await _loadData();
    widget.onAccountsUpdated?.call();
  }

  Future<void> _disconnectPlatform(String platformKey) async {
    HapticFeedback.mediumImpact();
    await PlatformSessionService.disconnectPlatform(platformKey);
    await _loadData();
    widget.onAccountsUpdated?.call();
    if (mounted) {
      final cfg = PlatformSessionService.configFor(platformKey);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Disconnected ${cfg?.name ?? platformKey} on this phone'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  double get _totalCredits => _accounts.values.fold(0.0, (s, a) => s + a.availableCredits);

  Future<void> _toggleSwiggyOne(bool val) async {
    setState(() => _settings.hasSwiggyOne = val);
    await _offerService.saveSettings(_settings);
  }

  void _editCreditsDialog(PlatformAccount account) async {
    final controller = TextEditingController(text: account.availableCredits.toStringAsFixed(0));
    try {
      final res = await showDialog<double>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Update ${account.creditName}'),
          content: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Available Balance (₹)',
              prefixText: '₹ ',
              border: OutlineInputBorder(),
              helperText: 'Applied automatically when comparing prices',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, double.tryParse(controller.text) ?? 0.0),
              child: const Text('Save Balance'),
            ),
          ],
        ),
      );
      if (res != null) {
        final safeCredits = res < 0 ? 0.0 : res;
        await AccountStorageService.updateAccountCredits(account.platformKey, safeCredits);
        await _loadData();
        widget.onAccountsUpdated?.call();
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _saveCardsList(List<String> updated) async {
    await AccountStorageService.saveUserBankCards(updated);
    _settings.cards = [
      ...updated.map((c) => c.toLowerCase()),
      'upi',
    ];
    await _offerService.saveSettings(_settings);
    if (mounted) setState(() => _bankCards = updated);
    widget.onAccountsUpdated?.call();
  }

  void _addBankCardDialog() async {
    final controller = TextEditingController();
    try {
      final res = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Add Bank Card'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                decoration: const InputDecoration(
                  labelText: 'Card Name',
                  hintText: 'e.g. HDFC Infinia, IndusInd Platinum',
                  border: OutlineInputBorder(),
                ),
                autofocus: true,
              ),
              const SizedBox(height: 8),
              const Text(
                'Your card name is matched against each platform\'s bank offers to unlock extra discounts.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Add Card'),
            ),
          ],
        ),
      );
      if (res != null && res.isNotEmpty) {
        final updated = List<String>.from(_bankCards);
        if (!updated.any((c) => c.toLowerCase() == res.toLowerCase())) {
          updated.add(res);
          await _saveCardsList(updated);
        }
      }
    } finally {
      controller.dispose();
    }
  }

  void _removeBankCard(String card) async {
    final updated = List<String>.from(_bankCards)..remove(card);
    await _saveCardsList(updated);
  }

  void _togglePresetCard(String card) async {
    HapticFeedback.selectionClick();
    final updated = List<String>.from(_bankCards);
    if (updated.contains(card)) {
      updated.remove(card);
    } else {
      updated.add(card);
    }
    await _saveCardsList(updated);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings & Accounts'), elevation: 0),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildTotalCreditsHero(isDark),
          const SizedBox(height: 20),
          _buildConnectedPlatformsGrid(isDark),
          const SizedBox(height: 20),
          Text('Dining Credits', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text('EazyDiner & Magicpin credits auto-sync when signed in; update others manually.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey)),
          const SizedBox(height: 12),
          ..._accounts.values.map((a) => _buildPlatformCard(a, isDark)),
          const SizedBox(height: 24),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('My Bank Cards & Offers', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
              TextButton.icon(onPressed: _addBankCardDialog, icon: const Icon(Icons.add, size: 18), label: const Text('Add Card')),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _bankCards.isEmpty
                ? 'Select any cards you own below (UPI cashback stays enabled automatically).'
                : 'PriceBite checks for extra bank card discounts across all 4 apps.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 10),
          if (_bankCards.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _bankCards
                  .map((card) => Chip(
                        avatar: const Icon(Icons.credit_card, size: 16),
                        label: Text(card),
                        onDeleted: () => _removeBankCard(card),
                        deleteIconColor: Colors.grey,
                      ))
                  .toList(),
            ),
            const SizedBox(height: 10),
          ],
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: AccountStorageService.popularIndianCards.map((card) {
              final isSelected = _bankCards.contains(card);
              return FilterChip(
                label: Text(card, style: const TextStyle(fontSize: 11.5)),
                selected: isSelected,
                onSelected: (_) => _togglePresetCard(card),
              );
            }).toList(),
          ),
          const SizedBox(height: 24),
          _buildConvenienceFeesSection(isDark),
          const SizedBox(height: 16),
          _buildAppUpdatesSection(isDark),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _buildAppUpdatesSection(bool isDark) {
    final verLabel = _installedVersion != null
        ? 'v${_installedVersion!.versionName} (Build ${_installedVersion!.normalizedBuildCode})'
        : 'v${AppUpdateService.fallbackVersionName}';

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: const Color(0xFF0D8F4F).withValues(alpha: 0.3)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D8F4F).withValues(alpha: 0.15),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.system_update_rounded, color: Color(0xFF0D8F4F), size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'App Version',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      Text(
                        'Installed: $verLabel',
                        style: TextStyle(fontSize: 11.5, color: isDark ? Colors.white60 : Colors.black54),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              AppUpdateService.isInAppUpdateSupported
                  ? 'Updates are checked automatically on every launch when a newer release is published.'
                  : 'In-app APK updates apply on Android. Download new iOS IPA builds from GitHub Releases.',
              style: TextStyle(fontSize: 12, color: isDark ? Colors.white60 : Colors.black54),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConvenienceFeesSection(bool isDark) {
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: Colors.orange.withValues(alpha: 0.3)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.orange.withValues(alpha: 0.15),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.receipt_long, color: Colors.orange, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Platform Checkout Fees',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                      ),
                      Text(
                        'Fees added by apps at checkout, included in live comparison',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.white60 : Colors.black54,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const Divider(height: 20),
            _feeRow('District (by Zomato)', '₹${_settings.convenienceFee(Site.district, Mode.walkin).toStringAsFixed(0)}', 'Flat platform convenience fee', const Color(0xFFE23744)),
            const SizedBox(height: 10),
            _feeRow('Swiggy Dineout', '₹${_settings.convenienceFee(Site.swiggy, Mode.walkin).toStringAsFixed(0)}', '₹21.18 fee + ₹3.82 GST', const Color(0xFFFC8019)),
            const SizedBox(height: 10),
            _feeRow('EazyDiner', '₹${_settings.convenienceFee(Site.eazydiner, Mode.walkin).toStringAsFixed(0)}', 'Flat platform convenience fee', const Color(0xFFE94B3C)),
            const SizedBox(height: 10),
            _feeRow('Magicpin', '₹${_settings.convenienceFee(Site.magicpin, Mode.walkin).toStringAsFixed(0)}', 'Platform fee (with Magic Points savings)', const Color(0xFF8A2BE2)),
          ],
        ),
      ),
    );
  }

  Widget _feeRow(String name, String fee, String subtitle, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                Text(subtitle, style: const TextStyle(fontSize: 10, color: Colors.grey)),
              ],
            ),
          ],
        ),
        Text(
          fee,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.orange),
        ),
      ],
    );
  }

  Widget _buildConnectedPlatformsGrid(bool isDark) {
    final connectedCount = _accounts.values.where((a) => a.isLoggedIn).length;
    final orderedKeys = const ['district', 'swiggy', 'eazydiner', 'magicpin'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Official Platform Logins',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF0D8F4F).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '$connectedCount/4 connected',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF0D8F4F),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: (isDark ? Colors.white : Colors.black).withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              const Icon(Icons.privacy_tip_outlined, size: 16, color: Color(0xFF0D8F4F)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Your logins stay on this phone inside official websites. PriceBite never sees your OTP or password.',
                  style: TextStyle(fontSize: 11.5, color: isDark ? Colors.white70 : Colors.black87),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.18,
          children: orderedKeys.map((key) {
            final acc = _accounts[key];
            final cfg = PlatformSessionService.configs[key]!;
            final loggedIn = acc?.isLoggedIn ?? false;

            return Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: loggedIn
                      ? const Color(0xFF0D8F4F).withValues(alpha: 0.45)
                      : cfg.color.withValues(alpha: 0.22),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 13,
                        backgroundColor: cfg.color.withValues(alpha: 0.14),
                        child: Text(
                          cfg.name.substring(0, 1),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                            color: cfg.color,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          cfg.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        loggedIn ? Icons.check_circle : Icons.radio_button_unchecked,
                        size: 13,
                        color: loggedIn ? const Color(0xFF0D8F4F) : Colors.grey,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          loggedIn ? 'Connected' : 'Not connected',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: loggedIn ? const Color(0xFF0D8F4F) : Colors.grey,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (loggedIn)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _connectPlatform(key),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                              minimumSize: const Size(0, 30),
                            ),
                            child: const Text('Sync', style: TextStyle(fontSize: 11)),
                          ),
                        ),
                        const SizedBox(width: 4),
                        TextButton(
                          onPressed: () => _disconnectPlatform(key),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                            minimumSize: const Size(0, 30),
                            foregroundColor: Colors.redAccent,
                          ),
                          child: const Text('Log out', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                    )
                  else
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () => _connectPlatform(key),
                        style: FilledButton.styleFrom(
                          backgroundColor: cfg.color,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          minimumSize: const Size(0, 32),
                        ),
                        child: const Text('Connect', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold)),
                      ),
                    ),
                ],
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildTotalCreditsHero(bool isDark) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isDark
              ? [const Color(0xFF1E3A2B), const Color(0xFF0D4726)]
              : [const Color(0xFFE8F5E9), const Color(0xFFC8E6C9)],
          begin: Alignment.topLeft, end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF0D8F4F).withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: const BoxDecoration(color: Color(0xFF0D8F4F), shape: BoxShape.circle),
                child: const Icon(Icons.account_balance_wallet, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Total Available Dining Credits',
                        style: TextStyle(fontSize: 13, color: isDark ? Colors.white70 : Colors.black87, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 4),
                    Text('₹${_totalCredits.toStringAsFixed(0)}',
                        style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: isDark ? Colors.white : const Color(0xFF0D8F4F))),
                    Text('Automatically applied at bill checkout',
                        style: TextStyle(fontSize: 11, color: isDark ? Colors.white60 : Colors.black54)),
                  ],
                ),
              ),
            ],
          ),
          if (_lifetimeSavings > 0) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF0D8F4F).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: const Color(0xFF0D8F4F).withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.celebration, color: Colors.amberAccent, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '🎉 Total Saved with PriceBite: ₹${_lifetimeSavings.round()} across $_lifetimeMeals ${_lifetimeMeals == 1 ? "meal" : "meals"}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : const Color(0xFF0A6839),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPlatformCard(PlatformAccount account, bool isDark) {
    Color brandColor = const Color(0xFFE23744);
    IconData brandIcon = Icons.local_activity;
    if (account.platformKey == 'swiggy') { brandColor = const Color(0xFFFC8019); brandIcon = Icons.delivery_dining; }
    else if (account.platformKey == 'eazydiner') { brandColor = const Color(0xFFE94B3C); brandIcon = Icons.table_restaurant; }
    else if (account.platformKey == 'magicpin') { brandColor = const Color(0xFF8A2BE2); brandIcon = Icons.auto_awesome; }

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: brandColor.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(backgroundColor: brandColor.withValues(alpha: 0.15), radius: 20, child: Icon(brandIcon, color: brandColor, size: 20)),
                const SizedBox(width: 12),
                Expanded(child: Text(account.displayName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16))),
                if (account.platformKey == 'swiggy')
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('One', style: TextStyle(fontSize: 12, color: isDark ? Colors.white60 : Colors.black54)),
                      Switch.adaptive(
                        value: _settings.hasSwiggyOne,
                        onChanged: (val) {
                          HapticFeedback.mediumImpact();
                          _toggleSwiggyOne(val);
                        },
                        activeTrackColor: brandColor,
                      ),
                    ],
                  ),
                if (account.platformKey == 'eazydiner')
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Prime', style: TextStyle(fontSize: 12, color: isDark ? Colors.white60 : Colors.black54, fontWeight: FontWeight.bold)),
                      Switch.adaptive(
                        value: _settings.hasEazyDinerPrime,
                        onChanged: (val) async {
                          HapticFeedback.mediumImpact();
                          setState(() => _settings.hasEazyDinerPrime = val);
                          await _offerService.saveSettings(_settings);
                        },
                        activeTrackColor: brandColor,
                      ),
                    ],
                  ),
              ],
            ),
            const Divider(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(account.creditName, style: TextStyle(fontSize: 12, color: isDark ? Colors.white70 : Colors.black54)),
                    const SizedBox(height: 2),
                    Text('₹${account.availableCredits.toStringAsFixed(0)}',
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF0D8F4F))),
                  ],
                ),
                FilledButton.tonal(
                  onPressed: () => _editCreditsDialog(account),
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                  child: const Text('Edit Balance'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
