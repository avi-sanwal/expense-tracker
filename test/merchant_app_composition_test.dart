import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/core/logging/app_logger.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categories/mcc_category_map.dart';
import 'package:expense_log_app/modules/merchant/merchant_contribution_client.dart';
import 'package:expense_log_app/ui/merchant_app_composition.dart';
import 'package:expense_log_app/ui/merchant_feature_configuration.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _packaged = MerchantPackagedAssets(registry: 'test/registry.json', verifiedMappings: 'test/verified.json');
const _build = MerchantBuildOptions(origin: 'https://example.invalid', lookup: true, sharing: true);
const _digest = '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final categoryJson = File(BuiltInCategoryCatalog.assetPath).readAsStringSync();
  final mccJson = File(MccCategoryMap.assetPath).readAsStringSync();
  final categoryId = BuiltInCategoryCatalog.fromJsonString(categoryJson).categories.first.uuid;

  Future<String> readAsset(String asset) async => switch (asset) {
    BuiltInCategoryCatalog.assetPath => categoryJson,
    MccCategoryMap.assetPath => mccJson,
    'test/registry.json' => jsonEncode({
      'version': 1,
      'merchants': [{
        'id': 'sample-shop', 'categoryMode': 'single',
        'aliases': [{'name': 'Sample Shop', 'provenance': 'public fixture'}],
      }],
    }),
    'test/verified.json' => jsonEncode([
      {'merchantId': 'sample-shop', 'digest': _digest, 'scope': 'sample-shop',
        'categoryId': categoryId, 'revision': 2},
    ]),
    _ => throw FlutterError('Asset missing'),
  };

  test('omitted or incomplete packaged paths add no startup reads', () async {
    for (final packaged in [
      const MerchantPackagedAssets(),
      const MerchantPackagedAssets(registry: 'test/registry.json'),
    ]) {
      final result = await loadMerchantAppComposition(
        packaged: packaged,
        options: _build,
        loadAsset: (_) => throw StateError('Unexpected asset read'),
      );
      expect(result.features, isNull);
      expect(result.mccMap, isNull);
      expect(result.availability.available, isFalse);
    }
  });

  test('default is quiet and an invalid opt-in logs a fixed warning', () async {
    AppLogger.clear();
    addTearDown(AppLogger.clear);
    await loadMerchantAppComposition(
      packaged: const MerchantPackagedAssets(),
      options: const MerchantBuildOptions(),
      loadAsset: (_) => throw StateError('Unexpected asset read'),
    );
    expect(AppLogger.entries, isEmpty);

    await loadMerchantAppComposition(
      packaged: _packaged,
      options: _build,
      loadAsset: (asset) => asset == 'test/verified.json'
          ? throw FlutterError('Private configuration detail') : readAsset(asset),
    );
    final warning = AppLogger.entries.single;
    expect(warning.level, LogLevel.warn);
    expect(warning.message, 'Requested merchant features could not be configured.');
    expect(warning.reason, isNull);
  });

  test('configured assets preserve offline classification without remote controls', () async {
    final result = await loadMerchantAppComposition(
      packaged: _packaged,
      options: const MerchantBuildOptions(),
      loadAsset: readAsset,
    );
    expect(result.features?.catalog?.matchAlias('Sample Shop')?.verifiedCategoryId, categoryId);
    expect(result.mccMap, isNotNull);
    expect(result.availability.available, isFalse);
  });

  test('unknown bundled category disables the configuration with a fixed warning', () async {
    AppLogger.clear();
    addTearDown(AppLogger.clear);
    for (final mode in ['single', 'multi']) {
      AppLogger.clear();
      final result = await loadMerchantAppComposition(
        packaged: _packaged,
        options: const MerchantBuildOptions(),
        loadAsset: (asset) async => switch (asset) {
          'test/registry.json' => jsonEncode({'version': 1, 'merchants': [
            {'id': 'sample-shop', 'categoryMode': mode, 'aliases': [
              {'name': 'Sample Shop', 'provenance': 'public fixture'}
            ]}
          ]}),
          'test/verified.json' => jsonEncode([{'merchantId': 'sample-shop', 'digest': _digest,
              'scope': 'sample-shop',
              'categoryId': 'ffffffff-ffff-4fff-8fff-ffffffffffff', 'revision': 2}]),
          _ => await readAsset(asset),
        },
      );
      expect(result.features?.catalog, isNull);
      expect(result.availability.available, isFalse);
      expect(AppLogger.entries.single.message,
          'Requested merchant features could not be configured.');
      expect(AppLogger.entries.single.reason, isNull);
    }
  });

  test('only loaded MCC and deferred attestation expose the corresponding controls', () async {
    var requests = 0;
    Future<String?> requestToken(String _) async { requests++; return null; }
    final configured = await loadMerchantAppComposition(
      packaged: _packaged, options: _build, loadAsset: readAsset, requestToken: requestToken,
      reviewedNetworkMerchantIds: 'sample-shop',
    );
    expect(configured.availability.recipient, 'example.invalid');
    expect(configured.availability.lookup, isTrue);
    expect(configured.availability.sharing, isTrue);

    final missingMcc = await loadMerchantAppComposition(
      packaged: _packaged, options: _build, requestToken: requestToken,
      reviewedNetworkMerchantIds: 'sample-shop',
      loadAsset: (asset) => asset == MccCategoryMap.assetPath
          ? throw FlutterError('Asset missing') : readAsset(asset),
    );
    expect(missingMcc.features?.catalog?.matchAlias('Sample Shop')?.verifiedCategoryId, categoryId);
    expect(missingMcc.availability.lookup, isFalse);
    expect(missingMcc.features?.lookup, isNull);
    expect(missingMcc.availability.sharing, isTrue);

    final missingToken = await loadMerchantAppComposition(
      packaged: _packaged, options: _build, loadAsset: readAsset,
      reviewedNetworkMerchantIds: 'sample-shop',
    );
    expect(missingToken.availability.lookup, isTrue);
    expect(missingToken.availability.sharing, isFalse);
    final denied = await loadMerchantAppComposition(
      packaged: _packaged, options: _build, loadAsset: readAsset, requestToken: requestToken,
    );
    expect(denied.features?.catalog?.matchAlias('Sample Shop'), isNotNull);
    expect(denied.availability.available, isFalse);
    expect(requests, 0);
  });

  test('Android token binding is explicit, deferred and reports a fixed error', () async {
    const channel = MethodChannel('com.expenselog/play_integrity');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      throw PlatformException(code: 'synthetic-unavailable', message: 'private fake details');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(merchantPlayIntegrityTokenProvider(projectNumber: '123', androidSupported: false), isNull);
    expect(merchantPlayIntegrityTokenProvider(projectNumber: '', androidSupported: true), isNull);
    final deferred = merchantPlayIntegrityTokenProvider(projectNumber: '123', androidSupported: true);
    expect(deferred, isNotNull);
    expect(calls, 0);
    await expectLater(deferred!('a' * 64), throwsA(isA<MerchantAttestationUnavailable>()));
    expect(calls, 1);
  });
}
