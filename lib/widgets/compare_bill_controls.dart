import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/models.dart';

/// Top controls on LiveCompareScreen:
/// Walk-in vs Pre-book toggle, Total Bill + optional Alcohol/Non-Eligible ₹,
/// Split Bill (÷ N diners), and session-only Bank Card filter chips.
class CompareBillControls extends StatelessWidget {
  final Mode mode;
  final ValueChanged<Mode> onModeChanged;
  final TextEditingController billController;
  final TextEditingController nonEligibleController;
  final int splitCount;
  final ValueChanged<int> onSplitChanged;
  final bool showSplitAndExcluded;
  final VoidCallback onToggleSplitAndExcluded;
  final bool isLoading;
  final VoidCallback onCompare;
  final VoidCallback onInputsChanged;
  final String selectedCard;
  final ValueChanged<String> onCardSelected;

  const CompareBillControls({
    super.key,
    required this.mode,
    required this.onModeChanged,
    required this.billController,
    required this.nonEligibleController,
    required this.splitCount,
    required this.onSplitChanged,
    required this.showSplitAndExcluded,
    required this.onToggleSplitAndExcluded,
    required this.isLoading,
    required this.onCompare,
    required this.onInputsChanged,
    required this.selectedCard,
    required this.onCardSelected,
  });

  static const _cardOptions = <({String key, String label, IconData icon})>[
    (key: 'mine', label: 'My Cards', icon: Icons.wallet),
    (key: 'all', label: 'All Cards', icon: Icons.auto_awesome),
    (key: 'hdfc', label: 'HDFC', icon: Icons.credit_card),
    (key: 'icici', label: 'ICICI', icon: Icons.credit_card),
    (key: 'indusind', label: 'IndusInd', icon: Icons.credit_card),
    (key: 'axis', label: 'Axis', icon: Icons.credit_card),
    (key: 'kotak', label: 'Kotak', icon: Icons.credit_card),
    (key: 'sbi', label: 'SBI', icon: Icons.credit_card),
    (key: 'upi', label: 'UPI', icon: Icons.account_balance),
    (key: 'none', label: 'No Card', icon: Icons.close),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasExcluded = (double.tryParse(nonEligibleController.text) ?? 0.0) > 0;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          SegmentedButton<Mode>(
            segments: const [
              ButtonSegment(
                value: Mode.walkin,
                label: Text('🚶 Walk-in'),
                icon: Icon(Icons.directions_walk, size: 16),
              ),
              ButtonSegment(
                value: Mode.booking,
                label: Text('📅 Pre-book'),
                icon: Icon(Icons.calendar_today, size: 16),
              ),
            ],
            selected: {mode},
            onSelectionChanged: (s) {
              HapticFeedback.mediumImpact();
              onModeChanged(s.first);
            },
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: billController,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*'))],
                  decoration: const InputDecoration(
                    labelText: 'Total Bill (incl. taxes)',
                    prefixText: '₹ ',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => onInputsChanged(),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () {
                  HapticFeedback.selectionClick();
                  onToggleSplitAndExcluded();
                },
                icon: Icon(
                  Icons.tune_rounded,
                  size: 16,
                  color: (hasExcluded || splitCount > 1)
                      ? const Color(0xFF0D8F4F)
                      : null,
                ),
                label: Text(
                  splitCount > 1
                      ? '÷$splitCount'
                      : (hasExcluded ? 'Excl.' : 'Split'),
                  style: const TextStyle(fontSize: 12),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
                  side: BorderSide(
                    color: (hasExcluded || splitCount > 1)
                        ? const Color(0xFF0D8F4F)
                        : Colors.grey.withValues(alpha: 0.4),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: isLoading
                    ? null
                    : () {
                        HapticFeedback.lightImpact();
                        onCompare();
                      },
                icon: isLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.compare_arrows, size: 18),
                label: const Text('Compare'),
              ),
            ],
          ),
          if (showSplitAndExcluded || hasExcluded || splitCount > 1) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: nonEligibleController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*'))],
                    decoration: const InputDecoration(
                      labelText: 'Alcohol / Excluded ₹',
                      hintText: '0',
                      prefixText: '₹ ',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => onInputsChanged(),
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Diners: ', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                      IconButton(
                        icon: const Icon(Icons.remove_circle_outline, size: 18),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        onPressed: splitCount > 1
                            ? () {
                                HapticFeedback.selectionClick();
                                onSplitChanged(splitCount - 1);
                              }
                            : null,
                      ),
                      Text(
                        '÷$splitCount',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline, size: 18),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        onPressed: splitCount < 20
                            ? () {
                                HapticFeedback.selectionClick();
                                onSplitChanged(splitCount + 1);
                              }
                            : null,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.credit_card, size: 14, color: Color(0xFF0D8F4F)),
              const SizedBox(width: 5),
              const Text(
                'Card Preview',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  switch (selectedCard) {
                    'mine' => '(Using your saved cards + UPI)',
                    'none' => '(No card)',
                    'all' => '(Best bank offer stacked)',
                    _ => '(${selectedCard.toUpperCase()} preview)',
                  },
                  style: TextStyle(
                    fontSize: 10.5,
                    color: Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _cardOptions.map((opt) {
                final isSelected = selectedCard == opt.key;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FilterChip(
                    selected: isSelected,
                    showCheckmark: false,
                    avatar: Icon(
                      opt.icon,
                      size: 13,
                      color: isSelected ? Colors.white : const Color(0xFF0D8F4F),
                    ),
                    label: Text(
                      opt.label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                        color: isSelected
                            ? Colors.white
                            : (isDark ? Colors.white70 : Colors.black87),
                      ),
                    ),
                    selectedColor: const Color(0xFF0D8F4F),
                    backgroundColor: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.05),
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: isSelected
                            ? const Color(0xFF0D8F4F)
                            : (isDark ? Colors.white24 : Colors.grey.withValues(alpha: 0.3)),
                        width: 0.8,
                      ),
                    ),
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      onCardSelected(opt.key);
                    },
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}
