import 'dart:convert';
import 'fee_config.dart';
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
    Site.swiggy => _swiggy(html, t),
    Site.eazydiner => _eazy(html, t),
    Site.district => _district(html, t),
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

Set<BookingSlot> _slotsFromText(String text) {
  final l = text.toLowerCase();
  final isBreakfast = RegExp(r'\b(breakfast|brunch|morning|[789]\s*am|10\s*am|11\s*am)\b').hasMatch(l);
  final isLunch = RegExp(r'\b(lunch|afternoon|midday|12\s*(?:pm|:00)?\s*[-–to]+\s*[345]\s*pm)\b').hasMatch(l);
  final isDinner = RegExp(r'\b(dinner|evening|night|[678]\s*(?:pm|:00)?\s*[-–to]+\s*(?:10|11|12)\s*pm)\b').hasMatch(l);
  final out = <BookingSlot>{};
  if (isBreakfast) out.add(BookingSlot.breakfast);
  if (isLunch) out.add(BookingSlot.lunch);
  if (isDinner) out.add(BookingSlot.dinner);
  return out.isEmpty ? const {BookingSlot.all} : out;
}

String? _extractCouponCode(dynamic obj, [String? fallbackText]) {
  if (obj is Map) {
    for (final k in const ['coupon_code', 'couponCode', 'promoCode', 'promo_code', 'code']) {
      final raw = obj[k]?.toString().trim() ?? '';
      if (raw.length >= 4 && raw.length <= 18 && RegExp(r'^[A-Z0-9_-]+$').hasMatch(raw)) {
        return raw;
      }
    }
  }
  final txt = fallbackText ?? '';
  if (txt.isEmpty) return null;
  final m = RegExp(
    r'(?:use\s+)?(?:code|coupon|promo)\s*[:\-]?\s*\b([A-Z0-9]{4,16})\b',
  ).firstMatch(txt);
  if (m != null) return m.group(1);
  return null;
}

dynamic _pickSwiggyDay(List? dayWise, DateTime targetDate) {
  if (dayWise == null || dayWise.isEmpty) return null;
  if (dayWise.length == 1) return dayWise.first;
  const dayNames = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
  final targetDow = dayNames[targetDate.weekday - 1];
  final targetIso =
      '${targetDate.year.toString().padLeft(4, '0')}-${targetDate.month.toString().padLeft(2, '0')}-${targetDate.day.toString().padLeft(2, '0')}';
  final targetDayNum = '${targetDate.day}';
  final today = DateTime.now();
  final dayDiff = DateTime(targetDate.year, targetDate.month, targetDate.day)
      .difference(DateTime(today.year, today.month, today.day))
      .inDays;

  for (final item in dayWise) {
    if (item is! Map) continue;
    final meta = '${item['date'] ?? ''} ${item['day'] ?? ''} ${item['title'] ?? ''} ${item['tabInfo'] ?? ''}'
        .toLowerCase();
    if (meta.contains(targetIso) ||
        (dayDiff == 0 && meta.contains('today')) ||
        (dayDiff == 1 && meta.contains('tomorrow')) ||
        RegExp(r'\b' + targetDow + r'\w*\b').hasMatch(meta) &&
            (meta.contains(targetDayNum) || dayDiff >= 0 && dayDiff <= 6)) {
      return item;
    }
  }
  if (dayDiff >= 0 && dayDiff < dayWise.length) return dayWise[dayDiff];
  return dayWise.first;
}

