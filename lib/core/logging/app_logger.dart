import 'dart:developer' as developer;

enum LogLevel { info, warn, error }

class LogEntry {
  final DateTime timestamp;
  final LogLevel level;
  final String module;
  final String message;
  final String? reason;

  const LogEntry({
    required this.timestamp,
    required this.level,
    required this.module,
    required this.message,
    this.reason,
  });

  String formatLine() {
    final ts = timestamp.toIso8601String().substring(11, 19);
    final lvl = level.name.toUpperCase().padRight(5);
    final why = reason != null ? ' | Reason: $reason' : '';
    return '[$ts] $lvl [$module] $message$why';
  }
}

/// 100% on-device structured logger for debugging and surfacing explicit error reasons.
class AppLogger {
  static const int _maxEntries = 200;
  static final List<LogEntry> _entries = [];

  static List<LogEntry> get entries => List.unmodifiable(_entries.reversed);

  static void info(String module, String message) {
    _add(LogLevel.info, module, message);
  }

  static void warn(String module, String message, {String? reason}) {
    _add(LogLevel.warn, module, message, reason: reason);
  }

  static void error(String module, String message, {Object? error, StackTrace? stackTrace}) {
    final reasonText = error?.toString();
    _add(LogLevel.error, module, message, reason: reasonText);
    developer.log(message, name: module, error: error, stackTrace: stackTrace);
  }

  static void unhandledError(String module, String message,
      {required Object error}) {
    AppLogger.error(module, message, error: error.runtimeType);
  }

  static void _add(LogLevel level, String module, String message, {String? reason}) {
    if (_entries.length >= _maxEntries) {
      _entries.removeAt(0);
    }
    _entries.add(LogEntry(
      timestamp: DateTime.now(),
      level: level,
      module: module,
      message: message,
      reason: reason,
    ));
  }

  static void clear() => _entries.clear();
}
