import 'dart:async';
import 'dart:io';

import 'package:expense_log_app/modules/ai_advisor/offline_model_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDirectory;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    supportDirectory = await Directory.systemTemp.createTemp('offline-model-');
  });

  tearDown(() => supportDirectory.delete(recursive: true));

  OfflineModelService service(http.Client Function() client) {
    final model = OfflineModelService(
      getSupportDirectory: () async => supportDirectory,
      createClient: client,
    );
    addTearDown(model.dispose);
    return model;
  }

  test(
    'downloads only on explicit enable and rejects an incomplete model',
    () async {
      var fetches = 0;
      final model = service(
        () => MockClient((request) async {
          fetches++;
          expect(request.method, 'GET');
          expect(request.url.host, 'huggingface.co');
          expect(request.headers, isNot(contains('authorization')));
          expect(request.body, isEmpty);
          return http.Response('incomplete', 200);
        }),
      );

      await model.initialize();
      expect(model.enabled, isFalse);
      expect(model.ready, isFalse);
      expect(fetches, 0);

      await expectLater(model.enable(), throwsA(isA<OfflineModelException>()));
      expect(model.enabled, isTrue);
      expect(model.ready, isFalse);
      expect(model.error, isNotNull);
      expect(fetches, 1);
      expect(
        supportDirectory.listSync(recursive: true).whereType<File>(),
        isEmpty,
      );

      final relaunched = service(() => throw StateError('Unexpected download'));
      await relaunched.initialize();
      expect(relaunched.enabled, isTrue);
      expect(relaunched.ready, isFalse);
      await expectLater(model.enable(), throwsA(isA<OfflineModelException>()));
      expect(fetches, 2);
    },
  );

  test(
    'disabling aborts an active download and persists the opt-out',
    () async {
      final requestStarted = Completer<void>();
      final model = service(
        () => MockClient.streaming((request, body) async {
          expect(request, isA<http.AbortableRequest>());
          requestStarted.complete();
          await (request as http.AbortableRequest).abortTrigger;
          throw http.RequestAbortedException(request.url);
        }),
      );

      final downloading = model.enable();
      await requestStarted.future;
      expect(model.downloading, isTrue);
      await model.disable();
      await downloading;

      expect(model.enabled, isFalse);
      expect(model.downloading, isFalse);
      expect(model.ready, isFalse);
      expect(model.error, isNull);

      final relaunched = service(() => throw StateError('Unexpected download'));
      await relaunched.initialize();
      expect(relaunched.enabled, isFalse);
    },
  );

  test('rejects a redirect to a host outside the model provider', () async {
    var fetches = 0;
    final model = service(
      () => MockClient((request) async {
        fetches++;
        return http.Response(
          '',
          302,
          headers: {'location': 'https://example.invalid/model.gguf'},
        );
      }),
    );

    await expectLater(model.enable(), throwsA(isA<OfflineModelException>()));
    expect(fetches, 1);
    expect(model.ready, isFalse);
  });
}
