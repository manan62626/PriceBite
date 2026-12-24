import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../logic/dine_out_calculator.dart';
import '../models/saved_dine_out_comparison.dart';
import '../theme/app_theme.dart';

class DineOutDetailSheet extends StatelessWidget {
  final SavedDineOutComparison comparison;
  final VoidCallback? onLoadIntoCompare;

  const DineOutDetailSheet({
    super.key,
    required this.comparison,
    this.onLoadIntoCompare,
  });

  static void show(
    BuildContext context,
    SavedDineOutComparison comparison, {
    VoidCallback? onLoadIntoCompare,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DineOutDetailSheet(
        comparison: comparison,
        onLoadIntoCompare: onLoadIntoCompare,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final evaluation = comparison.evaluation;
    final formattedDate = DateFormat('EEE, dd MMM yyyy • hh:mm a').format(comparison.createdAt);

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Drag handle
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade400,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),

              // Title and Date
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          comparison.restaurantName,
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Bill: ${DineOutCalculator.formatRupees(comparison.totalBill)} '
                          '${comparison.notEligibleAmount > 0 ? "(Non-eligible: ${DineOutCalculator.formatRupees(comparison.notEligibleAmount)}) " : ""}'
                          '• $formattedDate',
                          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                        ),
                        if (comparison.bookingDate != null || (comparison.bookingSlot ?? '').isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppTheme.cheapestGreen.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              [
                                'Pre-book',
                                if (comparison.bookingDate != null)
                                  DateFormat('EEE, d MMM').format(comparison.bookingDate!),
                                if ((comparison.bookingSlot ?? '').isNotEmpty)
                                  '${comparison.bookingSlot![0].toUpperCase()}${comparison.bookingSlot!.substring(1)}',
                              ].join(' • '),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppTheme.cheapestGreen,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Winner Callout
              if (evaluation.winner != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1B3B2B) : const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.cheapestGreen.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.emoji_events, color: AppTheme.cheapestGreen, size: 24),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Cheapest: ${evaluation.winner!.quote.platformName} (${DineOutCalculator.formatRupees(evaluation.winner!.effectiveCost)})',
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.cheapestGreen,
                              ),
                            ),
                            Text(
                              'Saves ${DineOutCalculator.formatRupees(evaluation.maxSavingsVsBill)} vs direct bill (${DineOutCalculator.formatRupees(comparison.totalBill)})',
                              style: TextStyle(fontSize: 12, color: isDark ? Colors.grey.shade300 : Colors.grey.shade800),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 8),
              // Disclaimer note
              Text(
                'Note: Confirm the restaurant accepts this offer before you order.',
                style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 12),

              // Side-by-side Table
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        columnSpacing: 18,
                        headingRowColor: WidgetStateProperty.all(
                          isDark ? Colors.grey.shade900 : Colors.grey.shade100,
                        ),
                        columns: [
                          const DataColumn(
                            label: Text('Calculation Step', style: TextStyle(fontWeight: FontWeight.bold)),
                          ),
                          ...evaluation.rankedBreakdowns.map((b) {
                            final q = b.quote;
                            final isWinner = evaluation.winner?.quote.id == q.id;
                            return DataColumn(
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    q.platformName,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: isWinner ? AppTheme.cheapestGreen : null,
                                    ),
                                  ),
                                  if (isWinner) ...[
                                    const SizedBox(width: 4),
                                    const Icon(Icons.check_circle, color: AppTheme.cheapestGreen, size: 14),
                                  ],
                                ],
                              ),
                            );
                          }),
                        ],
                        rows: [
                          _buildRow('Offer Type', evaluation.rankedBreakdowns, (b) => b.quote.offerType.displayName),
                          _buildRow('Total Bill', evaluation.rankedBreakdowns, (b) => DineOutCalculator.formatRupees(b.bill)),
                          _buildRow('Non-eligible (alcohol, etc.)', evaluation.rankedBreakdowns, (b) => DineOutCalculator.formatRupees(b.notEligible)),
                          _buildRow('Eligible Base', evaluation.rankedBreakdowns, (b) => DineOutCalculator.formatRupees(b.eligible)),
                          _buildRow(
                            'Platform Discount',
                            evaluation.rankedBreakdowns,
                            (b) => '- ${DineOutCalculator.formatRupees(b.platformDiscount)}',
                            textColor: Colors.green,
                          ),
                          _buildRow('After Platform Discount', evaluation.rankedBreakdowns, (b) => DineOutCalculator.formatRupees(b.afterPlatform)),
                          _buildRow(
                            'Bank Discount',
                            evaluation.rankedBreakdowns,
                            (b) => b.bankDiscount > 0
                                ? '- ${DineOutCalculator.formatRupees(b.bankDiscount)} (${b.quote.bankName ?? "Bank"})'
                                : '₹0',
                            textColor: Colors.green,
                          ),
                          if (evaluation.rankedBreakdowns.any((b) => b.creditsApplied > 0))
                            _buildRow(
                              'Credits Applied',
                              evaluation.rankedBreakdowns,
                              (b) => b.creditsApplied > 0
                                  ? '- ${DineOutCalculator.formatRupees(b.creditsApplied)}'
                                  : '₹0',
                              textColor: Colors.teal,
                            ),
                          _buildRow('Convenience Fee', evaluation.rankedBreakdowns, (b) => '+ ${DineOutCalculator.formatRupees(b.quote.convenienceFee)}'),
                          if (evaluation.rankedBreakdowns.any((b) => b.coverCharge > 0))
                            _buildRow(
                              'Redeemable Cover',
                              evaluation.rankedBreakdowns,
                              (b) => b.coverCharge > 0
                                  ? '${DineOutCalculator.formatRupees(b.coverCharge)} (adjusted)'
                                  : '₹0',
                            ),
                          _buildRow('Payable at Restaurant', evaluation.rankedBreakdowns, (b) => DineOutCalculator.formatRupees(b.payable), isBold: true),
                          _buildRow(
                            'Booking Fee Paid',
                            evaluation.rankedBreakdowns,
                            (b) => b.quote.bookingAmount > 0
                                ? '${DineOutCalculator.formatRupees(b.quote.bookingAmount)} (${b.quote.isBookingAdjusted ? "credited" : "extra"})'
                                : '₹0',
                          ),
                          _buildRow('Total Out-of-pocket', evaluation.rankedBreakdowns, (b) => DineOutCalculator.formatRupees(b.totalSpent), isBold: true),
                          _buildRow(
                            'Cashback / Points',
                            evaluation.rankedBreakdowns,
                            (b) => b.quote.cashbackValue > 0
                                ? '- ${DineOutCalculator.formatRupees(b.quote.cashbackValue)}'
                                : '₹0',
                            textColor: Colors.green,
                          ),
                          _buildRow(
                            'EFFECTIVE COST',
                            evaluation.rankedBreakdowns,
                            (b) => DineOutCalculator.formatRupees(b.effectiveCost),
                            isBold: true,
                            isFinal: true,
                            winnerId: evaluation.winner?.quote.id,
                          ),
                          _buildRow(
                            'Savings vs Direct Bill',
                            evaluation.rankedBreakdowns,
                            (b) => '${DineOutCalculator.formatRupees(b.savingsVsBill)} saved',
                            isBold: true,
                            textColor: AppTheme.cheapestGreen,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    if (onLoadIntoCompare != null)
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton.icon(
                          onPressed: () {
                            Navigator.pop(context);
                            onLoadIntoCompare!();
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Theme.of(context).colorScheme.primary,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Re-open in Comparison Screen', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  DataRow _buildRow(
    String label,
    List<DineOutBreakdown> rankedBreakdowns,
    String Function(DineOutBreakdown b) extractor, {
    bool isBold = false,
    bool isFinal = false,
    Color? textColor,
    String? winnerId,
  }) {
    return DataRow(
      cells: [
        DataCell(
          Text(
            label,
            style: TextStyle(
              fontWeight: isBold || isFinal ? FontWeight.bold : FontWeight.normal,
              fontSize: isFinal ? 13 : 12,
            ),
          ),
        ),
        ...rankedBreakdowns.map((breakdown) {
          final isWinner = winnerId == breakdown.quote.id;

          return DataCell(
            Text(
              extractor(breakdown),
              style: TextStyle(
                fontWeight: isBold || isFinal ? FontWeight.bold : FontWeight.normal,
                fontSize: isFinal ? 14 : 12,
                color: isFinal && isWinner ? AppTheme.cheapestGreen : textColor,
              ),
            ),
          );
        }),
      ],
    );
  }
}
