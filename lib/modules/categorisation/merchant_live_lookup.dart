import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../categories/built_in_category_catalog.dart';
import 'bundled_merchant_catalog.dart';

enum MerchantLookupStatus { disabled, miss, unavailable, unknownCategory, found }
enum MerchantMappingStatus { accepted, verified }

final class MerchantLookupResult {
  const MerchantLookupResult._(this.status, {this.categoryId, this.mappingStatus, this.revision});
  final MerchantLookupStatus status;
  final String? categoryId;
  final MerchantMappingStatus? mappingStatus;
  final int? revision;
}

final class MerchantLiveLookup {
  MerchantLiveLookup({
    required Uri origin,
    required BuiltInCategoryCatalog categories,
    http.Client Function()? createClient,
  }) : _endpoint = _lookupEndpoint(origin),
       _categories = {for (final category in categories.categories) category.uuid.toLowerCase()},
       _createClient = createClient ?? http.Client.new;

  final Uri _endpoint;
  final Set<String> _categories;
  final http.Client Function() _createClient;
  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  static const _unavailable = MerchantLookupResult._(MerchantLookupStatus.unavailable);

  static Uri _lookupEndpoint(Uri origin) {
    if (origin.scheme != 'https' || origin.host.isEmpty || origin.userInfo.isNotEmpty ||
        (origin.path.isNotEmpty && origin.path != '/') || origin.hasQuery || origin.hasFragment) {
      throw ArgumentError('Expected an HTTPS origin');
    }
    return origin.replace(path: '/v1/merchants/lookup');
  }

  Future<MerchantLookupResult> lookup(BundledMerchantMatch match, {required bool optedIn}) async {
    if (!optedIn) return const MerchantLookupResult._(MerchantLookupStatus.disabled);
    if (match.mode != MerchantCategoryMode.single) return _unavailable;
    http.Client? client;
    try {
      client = _createClient();
      return await _request(client, match.digest).timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return _unavailable;
    } on http.ClientException {
      return _unavailable;
    } on SocketException {
      return _unavailable;
    } on TlsException {
      return _unavailable;
    } on FormatException {
      return _unavailable;
    } finally {
      client?.close();
    }
  }

  Future<MerchantLookupResult> _request(http.Client client, String digest) async {
    final request = http.Request('POST', _endpoint)
      ..followRedirects = false
      ..headers['content-type'] = 'text/plain; charset=utf-8'
      ..body = digest;
    final response = await client.send(request);
    if (response.statusCode == 404) return const MerchantLookupResult._(MerchantLookupStatus.miss);
    if (response.statusCode != 200) return _unavailable;
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 4096) return _unavailable;
      bytes.addAll(chunk);
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> || decoded.length != 3 ||
        !decoded.containsKey('categoryId') || !decoded.containsKey('status') ||
        !decoded.containsKey('revision')) return _unavailable;
    final category = decoded['categoryId'];
    final revision = decoded['revision'];
    final mapping = switch (decoded['status']) {
      'accepted' => MerchantMappingStatus.accepted,
      'verified' => MerchantMappingStatus.verified,
      _ => null,
    };
    if (category is! String || !_uuid.hasMatch(category) ||
        revision is! int || revision <= 0 || revision > 9007199254740991 || mapping == null) {
      return _unavailable;
    }
    if (!_categories.contains(category)) {
      return const MerchantLookupResult._(MerchantLookupStatus.unknownCategory);
    }
    return MerchantLookupResult._(MerchantLookupStatus.found,
      categoryId: category, mappingStatus: mapping, revision: revision);
  }
}
