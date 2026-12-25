import 'package:flutter/foundation.dart';

/// Debug-only logger so critical failures are visible during development
/// without emitting noise in production release builds.
void appLog(String tag, String message, [Object? error]) {
  if (!kDebugMode) return;
  if (error != null) {
    debugPrint('[$tag] $message: $error');
  } else {
    debugPrint('[$tag] $message');
  }
}
