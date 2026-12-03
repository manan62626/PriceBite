import 'package:flutter/material.dart';
import '../models/connected_accounts.dart';
import '../services/account_storage_service.dart';
import '../services/platform_session_service.dart';
import '../theme/app_theme.dart';

/// Compact Home banner displaying live `<X>/4 platforms connected` status and quick action
/// to manage official platform logins inside PriceBite's WebView.
class ConnectedStatusStrip extends StatefulWidget {
  final VoidCallback onTap;

  const ConnectedStatusStrip({
    super.key,
    required this.onTap,
  });

  @override
  State<ConnectedStatusStrip> createState() => _ConnectedStatusStripState();
}

class _ConnectedStatusStripState extends State<ConnectedStatusStrip> {
  Map<String, PlatformAccount> _accounts = const {};

  @override
  void initState() {
    super.initState();
    _load();
    AccountStorageService.changes.addListener(_load);
  }

  @override
  void dispose() {
    AccountStorageService.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final acc = await AccountStorageService.loadAccounts();
    if (!mounted) return;
    setState(() => _accounts = acc);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final orderedKeys = const ['district', 'swiggy', 'eazydiner', 'magicpin'];
    final connectedCount = orderedKeys.where((k) => _accounts[k]?.isLoggedIn ?? false).length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.05)
                : AppTheme.cheapestGreen.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: connectedCount > 0
                  ? AppTheme.cheapestGreen.withValues(alpha: 0.35)
                  : Colors.grey.withValues(alpha: 0.25),
            ),
          ),
          child: Row(
            children: [
              Icon(
                connectedCount > 0 ? Icons.verified_user_rounded : Icons.link_rounded,
                size: 16,
                color: connectedCount > 0 ? AppTheme.cheapestGreen : Colors.grey,
              ),
              const SizedBox(width: 8),
              Text(
                '$connectedCount/4 platforms connected',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
              const SizedBox(width: 8),
              ...orderedKeys.map((k) {
                final cfg = PlatformSessionService.configs[k]!;
                final ok = _accounts[k]?.isLoggedIn ?? false;
                return Container(
                  margin: const EdgeInsets.only(right: 4),
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ok ? cfg.color : Colors.grey.withValues(alpha: 0.35),
                  ),
                );
              }),
              const Spacer(),
              Text(
                connectedCount < 4 ? 'Connect' : 'Manage',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.cheapestGreen,
                ),
              ),
              const Icon(Icons.chevron_right_rounded, size: 16, color: AppTheme.cheapestGreen),
            ],
          ),
        ),
      ),
    );
  }
}