PageOffers _swiggy(String html, DateTime targetDate) {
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
  final dayList = _at(deal, ['dayWiseOfferInfo']) as List?;
  final day = _pickSwiggyDay(dayList, targetDate);

  final offers = <Offer>[];
  for (final tab in ((_at(day, ['tabsOfferInfo', 'offersTab']) as List?) ?? const [])) {
    final tabId = '${_at(tab, ['tabInfo', 'id']) ?? ''}'.toUpperCase();
    final tabTitle = '${_at(tab, ['tabInfo', 'title']) ?? ''}'.toLowerCase();
    final Mode mode;
    if (tabId.contains('PREBOOK') || tabId.contains('PRE_BOOK') || tabTitle.contains('pre-book') || tabTitle.contains('prebook')) {
      mode = Mode.booking;
    } else if (tabId.contains('WALK') || tabId.contains('PAY_BILL') || tabTitle.contains('walk-in') || tabTitle.contains('walkin')) {
      mode = Mode.walkin;
    } else {
      continue;
    }
    for (final o in ((_at(tab, ['tabOffers', 'offers']) as List?) ?? const [])) {
      if (_at(o, ['isAvailable']) == false) continue;
      final title = '${o['title']}';
      final desc = '${o['description'] ?? ''}';
      final callouts =
          (((o['offerCallout'] as List?) ?? const []).map((e) => '${e['logo']}')).join(' ');
      final pct = _num(_pct, title);
      final parsedFee = _num(RegExp(r'(?:booking fee|cover charge):\s*₹\s*([\d,]+)', caseSensitive: false), desc) ?? 0;
      final feePerGuest = parsedFee > 0 &&
          RegExp(r'(?:per\s*(?:guest|person|diner|seat)|/\s*(?:guest|person))', caseSensitive: false).hasMatch(desc);
      offers.add(Offer(
        site: Site.swiggy,
        mode: mode,
        title: title,
        percent: pct ?? 0,
        flat: pct == null ? (_num(_rs, title) ?? 0) : 0,
        fee: parsedFee,
        feeAdjustedAgainstBill: mode == Mode.booking && parsedFee > 0,
        feePerGuest: mode == Mode.booking && feePerGuest,
        needsOne: callouts.contains('OneExclusive'),
        days: _days(desc),
        slots: mode == Mode.booking ? _slotsFromText('$title $desc') : const {BookingSlot.all},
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
    final combinedText = '$title $desc $tnc';
    bank.add(BankOffer(
      site: Site.swiggy,
      title: desc.trim().isNotEmpty ? '$title ($desc)' : title,
      percent: pct ?? 0,
      flat: pct == null ? (_num(_rs, title) ?? 0) : 0,
      cap: _num(RegExp(r'maximum\s*(?:discount|cashback)\s*(?:of|up\s*to)?\s*₹\s*([\d,]+)', caseSensitive: false), '$title $desc $tnc') ??
          _num(RegExp(r'up\s*to\s*₹\s*([\d,]+)', caseSensitive: false), combinedText),
      minBill: _num(RegExp(r'₹\s*([\d,]+)\s*or more'), sub) ??
          _num(RegExp(r'minimum\s*(?:bill|order|transaction)(?:\s*value)?\s*(?:of)?\s*₹\s*([\d,]+)', caseSensitive: false), combinedText) ??
          0,
      cashback: title.toLowerCase().contains('cashback') || desc.toLowerCase().contains('cashback'),
      newUserOnly: RegExp(r'new to|first-ever', caseSensitive: false).hasMatch(tnc),
      matchText: combinedText.toLowerCase(),
      couponCode: _extractCouponCode(o, combinedText),
      kind: BankOffer.inferPaymentKind(combinedText),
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

  var primeEligible = d['is_prime'] == true;

  void addFlat(dynamic o, Mode mode, String label) {
    final disc = _at(o, ['discount']);
    if (disc is! Map) return;
    final type = '${disc['type']}';
    final v = (disc['value'] as num?)?.toDouble() ?? 0;
    if (v <= 0 || (type != 'percentage' && type != 'flat')) return;
    final isPrimeOffer = o is Map && o['offer_type'] == 'prime';
    if (isPrimeOffer) primeEligible = true;
    final timing = o is Map
        ? '${o['time_slot'] ?? o['timings'] ?? o['valid_timings'] ?? o['subtitle'] ?? ''}'
        : '';
    offers.add(Offer(
      site: Site.eazydiner,
      mode: mode,
      title: type == 'percentage' ? '$label: flat ${v.round()}% off' : '$label: flat ₹${v.round()} off',
      percent: type == 'percentage' ? v : 0,
      flat: type == 'flat' ? v : 0,
      cap: (disc['maximum_discount'] as num?)?.toDouble(),
      minBill: (disc['minimum_transaction'] as num?)?.toDouble() ?? 0,
      fee: FeeConfig.defaultFee(Site.eazydiner, mode),
      slots: mode == Mode.booking ? _slotsFromText(timing) : const {BookingSlot.all},
      primeEligible: isPrimeOffer,
    ));
  }

  addFlat(_at(off, ['best_walkin']), Mode.walkin, 'Walk-in');
  if (offers.every((o) => o.mode != Mode.walkin) && d['accepts_eazypay'] == true) {
    offers.add(Offer(
      site: Site.eazydiner,
      mode: Mode.walkin,
      title: 'PayEazy Standard Bill Pay',
      percent: 0,
      fee: FeeConfig.eazyDinerWalkinFee,
      primeEligible: d['is_prime'] == true,
      note: 'No instant restaurant discount on Walk-in bill payment',
    ));
  }
  final deals = _at(off, ['best_deals']);
  if (deals is Map) addFlat(deals, Mode.booking, 'Booking');
  if (deals is List) {
    for (final x in deals) {
      addFlat(x, Mode.booking, 'Booking');
    }
  }
  if (offers.every((o) => o.mode != Mode.booking) && d['bookable'] == true) {
    offers.add(Offer(
      site: Site.eazydiner,
      mode: Mode.booking,
      title: 'Book Table on EazyDiner',
      percent: 0,
      fee: 0,
      primeEligible: primeEligible,
      note: 'Table reservation on EazyDiner (₹0 booking fee)',
    ));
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
    final methods = c['payment_method'] is List
        ? (c['payment_method'] as List).map((e) => '$e').toList()
        : (c['payment_method'] != null ? ['${c['payment_method']}'] : const <String>[]);
    final matchStr =
        '${c['name']} ${c['applicable_cards']} ${c['coupon_code'] ?? ''} ${(c['offer_details_2'] as List?)?.join(' ')}'
            .toLowerCase();
    bank.add(BankOffer(
      site: Site.eazydiner,
      title: '${c['name']} — ${c['title']}',
      percent: type == 'percentage' ? v : 0,
      flat: type == 'flat' ? v : (isCash ? (cap ?? 0) : 0),
      cap: type == 'percentage' ? cap : null,
      minBill: (disc['minimum_transaction'] as num?)?.toDouble() ?? 0,
      cashback: isCash,
      matchText: matchStr,
      couponCode: _extractCouponCode(c, '${c['title']} $terms'),
      kind: BankOffer.inferPaymentKind('${c['name']} ${c['title']} ${c['applicable_cards'] ?? ''}', methods: methods),
    ));
  }

  return PageOffers(
    site: Site.eazydiner,
    name: d['name'] as String?,
    lat: (_at(d, ['location', 'latitude']) as num?)?.toDouble(),
    lng: (_at(d, ['location', 'longitude']) as num?)?.toDouble(),
    offers: offers,
    bank: bank,
    primeEligible: primeEligible,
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

PageOffers _district(String html, DateTime targetDate) {
  final s = _nextStream(html);
  final flat = _arrayAfter(s, '"allOffers":');
  final bankRaw = _arrayAfter(s, '"bankOffers":');

  final today = DateTime.now();
  final diffDays = DateTime(targetDate.year, targetDate.month, targetDate.day)
      .difference(DateTime(today.year, today.month, today.day))
      .inDays;

  final hasNonTodayBooking = flat.any((o) {
    final t = '${o['title'] ?? ''} ${o['subTitle'] ?? ''}'.toLowerCase();
    final isW = t.contains('no booking') ||
        t.contains('valid all day') ||
        t.contains('walk-in') ||
        t.contains('walkin') ||
        t.contains('pay bill');
    return !isW && (!t.contains('today') || t.contains('tomorrow'));
  });

  final offers = <Offer>[];
  for (final o in flat) {
    final title = '${o['title'] ?? ''}';
    final subTitle = '${o['subTitle'] ?? ''}';
    final ctx = '$title $subTitle'.toLowerCase();
    final head = '${o['offerTitle'] ?? ''}';
    final pct = _num(_pct, head);
    final isWalkin = ctx.contains('no booking') ||
        ctx.contains('valid all day') ||
        ctx.contains('walk-in') ||
        ctx.contains('walkin') ||
        ctx.contains('pay bill');
    if (!isWalkin) {
      final isTodayOnly = ctx.contains('today') && !ctx.contains('tomorrow');
      final isTomorrowOnly = ctx.contains('tomorrow') && !ctx.contains('today');
      if (isTomorrowOnly && diffDays == 0) continue;
      if (isTodayOnly && diffDays > 0 && hasNonTodayBooking) continue;
    }
    final parsedFee = isWalkin
        ? FeeConfig.districtWalkinFee
        : (_num(RegExp(r'cover(?:\s*charge)?\s*(?:of|:)?\s*₹\s*([\d,]+)', caseSensitive: false), '$title $subTitle') ?? 0.0);
    final distFeePerGuest = !isWalkin &&
        parsedFee > 0 &&
        RegExp(r'(?:per\s*(?:guest|person|diner|seat)|/\s*(?:guest|person))', caseSensitive: false)
            .hasMatch('$title $subTitle');
    offers.add(Offer(
      site: Site.district,
      mode: isWalkin ? Mode.walkin : Mode.booking,
      title: head.replaceAll(RegExp(r'\s+'), ' ').trim(),
      percent: pct ?? 0,
      flat: pct == null ? (_num(_rs, head) ?? 0) : 0,
      fee: parsedFee,
      feeAdjustedAgainstBill: !isWalkin && parsedFee > 0,
      feePerGuest: distFeePerGuest,
      slots: isWalkin ? const {BookingSlot.all} : _slotsFromText('$head $title $subTitle'),
      note: '$title · $subTitle',
    ));
  }
  if (offers.every((o) => o.mode != Mode.walkin) && s.contains('"payNow"')) {
    offers.add(Offer(
      site: Site.district,
      mode: Mode.walkin,
      title: 'District Pay Bill (0% instant off)',
      percent: 0,
      fee: FeeConfig.defaultWalkinFee(Site.district),
      note: 'Pay bill via District (Earn District Credits & bank offers)',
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
      couponCode: _extractCouponCode(b, '$title $sub $items'),
      kind: BankOffer.inferPaymentKind('$title $items'),
    ));
  }

  final og = RegExp(r'<meta property="og:title" content="([^"]*)"').firstMatch(html)?.group(1);
  final g = RegExp(r'<meta name="geo\.position" content="([\d.]+);([\d.]+)"').firstMatch(html);
  // Only apply District cashback % when explicitly stated for District Credits / DineCoins.
  final cbMatch = RegExp(
    r'(\d+(?:\.\d+)?)%\s*(?:cashback\s*(?:as|in)?\s*(?:district\s*credits|dinecoins)|back\s*(?:as|in)\s*district\s*credits|district\s*credits)',
    caseSensitive: false,
  ).firstMatch(html);
  final earn = cbMatch != null ? (double.tryParse(cbMatch.group(1)!) ?? 0.0) : 0.0;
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
    bool magicPayAvailable = false;
    if (md != null) {
      if (md['magicpayPercent'] is num) {
        walkinPct = (md['magicpayPercent'] as num).toDouble();
      } else if (md['magicpay_percentage'] is num) {
        walkinPct = (md['magicpay_percentage'] as num).toDouble();
      }
      final commercials = md['commercials'] as Map?;
      final mp = commercials?['magicPay'] as Map?;
      magicPayAvailable = mp != null && mp['available'] == true;
      if (walkinPct == 0 && magicPayAvailable) {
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
        fee: FeeConfig.magicpinWalkinFee,
        note: 'Flat ${walkinPct.round()}% instant OFF via Magicpay',
      ));
    } else if (magicPayAvailable) {
      offers.add(const Offer(
        site: Site.magicpin,
        mode: Mode.walkin,
        title: 'Magicpay (Standard Bill Pay)',
        percent: 0.0,
        fee: FeeConfig.magicpinWalkinFee,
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
        fee: 0.0,
        note: 'Book & Save on Magicpin (₹0 booking fee)',
      ));
    }

    final parsedMpBank = <BankOffer>[];
    for (final p in ((_at(md, ['paymentOffers']) as List?) ?? const [])) {
      if (p is! Map) continue;
      final t = '${p['title'] ?? p['offerText'] ?? p['description'] ?? ''}'.trim();
      if (t.isEmpty) continue;
      final pct = _num(_pct, t) ?? 0.0;
      final flat = pct == 0 ? (_num(_rs, t) ?? 0.0) : 0.0;
      if (pct <= 0 && flat <= 0) continue;
      parsedMpBank.add(BankOffer(
        site: Site.magicpin,
        title: t,
        percent: pct,
        flat: flat,
        cap: _num(RegExp(r'up\s*to\s*₹\s*([\d,]+)', caseSensitive: false), t),
        minBill: _num(RegExp(r'min(?:imum)?(?:\s*bill)?\s*₹\s*([\d,]+)', caseSensitive: false), t) ?? 0.0,
        cashback: t.toLowerCase().contains('cashback'),
        matchText: t.toLowerCase(),
        couponCode: _extractCouponCode(p, t),
        kind: BankOffer.inferPaymentKind(t),
      ));
    }

    return PageOffers(
      site: Site.magicpin,
      name: name ?? 'Restaurant',
      lat: lat,
      lng: lng,
      offers: offers,
      bank: parsedMpBank,
      earnPercent: 0.0,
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
      if (walkinPct > 0)
        Offer(
          site: Site.magicpin,
          mode: Mode.walkin,
          title: '${walkinPct.round()}% OFF Magicpay',
          percent: walkinPct,
          fee: FeeConfig.magicpinWalkinFee,
          note: 'Flat ${walkinPct.round()}% OFF via Magicpay',
        ),
    ],
    bank: const [],
    earnPercent: 0.0,
  );
}
