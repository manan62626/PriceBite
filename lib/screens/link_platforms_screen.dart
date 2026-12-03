import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/linking.dart';
import '../core/models.dart';
import '../services/offer_service.dart';

class LinkPlatformsScreen extends StatefulWidget {
  final String restaurantId;
  final String restaurantName;
  final String swiggyCity;
  final String eazyCitySlug;

  const LinkPlatformsScreen({
    super.key,
    required this.restaurantId,
    required this.restaurantName,
    this.swiggyCity = '',
    this.eazyCitySlug = '',
  });

  @override
  State<LinkPlatformsScreen> createState() => _LinkPlatformsScreenState();
}

class _LinkPlatformsScreenState extends State<LinkPlatformsScreen> {
  final OfferService _offerService = OfferService();
  List<PlatformLink> _links = [];
  bool _isLoading = true;

  static const Map<Site, _PlatformInfo> _info = {
    Site.swiggy: _PlatformInfo(
      name: 'Swiggy Dineout',
      color: Color(0xFFFC8019),
      icon: Icons.delivery_dining,
      hint: 'Open Swiggy Dineout → restaurant page → Share → paste URL here',
      searchBase: 'https://www.swiggy.com/dineout',
    ),
    Site.district: _PlatformInfo(
      name: 'District (by Zomato)',
      color: Color(0xFFE23744),
      icon: Icons.local_activity,
      hint: 'Open District app → restaurant page → Share → paste URL here',
      searchBase: 'https://www.district.in/search?tab=dining&q=',
    ),
    Site.eazydiner: _PlatformInfo(
      name: 'EazyDiner',
      color: Color(0xFFE94B3C),
      icon: Icons.table_restaurant,
      hint: 'Open EazyDiner → restaurant page → Share → paste URL here',
      searchBase: 'https://www.eazydiner.com',
    ),
    Site.magicpin: _PlatformInfo(
      name: 'Magicpin',
      color: Color(0xFF8A2BE2),
      icon: Icons.auto_awesome,
      hint: 'Open Magicpin app → restaurant page → Share → paste URL here',
      searchBase: 'https://magicpin.in/search?query=',
    ),
  };

  void _searchOnPlatform(Site site) async {
    final query = Uri.encodeComponent(widget.restaurantName);
    String url;
    switch (site) {
      case Site.swiggy:
        url = widget.swiggyCity.isNotEmpty
            ? 'https://www.swiggy.com/dineout/${widget.swiggyCity}'
            : 'https://www.swiggy.com/dineout';
        break;
      case Site.district:
        url = 'https://www.district.in/search?tab=dining&q=$query';
        break;
      case Site.eazydiner:
        url = widget.eazyCitySlug.isNotEmpty
            ? 'https://www.eazydiner.com/${widget.eazyCitySlug}/restaurants?q=$query'
            : 'https://www.eazydiner.com/search?q=$query';
        break;
      case Site.magicpin:
        url = 'https://magicpin.in/search?query=$query';
        break;
    }
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _loadLinks();
  }

  Future<void> _loadLinks() async {
    final links = await _offerService.loadLinks(widget.restaurantId);
    if (mounted) setState(() { _links = links; _isLoading = false; });
  }

  PlatformLink? _linkFor(Site site) {
    try { return _links.firstWhere((l) => l.site == site); } catch (_) { return null; }
  }

  void _pasteDialog(Site site) async {
    final info = _info[site]!;
    final controller = TextEditingController();
    try {
      // Try clipboard first
      try {
        final data = await Clipboard.getData('text/plain');
        if (data?.text != null) controller.text = data!.text!;
      } catch (_) {}

      if (!mounted) return;

      final res = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Row(
            children: [
              Icon(info.icon, color: info.color, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text('Link ${info.name}', style: const TextStyle(fontSize: 16))),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(info.hint, style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Restaurant URL',
                  hintText: 'Paste link here...',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Link')),
          ],
        ),
      );

      if (res != null && res.isNotEmpty) {
        final link = await _offerService.addLinkFromText(widget.restaurantId, res);
        if (mounted) {
          if (link != null) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('${info.name} linked! ✓'),
              backgroundColor: const Color(0xFF0D8F4F),
              behavior: SnackBarBehavior.floating,
            ));
            await _loadLinks();
          } else {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('URL not recognised. Try copying from the app\'s share sheet.'),
              backgroundColor: Colors.red,
              behavior: SnackBarBehavior.floating,
            ));
          }
        }
      }
    } finally {
      controller.dispose();
    }
  }

  void _removeLink(Site site) async {
    final links = await _offerService.loadLinks(widget.restaurantId);
    final updated = links.where((l) => l.site != site).toList();
    await _offerService.saveLinks(widget.restaurantId, updated);
    await _loadLinks();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.restaurantName), elevation: 0),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  color: Theme.of(context).colorScheme.primaryContainer.withValues(alpha: 0.5),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  child: const Padding(
                    padding: EdgeInsets.all(14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.info_outline, size: 18, color: Colors.grey),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Link this restaurant on each platform once. After that, PriceBite fetches live offers automatically every time you compare.',
                            style: TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ...Site.values.map((site) => _buildSiteCard(site)),
                const SizedBox(height: 24),
                if (_links.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () => Navigator.pop(context, true),
                    icon: const Icon(Icons.compare_arrows),
                    label: const Text('Compare Prices Now'),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                  ),
              ],
            ),
    );
  }

  Widget _buildSiteCard(Site site) {
    final info = _info[site]!;
    final link = _linkFor(site);
    final isLinked = link != null;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isLinked ? const Color(0xFF0D8F4F).withValues(alpha: 0.5) : info.color.withValues(alpha: 0.2),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: info.color.withValues(alpha: 0.15),
                  radius: 18,
                  child: Icon(info.icon, color: info.color, size: 18),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(info.name, style: const TextStyle(fontWeight: FontWeight.bold))),
                if (isLinked)
                  const Icon(Icons.check_circle, color: Color(0xFF0D8F4F), size: 20)
                else
                  const Icon(Icons.radio_button_unchecked, color: Colors.grey, size: 20),
              ],
            ),
            const SizedBox(height: 10),
            if (isLinked) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D8F4F).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.link, size: 14, color: Color(0xFF0D8F4F)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        link.fetchUrl,
                        style: const TextStyle(fontSize: 11, color: Color(0xFF0D8F4F)),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _pasteDialog(site),
                      icon: const Icon(Icons.edit, size: 14),
                      label: const Text('Change Link'),
                      style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => _removeLink(site),
                    icon: const Icon(Icons.delete_outline, size: 14),
                    label: const Text('Remove'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: Colors.red,
                      side: const BorderSide(color: Colors.red),
                    ),
                  ),
                ],
              ),
            ] else ...[
              Text(info.hint, style: const TextStyle(fontSize: 11, color: Colors.grey)),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _searchOnPlatform(site),
                      icon: const Icon(Icons.search, size: 15),
                      label: Text('Find on ${info.name}', style: const TextStyle(fontSize: 11), overflow: TextOverflow.ellipsis),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: info.color,
                        side: BorderSide(color: info.color.withValues(alpha: 0.5)),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _pasteDialog(site),
                      icon: const Icon(Icons.add_link, size: 15),
                      label: const Text('Paste URL', style: TextStyle(fontSize: 11)),
                      style: FilledButton.styleFrom(
                        backgroundColor: info.color,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PlatformInfo {
  final String name;
  final Color color;
  final IconData icon;
  final String hint;
  final String searchBase;
  const _PlatformInfo({required this.name, required this.color, required this.icon, required this.hint, required this.searchBase});
}
