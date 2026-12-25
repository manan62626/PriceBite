import 'dart:convert';
import 'package:http/http.dart' as http;
import 'extractors.dart';
import 'http_client.dart';
import 'linking.dart';
import 'models.dart';

class FetchError implements Exception {
  final String msg;
  FetchError(this.msg);
  @override
  String toString() => msg;
}

class OfferRepo {
  static const _headers = {
    'User-Agent': 'Mozilla/5.0 (Linux; Android 14) Chrome/120 Mobile Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'en-IN,en;q=0.9',
  };

  static const Duration cacheTtl = Duration(minutes: 10);

  final http.Client? _customClient;
  OfferRepo([http.Client? client]) : _customClient = client;

  http.Client get _client => _customClient ?? AppHttpClient.instance;
  final _cache = LruMap<String, ({DateTime at, PageOffers page})>(maxEntries: 150);

  String _cacheKey(PlatformLink l, DateTime t) {
    final dateKey = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    return '${l.fetchUrl}|$dateKey';
  }

  /// Returns when [l] was last cached for [now]'s calendar day if still within [cacheTtl].
  DateTime? lastCachedAt(PlatformLink l, {DateTime? now, DateTime? clockNow}) {
    final hit = _cache[_cacheKey(l, now ?? DateTime.now())];
    if (hit == null) return null;
    if ((clockNow ?? DateTime.now()).difference(hit.at) >= cacheTtl) return null;
    return hit.at;
  }

  Future<String> html(String url) async {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw FetchError('Unsupported non-HTTP URL: $url');
    }
    final r = await _client
        .get(Uri.parse(url), headers: _headers)
        .timeout(const Duration(seconds: 25));
    if (r.statusCode != 200) throw FetchError('HTTP ${r.statusCode} for $url');
    final body = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (body.length < 20000) {
      throw FetchError('Got only ${body.length} bytes from $url (probably blocked)');
    }
    return body;
  }

  Future<({PageOffers page, DateTime fetchedAt, bool fromCache})> loadWithMeta(
    PlatformLink l, {
    bool force = false,
    DateTime? now,
  }) async {
    final t = now ?? DateTime.now();
    final cacheKey = _cacheKey(l, t);
    final hit = _cache[cacheKey];
    if (!force && hit != null && DateTime.now().difference(hit.at) < cacheTtl) {
      return (page: hit.page, fetchedAt: hit.at, fromCache: true);
    }
    final page = parseOffers(l.site, await html(l.fetchUrl), now: t);
    final fetchedAt = DateTime.now();
    _cache[cacheKey] = (at: fetchedAt, page: page);
    return (page: page, fetchedAt: fetchedAt, fromCache: false);
  }

  Future<PageOffers> load(PlatformLink l, {bool force = false, DateTime? now}) async =>
      (await loadWithMeta(l, force: force, now: now)).page;
}
