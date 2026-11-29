import 'models.dart';

class PlatformLink {
  final Site site;
  final String url;
  final String? id; // Restaurant platform ID
  const PlatformLink(this.site, this.url, [this.id]);

  String get fetchUrl {
    if (site == Site.swiggy) {
      if (url.startsWith('http') && url.contains('/dineout')) return url;
      if (id != null && id!.isNotEmpty) {
        return 'https://www.swiggy.com/restaurants/$id/dineout';
      }
      return url;
    }
    if (url.startsWith('http://') || url.startsWith('https://')) return url;
    if (site == Site.magicpin) {
      if (id != null && RegExp(r'^\d+$').hasMatch(id!)) {
        return 'https://magicpin.in/profilemerchant?userId=$id';
      }
      return 'https://magicpin.in';
    }
    return url;
  }

  Map<String, dynamic> toJson() => {'site': site.name, 'url': url, 'id': id};
  static PlatformLink fromJson(Map j) =>
      PlatformLink(Site.values.byName(j['site'] as String), j['url'] as String, j['id'] as String?);
}

/// Accepts a pasted or shared URL / share text and returns a link if it recognises one.
PlatformLink? parseLink(String text) {
  final t = text.trim();
  final lower = t.toLowerCase();

  if (lower.contains('swiggy')) {
    final m = RegExp(r'swiggy\.com/restaurants/(?:[a-z0-9-]+/)*?(\d+)(?:/dineout)?', caseSensitive: false)
            .firstMatch(t) ??
        RegExp(r'swiggy\.com/restaurants/(?:[a-z0-9-]+/)*[a-z0-9-]+-(\d+)/dineout', caseSensitive: false)
            .firstMatch(t) ??
        RegExp(r'details(?:/|%2F)(\d+)', caseSensitive: false).firstMatch(t) ??
        RegExp(r'restaurant(?:_id|Id)=(\d+)', caseSensitive: false).firstMatch(t);
    if (m != null) {
      final id = m.group(1)!;
      final urlMatch = RegExp(r'https?://www\.swiggy\.com/restaurants/[^\s?#]+/dineout', caseSensitive: false).firstMatch(t);
      return PlatformLink(
        Site.swiggy,
        urlMatch?.group(0) ?? 'https://www.swiggy.com/restaurants/$id/dineout',
        id,
      );
    }
  }

  var m = RegExp(r'eazydiner\.com/([a-z-]+)/([a-z0-9-]+-(\d{5,7}))', caseSensitive: false).firstMatch(t);
  if (m != null) {
    return PlatformLink(Site.eazydiner, 'https://www.eazydiner.com/${m.group(1)}/${m.group(2)}', m.group(3));
  }

  m = RegExp(r'district\.in/dining/([a-z0-9-]+)/([a-z0-9-]+)', caseSensitive: false).firstMatch(t);
  if (m != null) {
    final slug = m.group(2)!;
    if (slug.contains('-') && !slug.endsWith('-restaurants')) {
      return PlatformLink(Site.district, 'https://www.district.in/dining/${m.group(1)}/$slug');
    }
  }

  if (lower.startsWith('edition://r/')) {
    final ed = RegExp(r'edition://r/(\d+)', caseSensitive: false).firstMatch(t);
    if (ed != null) {
      return PlatformLink(Site.district, t, ed.group(1));
    }
  }

  if (lower.contains('magicpin')) {
    final mpUser = RegExp(r'(?:userId|merchantId|merchant_id|muid)=(\d+)', caseSensitive: false).firstMatch(t);
    if (mpUser != null) {
      final uid = mpUser.group(1)!;
      final canonical = t.startsWith('http') ? t : 'https://magicpin.in/profilemerchant?userId=$uid';
      return PlatformLink(Site.magicpin, canonical, uid);
    }
    final mpStore = RegExp(r'/store/([a-zA-Z0-9_\-]+)', caseSensitive: false).firstMatch(t);
    if (mpStore != null) {
      return PlatformLink(Site.magicpin, t, mpStore.group(1));
    }
    return PlatformLink(Site.magicpin, t);
  }
  return null;
}
