import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../core/models.dart';
import '../core/state.dart';

/// Top controls on LiveCompareScreen:
/// Walk-in vs Pre-book toggle, Calendar date picker (Today / Tomorrow / custom date),
/// time-aware Breakfast / Lunch / Dinner slot chips, Guests stepper, Total Bill,
/// and Payment Method selector (`My Cards`, `UPI`, `Wallet`).
class CompareBillControls extends StatelessWidget {
  final Mode mode;
  final ValueChanged<Mode> onModeChanged;
  final TextEditingController billController;
  final bool isLoading;
  final VoidCallback onCompare;
  final VoidCallback onInputsChanged;
  final PaymentMethodMode paymentMethod;
  final ValueChanged<PaymentMethodMode> onPaymentMethodChanged;
  final bool hasSavedCards;
  final bool hasSavedWallets;
  final VoidCallback? onManagePaymentMethods;
  final BookingSlot bookingSlot;
  final ValueChanged<BookingSlot>? onSlotChanged;
  final DateTime? selectedDate;
  final ValueChanged<DateTime>? onDateChanged;
  final DateTime? nowOverride;
  final int guests;
  final ValueChanged<int>? onGuestsChanged;

  const CompareBillControls({
    super.key,
    required this.mode,
    required this.onModeChanged,
    required this.billController,
    required this.isLoading,
    required this.onCompare,
    required this.onInputsChanged,
    this.paymentMethod = PaymentMethodMode.upi,
    required this.onPaymentMethodChanged,
    this.hasSavedCards = false,
    this.hasSavedWallets = false,
    this.onManagePaymentMethods,
    this.bookingSlot = BookingSlot.lunch,
    this.onSlotChanged,
    this.selectedDate,
    this.onDateChanged,
    this.nowOverride,
    this.guests = 2,
    this.onGuestsChanged,
  });

  static const _paymentOptions = <({PaymentMethodMode mode, String label, IconData icon})>[
    (mode: PaymentMethodMode.cards, label: 'My Cards', icon: Icons.credit_card),
    (mode: PaymentMethodMode.upi, label: 'UPI', icon: Icons.account_balance),
    (mode: PaymentMethodMode.wallet, label: 'Wallet', icon: Icons.account_balance_wallet),
  ];

  static const _mealSlots = <BookingSlot>[
    BookingSlot.breakfast,
    BookingSlot.lunch,
    BookingSlot.dinner,
  ];

