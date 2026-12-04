import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Local diagnostics. Callers must pass only operational context, never user data.
class SyncDebugLog extends ChangeNotifier {
  SyncDebugLog._();
  static final instance = SyncDebugLog._();
  static const enabledKey = 'sync_debug_log_enabled';
  static const _entriesKey = 'sync_debug_log_entries';
  static const maxEntries = 300;
  static const _maxEntryLength = 10000;
  static const _maxHistoryLength = 500000;

  static final _sensitiveKey = RegExp(
    r'(?:access[_-]?token|refresh[_-]?token|token|authorization|password|passwd|secret|cookie|credential|api[_-]?key)',
    caseSensitive: false,
  );
  static final _sensitiveHeader = RegExp(
    r'(^|\n)([ \t]*(?:set-cookie|cookie|authorization):)[^\r\n]*',
    caseSensitive: false,
  );
  static final _urlCredentials = RegExp(r'(https?://)[^\s/@]+@');
  static final _bearer = RegExp(r'\bBearer\s+[^\s,;]+', caseSensitive: false);
  static final _sensitiveAssignment = RegExp(
    r'''(["']?(?:access[_-]?token|refresh[_-]?token|token|authorization|password|passwd|secret|cookie|credential|api[_-]?key)["']?\s*[:=]\s*)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,"';&}]+)''',
    caseSensitive: false,
  );
  static final _urlSecret = RegExp(
    r'([?&](?:access_token|refresh_token|token|key|api_key|password|secret)=)[^&#\s]+',
    caseSensitive: false,
  );

  Future<void> _writes = Future<void>.value();

  List<String> entries(SharedPreferences prefs) =>
      prefs.getStringList(_entriesKey) ?? const [];

  Future<void> record(String message) => _append(message);

  /// Records an exception and stack with a short operation label and safe context.
  /// Sensitive context fields and common secret formats are redacted before storage.
  Future<void> recordError({
    required String area,
    required String action,
    required Object error,
    required StackTrace stackTrace,
    Map<String, Object?> context = const {},
  }) {
    final safeContext = <String, Object?>{};
    for (final entry in context.entries) {
      if (!_sensitiveKey.hasMatch(entry.key)) {
        safeContext[entry.key] = _sanitize(entry.value.toString());
      }
    }
    final details = StringBuffer()
      ..writeln('ERROR [$area] $action')
      ..writeln('Exception: ${_sanitize('${error.runtimeType}: $error')}');
    if (safeContext.isNotEmpty) {
      details.writeln(
        'Context: ${safeContext.entries.map((e) => '${e.key}=${e.value}').join(', ')}',
      );
    }
    details.write('Stack trace:\n${_sanitize(stackTrace.toString())}');
    return _append(details.toString());
  }

  String _sanitize(String value) => value
      .replaceAllMapped(
        _sensitiveHeader,
        (match) => '${match[1]}${match[2]} [REDACTED]',
      )
      .replaceAllMapped(_urlCredentials, (match) => '${match[1]}[REDACTED]@')
      .replaceAll(_bearer, 'Bearer [REDACTED]')
      .replaceAllMapped(
        _sensitiveAssignment,
        (match) => '${match[1]}[REDACTED]',
      )
      .replaceAllMapped(_urlSecret, (match) => '${match[1]}[REDACTED]');

  Future<void> _append(String message) => _write((prefs) async {
    if (prefs.getBool(enabledKey) != true) return false;
    final history = [...entries(prefs)];
    final timestamp = DateTime.now().toIso8601String().substring(0, 19);
    final content = _sanitize(message);
    final clipped = content.length <= _maxEntryLength
        ? content
        : '${content.substring(0, _maxEntryLength)}\n[entry truncated]';
    history.add('$timestamp  $clipped');
    while (history.length > maxEntries ||
        history.fold<int>(0, (total, entry) => total + entry.length) >
            _maxHistoryLength) {
      history.removeAt(0);
    }
    return prefs.setStringList(_entriesKey, history);
  });

  Future<void> clear() => _write((prefs) => prefs.remove(_entriesKey));

  Future<void> _write(Future<bool> Function(SharedPreferences) operation) {
    _writes = _writes.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (await operation(prefs)) notifyListeners();
      } catch (error) {
        debugPrint(
          '[app-debug] Failed to save diagnostics (${error.runtimeType})',
        );
      }
    });
    return _writes;
  }
}
