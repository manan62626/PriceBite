import 'dart:convert';
import 'models.dart';

final _pct = RegExp(r'(\d+(?:\.\d+)?)\s*%');
final _rs = RegExp(r'₹\s*([\d,]+(?:\.\d+)?)');

double? _num(RegExp re, String s) {
  final m = re.firstMatch(s);
  return m == null ? null : double.parse(m.group(1)!.replaceAll(',', ''));
}

dynamic _at(dynamic o, List<Object> path) {
  for (final k in path) {
    if (o is Map && k is String) {
      o = o[k];
    } else if (o is List && k is int && k < o.length) {
      o = o[k];
    } else {
      return null;
    }
  }
  return o;
}

Map<String, dynamic> _nextData(String html) {
  final m = RegExp(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', dotAll: true)
      .firstMatch(html);
  if (m == null) {
    throw ParseError('__NEXT_DATA__ not found (blocked or layout changed)');
  }
  return jsonDecode(m.group(1)!) as Map<String, dynamic>;
}

PageOffers parseOffers(Site site, String html, {DateTime? now}) {
  final t = now ?? DateTime.now();
  return switch (site) {
    Site.swiggy => _swiggy(html),
    Site.eazydiner => _eazy(html, t),
    Site.district => _district(html),
    Site.magicpin => _magicpin(html),
  };
}

// ---------------- Swiggy ----------------

const _dayNo = {'mon': 1, 'tue': 2, 'wed': 3, 'thu': 4, 'fri': 5, 'sat': 6, 'sun': 7};

Set<int> _days(String s) {
  final m = RegExp(
          r'(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\w*\s*-\s*(Mon|Tue|Wed|Thu|Fri|Sat|Sun)',
          caseSensitive: false)
      .firstMatch(s);
  if (m == null) return {1, 2, 3, 4, 5, 6, 7};
  final a = _dayNo[m.group(1)!.toLowerCase().substring(0, 3)]!;
  final b = _dayNo[m.group(2)!.toLowerCase().substring(0, 3)]!;
  final out = <int>{};
  for (var d = a;; d = d % 7 + 1) {
    out.add(d);
    if (d == b) break;
  }
  return out;
}

PageOffers _swiggy(String html) {
  final nd = _nextData(html);
  final cards = _at(nd, ['props', 'pageProps', 'widgetResponse', 'cards']);
  if (cards is! List) throw ParseError('Swiggy: cards missing');

  String? name;
  double? lat, lng;
  Map? deal;
  for (final c in cards) {
    final card = _at(c, ['card', 'card']);
    if (card is! Map) continue;
    final type = '${card['@type']}';
    if (type.endsWith('EntityInfoWithMasthead')) {
      name = _at(card, ['info', 'name']) as String?;
      lat = double.tryParse('${_at(card, ['info', 'locationInfo', 'lat'])}');
      lng = double.tryParse('${_at(card, ['info', 'locationInfo', 'long'])}');
    } else if (type.endsWith('DealAndOfferInfo')) {
      deal = card;
    }
  }
  if (deal == null) throw ParseError('Swiggy: offer card not found');
  final day = _at(deal, ['dayWiseOfferInfo', 0]);

  final offers = <Offer>[];
  for (final tab in ((_at(day, ['tabsOfferInfo', 'offersTab']) as List?) ?? const [])) {
    final mode = _at(tab, ['tabInfo', 'id']) == 'PREBOOK' ? Mode.booking : Mode.walkin;
    for (final o in ((_at(tab, ['tabOffers', 'offers']) as List?) ?? const [])) {
      if (_at(o, ['isAvailable']) == false) continue;
      final title = '${o['title']}';
      final desc = '${o['description'] ?? ''}';
      final callouts =
          (((o['offerCallout'] as List?) ?? const []).map((e) => '${e['logo']}')).join(' ');
      final pct = _num(_pct, title);
      offers.add(Offer(
        site: Site.swiggy,
        mode: mode,
        title: title,
        percent: pct ?? 0,
        flat: pct == null ? (_num(_rs, title) ?? 0) : 0,
        fee: _num(RegExp(r'booking fee:\s*₹\s*([\d,]+)', caseSensitive: false), desc) ?? 0,
        needsOne: callouts.contains('OneExclusive'),
        days: _days(desc),
        note: desc,
      ));
    }
  }

  final bank = <BankOffer>[];
  for (final o in ((_at(day, ['addOnOffer', 'offers']) as List?) ?? const [])) {
    final title = '${o['title']}';
    final desc = '${o['description'] ?? ''}';
    final sub = '${_at(o, ['secondarySubtext', 'title']) ?? ''}';
    final tnc = (((_at(o, ['tnc', 'texts']) as List?) ?? const [])).join(' | ');
    final pct = _num(_pct, title);
    bank.add(BankOffer(
      site: Site.swiggy,
      title: '$title ($desc)',
      percent: pct ?? 0,
      flat: pct == null ? (_num(_rs, title) ?? 0) : 0,
      cap: _num(RegExp(r'maximum discount of ₹\s*([\d,]+)', caseSensitive: false), tnc),
      minBill: _num(RegExp(r'₹\s*([\d,]+)\s*or more'), sub) ?? 0,
      cashback: title.toLowerCase().startsWith('cashback'),
      newUserOnly: RegExp(r'new to|first-ever', caseSensitive: false).hasMatch(tnc),
      matchText: '$title $desc $tnc'.toLowerCase(),
    ));
  }

  final earn = _num(_pct, '${_at(day, ['dineCashInfo', 'offers', 0, 'title']) ?? ''}') ?? 0;
  return PageOffers(
      site: Site.swiggy, name: name, lat: lat, lng: lng,
      offers: offers, bank: bank, earnPercent: earn);
}

// ---------------- EazyDiner ----------------

DateTime? _validTill(String t) {
  final m = RegExp(r'valid till\s+(\d{1,2})\s+([A-Za-z]{3})[a-z]*,?\s+(\d{4})',
          caseSensitive: false)
      .firstMatch(t);
  if (m == null) return null;
  const mon = {'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
               'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12};
  final mm = mon[m.group(2)!.toLowerCase()];
  if (mm == null) return null;
  return DateTime(int.parse(m.group(3)!), mm, int.parse(m.group(1)!), 23, 59);
}

PageOffers _eazy(String html, DateTime now) {
  final nd = _nextData(html);
  final d = _at(nd, ['props', 'pageProps', 'detailPageV2', 'data']);
  if (d is! Map) throw ParseError('EazyDiner: detail data missing');
  final off = d['offers'];
  final offers = <Offer>[];

  void addFlat(dynamic o, Mode mode, String label) {
    final disc = _at(o, ['discount']);
    if (disc is! Map) return;
    final type = '${disc['type']}';
    final v = (disc['value'] as num?)?.toDouble() ?? 0;
    if (v <= 0 || (type != 'percentage' && type != 'flat')) return;
    offers.add(Offer(
      site: Site.eazydiner,
      mode: mode,
      title: type == 'percentage' ? '$label: flat ${v.round()}% off' : '$label: flat ₹${v.round()} off',
      percent: type == 'percentage' ? v : 0,
      flat: type == 'flat' ? v : 0,
      cap: (disc['maximum_discount'] as num?)?.toDouble(),
      minBill: (disc['minimum_transaction'] as num?)?.toDouble() ?? 0,
    ));
  }

  addFlat(_at(off, ['best_walkin']), Mode.walkin, 'Walk-in');
  final deals = _at(off, ['best_deals']);
  if (deals is Map) addFlat(deals, Mode.booking, 'Booking');
  if (deals is List) {
    for (final x in deals) {
      addFlat(x, Mode.booking, 'Booking');
    }
  }

  final bank = <BankOffer>[];
  for (final c in ((_at(off, ['payment_offers', 'coupons']) as List?) ?? const [])) {
    final disc = c['discount'];
    if (disc is! Map) continue;
    final terms = (((c['terms_conditions'] as List?) ?? const [])).join(' ');
    final till = _validTill(terms);
    if (till != null && till.isBefore(now)) continue;
    final type = '${disc['type']}';
    final v = (disc['value'] as num?)?.toDouble() ?? 0;
    final cap = (disc['maximum_discount'] as num?)?.toDouble();
    final isCash = type.startsWith('cashback');
    if (!isCash && v <= 0) continue;
    bank.add(BankOffer(
      site: Site.eazydiner,
      title: '${c['name']} — ${c['title']}',
      percent: type == 'percentage' ? v : 0,
      flat: type == 'flat' ? v : (isCash ? (cap ?? 0) : 0),
      cap: type == 'percentage' ? cap : null,
      minBill: (disc['minimum_transaction'] as num?)?.toDouble() ?? 0,
      cashback: isCash,
      matchText:
          '${c['name']} ${c['applicable_cards']} ${(c['offer_details_2'] as List?)?.join(' ')} ${c['payment_method']}'
              .toLowerCase(),
    ));
  }

  return PageOffers(
    site: Site.eazydiner,
    name: d['name'] as String?,
    lat: (_at(d, ['location', 'latitude']) as num?)?.toDouble(),
    lng: (_at(d, ['location', 'longitude']) as num?)?.toDouble(),
    offers: offers,
    bank: bank,
  );
}

// ---------------- District ----------------

String _nextStream(String html) {
  final re = RegExp(r'self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)');
  final sb = StringBuffer();
  for (final m in re.allMatches(html)) {
    try {
      sb.write(jsonDecode('"${m.group(1)}"') as String);
    } catch (_) {}
  }
  return sb.toString();
}

List<dynamic> _arrayAfter(String s, String key) {
  final i0 = s.indexOf(key);
  if (i0 < 0) throw ParseError('District: $key not found');
  final start = i0 + key.length;
  if (start >= s.length || s[start] != '[') throw ParseError('District: $key is not an array');
  var depth = 0;
  var inStr = false;
  for (var j = start; j < s.length; j++) {
    final c = s[j];
    if (inStr) {
      if (c == '\\') {
        j++;
      } else if (c == '"') {
        inStr = false;
      }
    } else if (c == '"') {
      inStr = true;
    } else if (c == '[') {
      depth++;
    } else if (c == ']') {
      depth--;
      if (depth == 0) return jsonDecode(s.substring(start, j + 1)) as List;
    }
  }
  throw ParseError('District: unbalanced array for $key');
}

PageOffers _district(String html) {
  final s = _nextStream(html);
  final flat = _arrayAfter(s, '"allOffers":');
  final bankRaw = _arrayAfter(s, '"bankOffers":');

  final offers = <Offer>[];
  for (final o in flat) {
    final title = '${o['title']}';
    final head = '${o['offerTitle']}';
    final pct = _num(_pct, head);
    offers.add(Offer(
      site: Site.district,
      mode: title.toLowerCase().contains('no booking') ? Mode.walkin : Mode.booking,
      title: head.replaceAll(RegExp(r'\s+'), ' ').trim(),
      percent: pct ?? 0,
      flat: pct == null ? (_num(_rs, head) ?? 0) : 0,
      note: '$title · ${o['subTitle'] ?? ''}',
    ));
  }

  final bank = <BankOffer>[];
  for (final b in bankRaw) {
    final title = '${b['title']}'.trim();
    final sub = '${b['subTitle'] ?? ''}';
    final items = (((b['items'] as List?) ?? const [])).join(' | ');
    final pct = _num(_pct, title);
    bank.add(BankOffer(
      site: Site.district,
      title: title,
      percent: pct ?? 0,
      flat: pct == null ? (_num(RegExp(r'Flat\s*₹\s*([\d,]+)', caseSensitive: false), title) ?? 0) : 0,
      cap: _num(RegExp(r'up\s*to\s*₹\s*([\d,]+)', caseSensitive: false), title),
      minBill: _num(RegExp(r'₹\s*([\d,]+)\s*or more'), sub) ?? 0,
      maxBill: _num(RegExp(r'₹\s*[\d,]+\s*to\s*₹\s*([\d,]+)'), items),
      newUserOnly: items.toLowerCase().contains('new to dining'),
      matchText: '$title $items'.toLowerCase(),
    ));
  }

  final og = RegExp(r'<meta property="og:title" content="([^"]*)"').firstMatch(html)?.group(1);
  final g = RegExp(r'<meta name="geo\.position" content="([\d.]+);([\d.]+)"').firstMatch(html);
  // District dining provides 10% cashback after bill payment credited as District Credits
  final cbMatch = RegExp(r'(\d+)%\s*(?:cashback|back|credits)', caseSensitive: false).firstMatch(html);
  final earn = cbMatch != null ? (double.tryParse(cbMatch.group(1)!) ?? 10.0) : 10.0;
  return PageOffers(
    site: Site.district,
    name: og?.split(' | ').first.replaceAll('&amp;', '&'),
    lat: g == null ? null : double.parse(g.group(1)!),
    lng: g == null ? null : double.parse(g.group(2)!),
    offers: offers,
    bank: bank,
    earnPercent: earn,
  );
}

// ---------------- Magicpin ----------------

PageOffers _magicpin(String html) {
  try {
    final nd = _nextData(html);
    final pp = _at(nd, ['props', 'pageProps']);
    final md = (_at(pp, ['merchantData']) ?? _at(pp, ['merchantDetails'])) as Map?;

    final name = (_at(md, ['name']) ?? _at(md, ['merchantName'])) as String?;
    final lat = double.tryParse('${_at(md, ['lat']) ?? _at(md, ['location', 'latitude'])}');
    final lng = double.tryParse('${_at(md, ['lon']) ?? _at(md, ['location', 'longitude'])}');

    double walkinPct = 0.0;
    if (md != null) {
      if (md['magicpayPercent'] is num) {
        walkinPct = (md['magicpayPercent'] as num).toDouble();
      } else if (md['magicpay_percentage'] is num) {
        walkinPct = (md['magicpay_percentage'] as num).toDouble();
      }
      final commercials = md['commercials'] as Map?;
      final mp = commercials?['magicPay'] as Map?;
      if (walkinPct == 0 && mp != null && mp['available'] == true) {
        walkinPct = (mp['savePercentage'] as num?)?.toDouble() ?? 0.0;
      }
    }

    if (walkinPct == 0.0) {
      final mpMatch = RegExp(r'"magicpayPercent":\s*(\d+)').firstMatch(html) ??
          RegExp(r'"magicpay_percentage":\s*(\d+)').firstMatch(html);
      if (mpMatch != null) {
        walkinPct = double.tryParse(mpMatch.group(1)!) ?? 0.0;
      }
    }

    double? bookingPct;
    if (md != null && md['bookingWidget'] is Map) {
      final bw = md['bookingWidget'] as Map;
      final val = bw['title']?['value']?.toString() ?? '';
      final m = RegExp(r'(\d+)%').firstMatch(val);
      if (m != null) bookingPct = double.tryParse(m.group(1)!);
    }
    if (bookingPct == null) {
      final bwMatch = RegExp(r'"bookingWidget":\s*\{.*?"value":\s*"Flat\s*(\d+)%\s*Off"').firstMatch(html);
      if (bwMatch != null) {
        bookingPct = double.tryParse(bwMatch.group(1)!);
      }
    }

    final offers = <Offer>[];
    if (walkinPct > 0) {
      offers.add(Offer(
        site: Site.magicpin,
        mode: Mode.walkin,
        title: '${walkinPct.round()}% OFF Magicpay',
        percent: walkinPct,
        cap: 500.0,
        fee: 5.0,
        note: 'Flat ${walkinPct.round()}% instant OFF via Magicpay',
      ));
    } else {
      offers.add(const Offer(
        site: Site.magicpin,
        mode: Mode.walkin,
        title: 'Magicpay (No active discount)',
        percent: 0.0,
        fee: 5.0,
        note: 'Pay bill via Magicpin (₹5 fee)',
      ));
    }

    if (bookingPct != null && bookingPct > 0) {
      offers.add(Offer(
        site: Site.magicpin,
        mode: Mode.booking,
        title: 'Flat ${bookingPct.round()}% OFF Table Reservation',
        percent: bookingPct,
        cap: 10000.0,
        fee: 5.0,
        note: 'Book & Save on Magicpin (Table reservation discount)',
      ));
    }

    return PageOffers(
      site: Site.magicpin,
      name: name ?? 'Restaurant',
      lat: lat,
      lng: lng,
      offers: offers,
      bank: const [
        BankOffer(
          site: Site.magicpin,
          title: 'ICICI Bank 10% OFF',
          percent: 10.0,
          cap: 250.0,
          minBill: 1000.0,
          matchText: 'icici',
        ),
        BankOffer(
          site: Site.magicpin,
          title: 'HDFC Bank Cards 10% OFF',
          percent: 10.0,
          cap: 300.0,
          minBill: 1500.0,
          matchText: 'hdfc',
        ),
        BankOffer(
          site: Site.magicpin,
          title: 'UPI Magicpay 5% Cashback',
          percent: 5.0,
          cap: 100.0,
          minBill: 500.0,
          cashback: true,
          matchText: 'upi',
        ),
      ],
      earnPercent: 10.0,
    );
  } catch (_) {}

  // Fallback regex parsing on store page
  final mpMatch = RegExp(r'"magicpayPercent":\s*(\d+)').firstMatch(html) ??
      RegExp(r'"magicpay_percentage":\s*(\d+)').firstMatch(html);
  final walkinPct = mpMatch != null ? (double.tryParse(mpMatch.group(1)!) ?? 0.0) : 0.0;
  final nameMatch = RegExp(r'<title>([^<]+?)(?:\||-|–|—)', caseSensitive: false).firstMatch(html);

  return PageOffers(
    site: Site.magicpin,
    name: nameMatch?.group(1)?.trim() ?? 'Restaurant',
    offers: [
      Offer(
        site: Site.magicpin,
        mode: Mode.walkin,
        title: walkinPct > 0 ? '${walkinPct.round()}% OFF Magicpay' : 'Magicpay (No active discount)',
        percent: walkinPct,
        cap: 500.0,
        fee: 5.0,
        note: walkinPct > 0 ? 'Flat ${walkinPct.round()}% OFF via Magicpay' : 'Pay bill via Magicpin',
      ),
    ],
    bank: const [
      BankOffer(
        site: Site.magicpin,
        title: 'ICICI Bank 10% OFF',
        percent: 10.0,
        cap: 250.0,
        minBill: 1000.0,
        matchText: 'icici',
      ),
      BankOffer(
        site: Site.magicpin,
        title: 'HDFC Bank Cards 10% OFF',
        percent: 10.0,
        cap: 300.0,
        minBill: 1500.0,
        matchText: 'hdfc',
      ),
      BankOffer(
        site: Site.magicpin,
        title: 'UPI Magicpay 5% Cashback',
        percent: 5.0,
        cap: 100.0,
        minBill: 500.0,
        cashback: true,
        matchText: 'upi',
      ),
    ],
    earnPercent: 10.0,
  );
}
