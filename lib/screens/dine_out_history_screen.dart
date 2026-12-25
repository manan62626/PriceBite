import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../logic/dine_out_calculator.dart';
import '../models/dine_out_quote.dart';
import '../models/saved_dine_out_comparison.dart';
import '../services/history_storage_service.dart';
import '../theme/app_theme.dart';
import 'dine_out_detail_sheet.dart';

class DineOutHistoryScreen extends StatefulWidget {
  final HistoryStorageService storageService;
  final ValueChanged<SavedDineOutComparison>? onReopenComparison;

  const DineOutHistoryScreen({
    super.key,
    required this.storageService,
    this.onReopenComparison,
  });

  @override
  State<DineOutHistoryScreen> createState() => _DineOutHistoryScreenState();
}

enum _HistoryModeFilter { all, walkin, prebook }

class _DineOutHistoryScreenState extends State<DineOutHistoryScreen> {
  List<SavedDineOutComparison> _allComparisons = [];
  List<SavedDineOutComparison> _filtered = [];
  _HistoryModeFilter _modeFilter = _HistoryModeFilter.all;
  bool _isLoading = true;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadHistory();
    _searchController.addListener(_filter);
    HistoryStorageService.changes.addListener(_onHistoryChanged);
  }

  @override
  void dispose() {
    HistoryStorageService.changes.removeListener(_onHistoryChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onHistoryChanged() {
    if (mounted) _loadHistory();
  }

  Future<void> _loadHistory() async {
    setState(() => _isLoading = true);
    final list = await widget.storageService.getSavedDineOutComparisons();
    if (mounted) {
      setState(() {
        _allComparisons = list;
        _isLoading = false;
        _applyFilters();
      });
    }
  }

  bool _isPrebookComparison(SavedDineOutComparison c) {
    if (c.bookingDate != null || (c.bookingSlot ?? '').isNotEmpty) return true;
    return c.quotes.isNotEmpty && c.quotes.every((q) => q.offerType == OfferType.preBook);
  }

  void _applyFilters() {
    final query = _searchController.text.toLowerCase().trim();
    _filtered = _allComparisons.where((c) {
      final isPrebook = _isPrebookComparison(c);
      if (_modeFilter == _HistoryModeFilter.prebook && !isPrebook) return false;
      if (_modeFilter == _HistoryModeFilter.walkin && isPrebook) return false;
      if (query.isEmpty) return true;
      final resMatch = c.restaurantName.toLowerCase().contains(query);
      final platMatch = c.quotes.any((q) => q.platformName.toLowerCase().contains(query));
      return resMatch || platMatch;
    }).toList();
  }

  void _filter() {
    setState(_applyFilters);
  }

  Future<void> _deleteItem(SavedDineOutComparison item) async {
    final success = await widget.storageService.deleteDineOutComparison(item.id);
    if (success) {
      _loadHistory();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Removed "${item.restaurantName}" comparison'),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () async {
                await widget.storageService.saveDineOutComparison(item);
                _loadHistory();
              },
            ),
          ),
        );
      }
    }
  }

  Future<void> _confirmClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear All Comparisons?'),
        content: const Text(
          'Are you sure you want to delete all saved dine-out price comparisons? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear All'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await widget.storageService.clearAllDineOut();
      _loadHistory();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('All history cleared.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Comparison History'),
        actions: [
          if (_allComparisons.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: 'Clear All',
              onPressed: _confirmClearAll,
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_allComparisons.isNotEmpty) ...[
                  _buildLifetimeSavingsBanner(
                    _allComparisons.fold<double>(0.0, (acc, c) => acc + c.maxSavingsVsBill),
                    _allComparisons.length,
                    _allComparisons.isNotEmpty
                        ? (_allComparisons.fold<double>(0.0, (acc, c) => acc + c.maxSavingsVsBill) / _allComparisons.length).round()
                        : 0,
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                    child: TextField(
                      controller: _searchController,
                      decoration: InputDecoration(
                        hintText: 'Search restaurant or platform...',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _searchController.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () => _searchController.clear(),
                              )
                            : null,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Row(
                      children: [
                        for (final entry in const [
                          (filter: _HistoryModeFilter.all, label: 'All'),
                          (filter: _HistoryModeFilter.walkin, label: 'Walk-in'),
                          (filter: _HistoryModeFilter.prebook, label: 'Pre-book'),
                        ])
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(entry.label, style: const TextStyle(fontSize: 12)),
                              selected: _modeFilter == entry.filter,
                              selectedColor: const Color(0xFF0D8F4F),
                              labelStyle: TextStyle(
                                fontWeight: _modeFilter == entry.filter ? FontWeight.bold : FontWeight.w500,
                                color: _modeFilter == entry.filter ? Colors.white : null,
                              ),
                              visualDensity: VisualDensity.compact,
                              showCheckmark: false,
                              onSelected: (_) {
                                HapticFeedback.selectionClick();
                                setState(() {
                                  _modeFilter = entry.filter;
                                  _applyFilters();
                                });
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ],

                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _loadHistory,
                    child: _allComparisons.isEmpty
                        ? ListView(
                            physics: const AlwaysScrollableScrollPhysics(),
                            children: [_buildEmptyState(context, isDark)],
                          )
                        : _filtered.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.only(top: 100),
                                    child: Center(
                                      child: Text(
                                        _searchController.text.trim().isNotEmpty
                                            ? 'No results for "${_searchController.text.trim()}"'
                                            : switch (_modeFilter) {
                                                _HistoryModeFilter.walkin => 'No Walk-in comparisons yet',
                                                _HistoryModeFilter.prebook => 'No Pre-book comparisons yet',
                                                _HistoryModeFilter.all => 'No saved comparisons yet',
                                              },
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                itemCount: _filtered.length,
                                itemBuilder: (context, index) {
                                  final item = _filtered[index];
                                  return _buildHistoryCard(context, item, isDark);
                                },
                              ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildLifetimeSavingsBanner(double totalSavings, int mealsCount, int avgSavings) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0D8F4F), Color(0xFF076635)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0D8F4F).withValues(alpha: 0.35),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.savings_rounded, color: Colors.white, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'TOTAL MONEY SAVED',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                      ),
                    ),
                    Text(
                      '₹${totalSavings.round()}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '$mealsCount ${mealsCount == 1 ? "Meal" : "Meals"}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                const Icon(Icons.celebration_rounded, color: Colors.amberAccent, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'You saved an average of ₹$avgSavings per dine-out across 4 platforms!',
                    style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, bool isDark) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: isDark ? Colors.grey.shade900 : Colors.grey.shade100,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.restaurant_menu_rounded, size: 64, color: Colors.grey.shade400),
            ),
            const SizedBox(height: 20),
            const Text(
              'No Saved Dine-Out Comparisons',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              'Compare restaurant savings across District, Swiggy Dineout, EazyDiner & Magicpin, then tap "Save Comparison" to track them here.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryCard(BuildContext context, SavedDineOutComparison item, bool isDark) {
    final winner = item.winnerBreakdown;
    final formattedDate = DateFormat('MMM dd, yyyy • hh:mm a').format(item.createdAt);

    return Dismissible(
      key: Key(item.id),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          color: Colors.red.shade400,
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      onDismissed: (_) => _deleteItem(item),
      child: Card(
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            HapticFeedback.lightImpact();
            DineOutDetailSheet.show(
              context,
              item,
              onLoadIntoCompare: () {
                if (widget.onReopenComparison != null) {
                  widget.onReopenComparison!(item);
                }
              },
            );
          },
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.restaurantName,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Bill: ${DineOutCalculator.formatRupees(item.totalBill)} • $formattedDate',
                            style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                          ),
                          if (item.bookingDate != null || (item.bookingSlot ?? '').isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                [
                                  'Pre-book',
                                  if (item.bookingDate != null)
                                    DateFormat('EEE, d MMM').format(item.bookingDate!),
                                  if ((item.bookingSlot ?? '').isNotEmpty)
                                    '${item.bookingSlot![0].toUpperCase()}${item.bookingSlot!.substring(1)}',
                                ].join(' • '),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.cheapestGreen,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, size: 20),
                      color: Colors.grey.shade500,
                      onPressed: () => _deleteItem(item),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                Row(
                  children: [
                    if (winner != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF1B3B2B) : const Color(0xFFE8F5E9),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: AppTheme.cheapestGreen.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.emoji_events, color: AppTheme.cheapestGreen, size: 14),
                            const SizedBox(width: 4),
                            Text(
                              '${winner.quote.platformName}: ${DineOutCalculator.formatRupees(winner.effectiveCost)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                                color: AppTheme.cheapestGreen,
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(width: 8),
                    if (item.maxSavingsVsBill > 0)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: isDark ? Colors.grey.shade900 : Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'Saved ${DineOutCalculator.formatRupees(item.maxSavingsVsBill)}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isDark ? Colors.grey.shade300 : Colors.grey.shade700,
                          ),
                        ),
                      ),
                    const Spacer(),
                    Text(
                      '${item.quotes.length} apps',
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
