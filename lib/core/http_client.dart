import 'dart:collection';
import 'package:http/http.dart' as http;

/// Shared reusable HTTP client for connection pooling and reduced socket overhead.
class AppHttpClient {
  AppHttpClient._();

  static http.Client _client = http.Client();

  static http.Client get instance => _client;

  /// Allows replacing the client cleanly in unit tests.
  static void setClientForTest(http.Client client) {
    _client = client;
  }

  static void reset() {
    _client.close();
    _client = http.Client();
  }
}

/// Fixed-capacity least-recently-used in-memory map to bound static cache growth.
class LruMap<K, V> {
  final int maxEntries;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  LruMap({this.maxEntries = 150}) : assert(maxEntries > 0);

  bool containsKey(K key) => _map.containsKey(key);

  V? operator [](K key) {
    if (!_map.containsKey(key)) return null;
    final val = _map.remove(key) as V;
    _map[key] = val;
    return val;
  }

  void operator []=(K key, V value) {
    if (_map.containsKey(key)) {
      _map.remove(key);
    } else if (_map.length >= maxEntries) {
      _map.remove(_map.keys.first);
    }
    _map[key] = value;
  }

  V? remove(K key) => _map.remove(key);

  void clear() => _map.clear();

  int get length => _map.length;
}
