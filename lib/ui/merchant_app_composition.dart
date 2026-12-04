import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/logging/app_logger.dart';
import '../modules/categories/built_in_category_catalog.dart';
import '../modules/categories/mcc_category_map.dart';
import '../modules/merchant/merchant_contribution_client.dart';
import '../modules/merchant/play_integrity_bridge.dart';
import 'merchant_feature_configuration.dart';
import 'widgets/merchant_choices.dart';

final class MerchantPackagedAssets {
  const MerchantPackagedAssets({this.registry = '', this.verifiedMappings = ''});

  const MerchantPackagedAssets.fromEnvironment()
    : registry = const String.fromEnvironment('EXPENSE_MERCHANT_REGISTRY_ASSET'),
      verifiedMappings = const String.fromEnvironment('EXPENSE_MERCHANT_VERIFIED_MAPPINGS_ASSET');

  final String registry;
  final String verifiedMappings;

  bool get present => registry.isNotEmpty && verifiedMappings.isNotEmpty;
}

final class MerchantAppComposition {
  const MerchantAppComposition.disabled()
    : features = null, mccMap = null, networkMerchantIds = const {};
  const MerchantAppComposition._(this.features, this.mccMap, this.networkMerchantIds);

  final MerchantFeatureSet? features;
  final MccCategoryMap? mccMap;
  final Set<String> networkMerchantIds;

  MerchantFeaturesAvailability get availability =>
      features?.availability ?? const MerchantFeaturesAvailability();
}

Future<MerchantAppComposition> loadMerchantAppComposition({
  MerchantPackagedAssets packaged = const MerchantPackagedAssets.fromEnvironment(),
  MerchantBuildOptions options = const MerchantBuildOptions.fromEnvironment(),
  String reviewedNetworkMerchantIds = const String.fromEnvironment('EXPENSE_MERCHANT_NETWORK_IDS'),
  Future<String> Function(String asset)? loadAsset,
  Future<String?> Function(String requestHash)? requestToken,
}) async {
  if (!packaged.present) {
    if (packaged.registry.isNotEmpty || packaged.verifiedMappings.isNotEmpty ||
        options.lookup || options.sharing) {
      _warnUnavailableConfiguration();
    }
    return const MerchantAppComposition.disabled();
  }

  final Future<String> Function(String asset) read = loadAsset ?? rootBundle.loadString;
  final categories = await _loadOptional(() async =>
      BuiltInCategoryCatalog.fromJsonString(await read(BuiltInCategoryCatalog.assetPath)));
  if (categories == null) {
    _warnUnavailableConfiguration();
    return const MerchantAppComposition.disabled();
  }
  final mccMap = await _loadOptional(() async =>
      MccCategoryMap.fromJsonString(await read(MccCategoryMap.assetPath), catalog: categories));
  final networkIds = _parseNetworkIds(reviewedNetworkMerchantIds);
  final features = await assembleMerchantFeatures(
    options: MerchantBuildOptions(
      origin: options.origin,
      lookup: options.lookup && mccMap != null && networkIds.isNotEmpty,
      sharing: options.sharing && networkIds.isNotEmpty,
    ),
    categories: categories,
    loadAssets: () => _loadOptional(() async => (
      registryJson: await read(packaged.registry),
      verifiedMappingsJson: await read(packaged.verifiedMappings),
    )),
    requestToken: requestToken,
  );
  if (features.catalog == null ||
      (options.lookup && !features.availability.lookup) ||
      (options.sharing && !features.availability.sharing)) {
    _warnUnavailableConfiguration();
  }
  return MerchantAppComposition._(features, mccMap, networkIds);
}

void _warnUnavailableConfiguration() => AppLogger.warn(
  'MerchantStartup',
  'Requested merchant features could not be configured.',
);

Set<String> _parseNetworkIds(String value) {
  if (value.isEmpty || value.length > 65536) return const {};
  final idPattern = RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$');
  final ids = <String>{};
  for (final id in value.split(',')) {
    if (id.length > 128 || !idPattern.hasMatch(id) || !ids.add(id)) {
      return const {};
    }
  }
  return Set.unmodifiable(ids);
}

Future<String?> Function(String requestHash)? merchantPlayIntegrityTokenProvider({
  String projectNumber = const String.fromEnvironment('EXPENSE_MERCHANT_PLAY_PROJECT'),
  bool? androidSupported,
}) {
  final isAndroid = androidSupported ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);
  final project = RegExp(r'[1-9][0-9]{0,18}').matchAsPrefix(projectNumber);
  if (!isAndroid || project?.end != projectNumber.length ||
      BigInt.parse(projectNumber) > BigInt.parse('9223372036854775807')) {
    return null;
  }
  const bridge = PlayIntegrityBridge();
  return (requestHash) async {
    try {
      return await bridge.requestToken(projectNumber: projectNumber, requestHash: requestHash);
    } on PlayIntegrityUnavailable {
      throw const MerchantAttestationUnavailable();
    }
  };
}

Future<T?> _loadOptional<T>(Future<T> Function() load) async {
  try {
    return await load();
  } on FlutterError {
    return null;
  } on FormatException {
    return null;
  }
}
