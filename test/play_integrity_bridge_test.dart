import 'package:expense_log_app/modules/merchant/play_integrity_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.expenselog/play_integrity');
  const hash = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('invokes only on explicit request and forwards the exact hash', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      expect(call.method, 'requestToken');
      expect(call.arguments, {'projectNumber': '12345', 'requestHash': hash});
      return 'opaque-token';
    });
    const bridge = PlayIntegrityBridge();
    expect(calls, 0);
    expect(await bridge.requestToken(projectNumber: '12345', requestHash: hash), 'opaque-token');
    expect(calls, 1);
  });

  test('rejects malformed requests before invoking the platform', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async { calls++; return 'token'; });
    const bridge = PlayIntegrityBridge();
    for (final project in ['', '0', '-1', '012', '9223372036854775808']) {
      await expectLater(bridge.requestToken(projectNumber: project, requestHash: hash), throwsFormatException);
    }
    await expectLater(bridge.requestToken(projectNumber: '12345', requestHash: 'private text'), throwsFormatException);
    expect(calls, 0);
  });

  test('reports platform failures and invalid tokens without exposing details', () async {
    const bridge = PlayIntegrityBridge();
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'failed', message: 'private data'));
    await expectLater(bridge.requestToken(projectNumber: '12345', requestHash: hash), throwsA(isA<PlayIntegrityUnavailable>()));
    messenger.setMockMethodCallHandler(channel, (_) async => 'bad token');
    await expectLater(bridge.requestToken(projectNumber: '12345', requestHash: hash), throwsA(isA<PlayIntegrityUnavailable>()));
  });
}