  Future<void> _openCalendar(BuildContext context, DateTime now, DateTime activeDate) async {
    final today = DateTime(now.year, now.month, now.day);
    final initial = activeDate.isBefore(today) ? today : activeDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: today.add(const Duration(days: 30)),
      helpText: 'Select dining date',
    );
    if (picked != null && onDateChanged != null) {
      HapticFeedback.selectionClick();
      onDateChanged!(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final now = nowOverride ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final activeDate = selectedDate != null
        ? DateTime(selectedDate!.year, selectedDate!.month, selectedDate!.day)
        : today;
    final isToday = BookingSlotInfo.isSameCalendarDay(activeDate, today);
    final isTomorrow = BookingSlotInfo.isSameCalendarDay(activeDate, tomorrow);
    final isCustomDate = !isToday && !isTomorrow;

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
          if (mode == Mode.booking &&
              (onDateChanged != null || onSlotChanged != null || onGuestsChanged != null)) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (onDateChanged != null) ...[
                    ChoiceChip(
                      label: Text(
                        'Today',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isToday ? FontWeight.bold : FontWeight.w500,
                          color: isToday ? Colors.white : null,
                        ),
                      ),
                      selected: isToday,
                      selectedColor: const Color(0xFF0D8F4F),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      onSelected: (_) {
                        HapticFeedback.selectionClick();
                        onDateChanged!(today);
                      },
                    ),
                    ChoiceChip(
                      label: Text(
                        'Tomorrow',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isTomorrow ? FontWeight.bold : FontWeight.w500,
                          color: isTomorrow ? Colors.white : null,
                        ),
                      ),
                      selected: isTomorrow,
                      selectedColor: const Color(0xFF0D8F4F),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      onSelected: (_) {
                        HapticFeedback.selectionClick();
                        onDateChanged!(tomorrow);
                      },
                    ),
                    ActionChip(
                      avatar: Icon(
                        Icons.calendar_month_rounded,
                        size: 14,
                        color: isCustomDate ? Colors.white : const Color(0xFF0D8F4F),
                      ),
                      label: Text(
                        isCustomDate ? DateFormat('EEE, d MMM').format(activeDate) : 'Date',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isCustomDate ? FontWeight.bold : FontWeight.w500,
                          color: isCustomDate ? Colors.white : null,
                        ),
                      ),
                      backgroundColor: isCustomDate ? const Color(0xFF0D8F4F) : null,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      onPressed: () => _openCalendar(context, now, activeDate),
                    ),
                  ],
                  if (onGuestsChanged != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isDark ? Colors.white24 : Colors.grey.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.event_seat_rounded, size: 13, color: Color(0xFF0D8F4F)),
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: guests > 1
                                ? () {
                                    HapticFeedback.selectionClick();
                                    onGuestsChanged!(guests - 1);
                                  }
                                : null,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.remove, size: 14),
                            ),
                          ),
                          Text(
                            '$guests ${guests == 1 ? 'guest' : 'guests'}',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                          ),
                          InkWell(
                            onTap: guests < 20
                                ? () {
                                    HapticFeedback.selectionClick();
                                    onGuestsChanged!(guests + 1);
                                  }
                                : null,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.add, size: 14),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (onSlotChanged != null) ...[
              const SizedBox(height: 6),
              Row(
                children: _mealSlots.map((slot) {
                  final enabled = slot.isEnabledOnDate(activeDate, now);
                  final selected = enabled && bookingSlot == slot;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: slot == BookingSlot.dinner ? 0 : 6),
                      child: ChoiceChip(
                        label: SizedBox(
                          width: double.infinity,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                slot.label,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: selected ? FontWeight.bold : FontWeight.w600,
                                  color: selected
                                      ? Colors.white
                                      : (enabled ? null : Colors.grey),
                                ),
                              ),
                              Text(
                                slot.timeRange,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  color: selected
                                      ? Colors.white70
                                      : (enabled ? Colors.grey : Colors.grey.withValues(alpha: 0.55)),
                                ),
                              ),
                            ],
                          ),
                        ),
                        selected: selected,
                        selectedColor: const Color(0xFF0D8F4F),
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                        onSelected: enabled
                            ? (_) {
                                HapticFeedback.selectionClick();
                                onSlotChanged!(slot);
                              }
                            : null,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ],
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
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.payments_outlined, size: 14, color: Color(0xFF0D8F4F)),
              const SizedBox(width: 5),
              const Text(
                'Payment Method',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  switch (paymentMethod) {
                    PaymentMethodMode.cards =>
                      hasSavedCards ? '(Using your saved bank cards)' : '(No cards saved in Settings)',
                    PaymentMethodMode.upi =>
                      hasSavedCards ? '(Using generic UPI offers)' : '(Default — no card saved)',
                    PaymentMethodMode.wallet =>
                      hasSavedWallets ? '(Using your selected wallets)' : '(No wallet selected in Settings)',
                  },
                  style: TextStyle(
                    fontSize: 10.5,
                    color: ((paymentMethod == PaymentMethodMode.cards && !hasSavedCards) ||
                            (paymentMethod == PaymentMethodMode.wallet && !hasSavedWallets))
                        ? Colors.orangeAccent
                        : Theme.of(context).colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (onManagePaymentMethods != null &&
                  ((paymentMethod == PaymentMethodMode.cards && !hasSavedCards) ||
                      (paymentMethod == PaymentMethodMode.wallet && !hasSavedWallets)))
                InkWell(
                  onTap: onManagePaymentMethods,
                  borderRadius: BorderRadius.circular(8),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: Text(
                      'Add',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0D8F4F),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: _paymentOptions.map((opt) {
              final isSelected = paymentMethod == opt.mode;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: opt.mode == PaymentMethodMode.wallet ? 0 : 6),
                  child: FilterChip(
                    selected: isSelected,
                    showCheckmark: false,
                    avatar: Icon(
                      opt.icon,
                      size: 13,
                      color: isSelected ? Colors.white : const Color(0xFF0D8F4F),
                    ),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        opt.label,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                          color: isSelected
                              ? Colors.white
                              : (isDark ? Colors.white70 : Colors.black87),
                        ),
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
                      onPaymentMethodChanged(opt.mode);
                    },
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }
}
