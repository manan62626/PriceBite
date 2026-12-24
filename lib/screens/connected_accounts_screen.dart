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
  List<String> _wallets = [];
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
    AccountStorageService.changes.addListener(_onStorageUpdated);
    _loadData();
  }

  @override
  void dispose() {
    AccountStorageService.changes.removeListener(_onStorageUpdated);
    super.dispose();
  }

  void _onStorageUpdated() {
    if (mounted) _loadData();
  }

  Future<void> _loadData() async {
    if (_accounts.isEmpty) {
      setState(() => _isLoading = true);
    }
    final accounts = await AccountStorageService.loadAccounts();
    final cards = await AccountStorageService.loadUserBankCards();
    final wallets = await AccountStorageService.loadUserWallets();
    final settings = await _offerService.loadSettings();
    final lifetime = await _historyService.getLifetimeSavings();
    final ver = await AppUpdateService.getInstalledVersion();
    settings.cards = cards.map((c) => c.toLowerCase()).toList();
    settings.wallets = wallets.map((w) => w.toLowerCase()).toList();
    if (mounted) {
      setState(() {
        _accounts = accounts;
        _bankCards = cards;
        _wallets = wallets;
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
    await Navigator.push<PlatformWebOutcome>(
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
          content: Text('Logged out of ${cfg?.name ?? platformKey} on this phone'),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _toggleSwiggyOne(bool val) async {
    setState(() => _settings.hasSwiggyOne = val);
    await _offerService.saveSettings(_settings);
  }

  Future<void> _editCreditsDialog(PlatformAccount account) async {
    final controller = TextEditingController(text: account.availableCredits.toStringAsFixed(0));
    try {
      final res = await showDialog<double>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Update ${account.creditName}'),
          content: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Available Balance (₹)',
              prefixText: '₹ ',
              border: const OutlineInputBorder(),
              helperText: switch (account.platformKey) {
                'district' => 'District web profile does not display District Credits publicly.',
                'swiggy' => 'Synced automatically from Swiggy when visible, or override manually.',
                'eazydiner' => 'Synced automatically from EazyDiner PayEazy / EazyPoints, or override manually.',
                'magicpin' => 'Synced automatically from Magicpin magicPoints, or override manually.',
                _ => 'Enter your current redeemable balance on this platform.',
              },
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, double.tryParse(controller.text) ?? 0.0),
              child: const Text('Save'),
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
    _settings.cards = updated.map((c) => c.toLowerCase()).toList();
    if (updated.isEmpty && _settings.paymentMode == PaymentMethodMode.cards) {
      _settings.paymentMode = PaymentMethodMode.upi;
    } else if (updated.isNotEmpty && _settings.paymentMode == PaymentMethodMode.upi && _wallets.isEmpty) {
      _settings.paymentMode = PaymentMethodMode.cards;
    }
    await _offerService.saveSettings(_settings);
    setState(() => _bankCards = updated);
  }

  Future<void> _saveWalletsList(List<String> updated) async {
    await AccountStorageService.saveUserWallets(updated);
    _settings.wallets = updated.map((w) => w.toLowerCase()).toList();
    await _offerService.saveSettings(_settings);
    setState(() => _wallets = updated);
  }

  void _addWalletDialog() async {
    final controller = TextEditingController();
    try {
      final res = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Add Wallet / Payment App'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                decoration: const InputDecoration(
                  labelText: 'Wallet Name',
                  hintText: 'e.g. Paytm, MobiKwik, Amazon Pay',
                  border: OutlineInputBorder(),
                ),
                autofocus: true,
              ),
              const SizedBox(height: 8),
              const Text(
                'Selected wallets unlock matching wallet cashback & checkout coupon discounts on restaurant comparison pages.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Add Wallet'),
            ),
          ],
        ),
      );
      if (res != null && res.isNotEmpty) {
        final updated = List<String>.from(_wallets);
        if (!updated.any((w) => w.toLowerCase() == res.toLowerCase())) {
          updated.add(res);
          await _saveWalletsList(updated);
        }
      }
    } finally {
      controller.dispose();
    }
  }

  void _removeWallet(String walletName) async {
    final updated = List<String>.from(_wallets)..remove(walletName);
    await _saveWalletsList(updated);
  }

  void _togglePresetWallet(String walletName) async {
    HapticFeedback.selectionClick();
    final updated = List<String>.from(_wallets);
    if (updated.contains(walletName)) {
      updated.remove(walletName);
    } else {
      updated.add(walletName);
    }
    await _saveWalletsList(updated);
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
    final orderedKeys = const ['district', 'swiggy', 'eazydiner', 'magicpin'];
    final connectedCount = _accounts.values.where((a) => a.isLoggedIn).length;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings & Accounts'), elevation: 0),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_lifetimeSavings > 0) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: const Color(0xFF0D8F4F).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFF0D8F4F).withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.celebration, color: Color(0xFF0D8F4F), size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Saved ₹${_lifetimeSavings.round()} with PriceBite across $_lifetimeMeals ${_lifetimeMeals == 1 ? "meal" : "meals"}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF0A6839),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Platform Logins & Balances',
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
                    'Official logins stay on this phone and auto-sync credits & memberships on app launch.',
                    style: TextStyle(fontSize: 11.5, color: isDark ? Colors.white70 : Colors.black87),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ...orderedKeys.map((k) {
            final acc = _accounts[k];
            if (acc == null) return const SizedBox.shrink();
            return _buildUnifiedPlatformCard(acc, isDark);
          }),

          const SizedBox(height: 20),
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
                ? 'Select any cards you own below (UPI stays default if no cards are added).'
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
          const SizedBox(height: 20),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('My Wallets & Payment Apps', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
              TextButton.icon(onPressed: _addWalletDialog, icon: const Icon(Icons.add, size: 18), label: const Text('Add Wallet')),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _wallets.isEmpty
                ? 'Select any wallets you use below to preview extra wallet cashback on restaurant pages.'
                : 'PriceBite applies offers matching your selected wallets when Wallet is chosen.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 10),
          if (_wallets.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _wallets
                  .map((w) => Chip(
                        avatar: const Icon(Icons.account_balance_wallet, size: 16),
                        label: Text(w),
                        onDeleted: () => _removeWallet(w),
                        deleteIconColor: Colors.grey,
                      ))
                  .toList(),
            ),
            const SizedBox(height: 10),
          ],
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: AccountStorageService.popularIndianWallets.map((w) {
              final isSelected = _wallets.contains(w);
              return FilterChip(
                label: Text(w, style: const TextStyle(fontSize: 11.5)),
                selected: isSelected,
                onSelected: (_) => _togglePresetWallet(w),
              );
            }).toList(),
          ),
          const SizedBox(height: 24),
          _buildPlatformFeesSection(isDark),
          const SizedBox(height: 16),
          _buildAppUpdatesSection(isDark),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _buildUnifiedPlatformCard(PlatformAccount account, bool isDark) {
    final cfg = PlatformSessionService.configFor(account.platformKey) ??
        PlatformSessionService.configs['district']!;
    final loggedIn = account.isLoggedIn;
    final canAutoSync = cfg.supportsAutoCreditSync;

    IconData brandIcon = Icons.local_activity;
    if (account.platformKey == 'swiggy') brandIcon = Icons.delivery_dining;
    if (account.platformKey == 'eazydiner') brandIcon = Icons.table_restaurant;
    if (account.platformKey == 'magicpin') brandIcon = Icons.auto_awesome;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: loggedIn
              ? const Color(0xFF0D8F4F).withValues(alpha: 0.45)
              : cfg.color.withValues(alpha: 0.22),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: cfg.color.withValues(alpha: 0.14),
                  radius: 18,
                  child: Icon(brandIcon, color: cfg.color, size: 18),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(account.displayName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Icon(
                            loggedIn ? Icons.check_circle : Icons.radio_button_unchecked,
                            size: 12,
                            color: loggedIn ? const Color(0xFF0D8F4F) : Colors.grey,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            loggedIn ? 'Connected' : 'Not connected',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: loggedIn ? const Color(0xFF0D8F4F) : Colors.grey,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (loggedIn)
                  TextButton(
                    onPressed: () => _disconnectPlatform(account.platformKey),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('Log out', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  )
                else
                  FilledButton(
                    onPressed: () => _connectPlatform(account.platformKey),
                    style: FilledButton.styleFrom(
                      backgroundColor: cfg.color,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    ),
                    child: const Text('Connect', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                  ),
              ],
            ),
            const Divider(height: 16),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        account.creditName,
                        style: TextStyle(fontSize: 11.5, color: isDark ? Colors.white60 : Colors.black54),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Text(
                            '₹${account.availableCredits.toStringAsFixed(0)}',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF0D8F4F),
                            ),
                          ),
                          if (!canAutoSync) ...[
                            const SizedBox(width: 6),
                            InkWell(
                              onTap: () => _editCreditsDialog(account),
                              borderRadius: BorderRadius.circular(8),
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(Icons.edit_outlined, size: 15, color: Colors.grey),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (account.platformKey == 'swiggy')
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Swiggy One', style: TextStyle(fontSize: 12, color: isDark ? Colors.white60 : Colors.black54)),
                      Switch.adaptive(
                        value: _settings.hasSwiggyOne,
                        onChanged: (val) {
                          HapticFeedback.mediumImpact();
                          _toggleSwiggyOne(val);
                        },
                        activeTrackColor: cfg.color,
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
                        activeTrackColor: cfg.color,
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editFeeDialog(Site site) async {
    final currentFee = _settings.convenienceFee(site, Mode.walkin);
    final defaultFee = Settings.defaultWalkinFee(site);
    final ctrl = TextEditingController(
      text: currentFee.toStringAsFixed(currentFee.truncateToDouble() == currentFee ? 0 : 2),
    );
    try {
      final result = await showDialog<double?>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${site.label} Walk-in Fee'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: 'Convenience fee (₹)',
                  helperText: 'Default: ₹${defaultFee.toStringAsFixed(0)} (Pre-book stays ₹0)',
                  prefixText: '₹ ',
                  border: const OutlineInputBorder(),
                ),
                autofocus: true,
              ),
              if (site == Site.district) ...[
                const SizedBox(height: 8),
                const Text(
                  'District applies a dynamic app-only convenience fee (e.g. ₹29–₹39). Set your typical fee here; live web checkout fees still override this when available.',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, -1.0),
              child: const Text('Reset'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final val = double.tryParse(ctrl.text.trim());
                if (val == null || val < 0) return;
                Navigator.pop(ctx, val);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (result == null) return;
      final nextFees = Map<Site, double>.from(_settings.customFees ?? {});
      if (result < 0) {
        nextFees.remove(site);
      } else {
        nextFees[site] = result;
      }
      setState(() {
        _settings.customFees = nextFees.isEmpty ? null : nextFees;
      });
      await _offerService.saveSettings(_settings);
    } finally {
      ctrl.dispose();
    }
  }

  Widget _buildPlatformFeesSection(bool isDark) {
    final hasOverrides = _settings.customFees != null && _settings.customFees!.isNotEmpty;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: isDark ? Colors.white12 : Colors.black12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.receipt_long_outlined, color: Color(0xFF0D8F4F), size: 19),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Walk-in Convenience Fees',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                ),
                if (hasOverrides)
                  TextButton(
                    onPressed: () async {
                      setState(() => _settings.customFees = null);
                      await _offerService.saveSettings(_settings);
                    },
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    child: const Text('Reset All', style: TextStyle(fontSize: 12)),
                  ),
              ],
            ),
            Text(
              'Used as fallback when a platform (like District) doesn\'t expose a live web payment page. Pre-book stays ₹0.',
              style: TextStyle(fontSize: 11.5, color: isDark ? Colors.white60 : Colors.black54),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: Site.values.map((site) {
                final fee = _settings.convenienceFee(site, Mode.walkin);
                final isCustom = _settings.customFees?.containsKey(site) == true;
                return ActionChip(
                  avatar: Icon(
                    isCustom ? Icons.edit : Icons.tune,
                    size: 14,
                    color: const Color(0xFF0D8F4F),
                  ),
                  label: Text(
                    '${site.label.split(' ').first}: ₹${fee.toStringAsFixed(fee.truncateToDouble() == fee ? 0 : 2)}',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: isCustom ? FontWeight.bold : FontWeight.w500,
                    ),
                  ),
                  onPressed: () => _editFeeDialog(site),
                );
              }).toList(),
            ),
          ],
        ),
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
}
