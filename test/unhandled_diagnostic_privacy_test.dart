import 'package:expense_log_app/core/logging/app_logger.dart';
import 'package:flutter_test/flutter_test.dart';

class _SensitiveException implements Exception {
  @override
  String toString() => throw StateError('Exception text must not be read');
}

void main() {
  test('unhandled diagnostics retain only exception kind', () {
    AppLogger.clear();
    addTearDown(AppLogger.clear);
    AppLogger.unhandledError('FlutterError', 'Uncaught framework error',
        error: _SensitiveException());
    final entry = AppLogger.entries.single;
    expect(entry.message, 'Uncaught framework error');
    expect(entry.reason, '_SensitiveException');
    expect(entry.formatLine(), isNot(contains('Exception text must not be read')));
  });
}
