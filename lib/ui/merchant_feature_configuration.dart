import 'package:http/http.dart' as http;

import '../modules/categories/built_in_category_catalog.dart';
import '../modules/categorisation/bundled_merchant_catalog.dart';
import '../modules/categorisation/merchant_live_lookup.dart';
import '../modules/merchant/merchant_contribution_client.dart';
import 'widgets/merchant_choices.dart';

final class MerchantBuildOptions {
  const MerchantBuildOptions({
    this.origin,
    this.lookup = false,
    this.sharing = false,
  });

  const MerchantBuildOptions.fromEnvironment()
    : origin = const String.fromEnvironment('EXPENSE_MERCHANT_ORIGIN'),
      lookup = const bool.fromEnvironment('EXPENSE_MERCHANT_LOOKUP'),
      sharing = const bool.fromEnvironment('EXPENSE_MERCHANT_SHARING');

  final String? origin;
  final bool lookup;
  final bool sharing;
}

typedef MerchantReleaseAssets = ({
  String registryJson,
  String verifiedMappingsJson,
});

final class MerchantFeatureSet {
  const MerchantFeatureSet._({
    required this.availability,
    this.catalog,
    this.lookup,
    this.contribution,
  });

  final MerchantFeaturesAvailability availability;
  final BundledMerchantCatalog? catalog;
  final MerchantLiveLookup? lookup;
  final MerchantContributionClient? contribution;
}

/// Loads the two release artifacts even if remote assistance is disabled.
/// The loader returns null when the build does not ship both artifacts.
Future<BundledMerchantCatalog?> loadBundledMerchantCatalog({
  required BuiltInCategoryCatalog categories,
  Future<MerchantReleaseAssets?> Function()? loadAssets,
}) async {
  if (loadAssets == null) return null;
  try {
    final assets = await loadAssets();
    if (assets == null) return null;
    final catalog = BundledMerchantCatalog.fromJsonStrings(
      registryJson: assets.registryJson,
      verifiedMappingsJson: assets.verifiedMappingsJson,
      categories: categories,
    );
    return catalog.hasUnknownCategories ? null : catalog;
  } on FormatException {
    return null;
  }
}

/// Prepares optional clients. Availability does not grant consent to use them.
Future<MerchantFeatureSet> assembleMerchantFeatures({
  MerchantBuildOptions options = const MerchantBuildOptions.fromEnvironment(),
  required BuiltInCategoryCatalog categories,
  Future<MerchantReleaseAssets?> Function()? loadAssets,
  Future<String?> Function(String requestHash)? requestToken,
  http.Client Function()? createClient,
}) async {
  final catalog = await loadBundledMerchantCatalog(
    categories: categories, loadAssets: loadAssets,
  );
  final availability = MerchantFeaturesAvailability(
    origin: options.origin,
    lookup: options.lookup,
    sharing: options.sharing && requestToken != null,
  );
  if (catalog == null || !availability.available) {
    return MerchantFeatureSet._(
      availability: const MerchantFeaturesAvailability(),
      catalog: catalog,
    );
  }
  final origin = Uri.parse(availability.origin!);
  return MerchantFeatureSet._(
    availability: availability,
    catalog: catalog,
    lookup: availability.lookup
        ? MerchantLiveLookup(
            origin: origin, categories: categories, createClient: createClient,
          )
        : null,
    contribution: availability.sharing && requestToken != null
        ? MerchantContributionClient(
            origin: origin,
            categories: categories,
            requestToken: requestToken,
            createClient: createClient,
          )
        : null,
  );
}
