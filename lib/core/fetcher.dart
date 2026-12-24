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

  final http.Client? _customClient;
  OfferRepo([http.Client? client]) : _customClient = client;

  http.Client get _client => _customClient ?? AppHttpClient.instance;
  final _cache = LruMap<String, ({DateTime at, PageOffers page})>(maxEntries: 150);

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

  Future<PageOffers> load(PlatformLink l, {bool force = false, DateTime? now}) async {
    final t = now ?? DateTime.now();
    final dateKey = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    final cacheKey = '${l.fetchUrl}|$dateKey';
    final hit = _cache[cacheKey];
    if (!force && hit != null && DateTime.now().difference(hit.at) < const Duration(minutes: 10)) {
      return hit.page;
    }
    final page = parseOffers(l.site, await html(l.fetchUrl), now: t);
    _cache[cacheKey] = (at: DateTime.now(), page: page);
    return page;
  }
}
