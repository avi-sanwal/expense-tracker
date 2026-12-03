import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../categories/built_in_category_catalog.dart';
import '../categorisation/bundled_merchant_catalog.dart';
import 'merchant_contribution_binding.dart';

enum MerchantContributionStatus { disabled, unavailable, conflict, pending, accepted, verified }

final class MerchantAttestationUnavailable implements Exception {
  const MerchantAttestationUnavailable();
}

final class MerchantContributionResult {
  const MerchantContributionResult._(this.status, {this.categoryId, this.revision, this.conflictCategoryId});
  final MerchantContributionStatus status;
  final String? categoryId;
  final int? revision;
  final String? conflictCategoryId;
}

final class PreparedMerchantContribution {
  PreparedMerchantContribution._(this._owner, this._binding, this.merchantId, this.recipient);
  final Object _owner;
  final MerchantContributionBinding _binding;
  final String merchantId;
  final Uri recipient;
  String get requestId => _binding.requestId;
  String get merchantDigest => _binding.merchantDigest;
  String get categoryId => _binding.categoryId;
}

final class MerchantContributionClient {
  MerchantContributionClient({
    required Uri origin,
    required BuiltInCategoryCatalog categories,
    required Future<String?> Function(String requestHash) requestToken,
    http.Client Function()? createClient,
  }) : _endpoint = _contributionEndpoint(origin),
       _categories = {for (final category in categories.categories) category.uuid.toLowerCase()},
       _requestToken = requestToken,
       _createClient = createClient ?? http.Client.new;

  final Uri _endpoint;
  final Set<String> _categories;
  final Future<String?> Function(String requestHash) _requestToken;
  final http.Client Function() _createClient;
  final Object _owner = Object();
  static const _unavailable = MerchantContributionResult._(MerchantContributionStatus.unavailable);
  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

  static Uri _contributionEndpoint(Uri origin) {
    if (origin.scheme != 'https' || origin.host.isEmpty || origin.userInfo.isNotEmpty ||
        (origin.path.isNotEmpty && origin.path != '/') || origin.hasQuery || origin.hasFragment) {
      throw ArgumentError('Expected an HTTPS origin');
    }
    return origin.replace(path: '/v1/merchants/contribute');
  }

  PreparedMerchantContribution prepare({required BundledMerchantMatch match, required String categoryId, required String requestId}) {
    if (match.mode != MerchantCategoryMode.single || !_categories.contains(categoryId)) {
      throw const FormatException('Invalid contribution');
    }
    final binding = MerchantContributionBinding(requestId: requestId, merchantDigest: match.digest, categoryId: categoryId);
    return PreparedMerchantContribution._(_owner, binding, match.merchantId, _endpoint);
  }

  /// Token providers return null or throw MerchantAttestationUnavailable on failure.
  Future<MerchantContributionResult> submit(PreparedMerchantContribution prepared, {required bool enabled, required bool confirmed}) async {
    if (!enabled || !confirmed) return const MerchantContributionResult._(MerchantContributionStatus.disabled);
    if (!identical(prepared._owner, _owner)) return _unavailable;
    http.Client? client;
    try {
      final token = await _requestToken(prepared._binding.requestHash).timeout(const Duration(minutes: 1));
      if (token == null) return _unavailable;
      final body = jsonEncode(prepared._binding.toEnvelope(token));
      if (utf8.encode(body).length > 36 * 1024) return _unavailable;
      client = _createClient();
      return await _send(client, body).timeout(const Duration(seconds: 10));
    } on MerchantAttestationUnavailable {
      return _unavailable;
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

  Future<MerchantContributionResult> _send(http.Client client, String body) async {
    final request = http.Request('POST', _endpoint)
      ..followRedirects = false
      ..headers['content-type'] = 'application/json; charset=utf-8'
      ..body = body;
    final response = await client.send(request);
    if (response.statusCode == 409) return const MerchantContributionResult._(MerchantContributionStatus.conflict);
    if (response.statusCode != 200) return _unavailable;
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 4096) return _unavailable;
      bytes.addAll(chunk);
    }
    final text = utf8.decode(bytes);
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic> || jsonEncode(value) != text.replaceAll(RegExp(r'[ \t\r\n]'), '')) return _unavailable;
    if (value.length == 1 && value['status'] == 'pending') {
      return const MerchantContributionResult._(MerchantContributionStatus.pending);
    }
    final status = switch (value['status']) {
      'accepted' => MerchantContributionStatus.accepted,
      'verified' => MerchantContributionStatus.verified,
      _ => null,
    };
    final category = value['categoryId'];
    final revision = value['revision'];
    final conflict = value['conflictCategoryId'];
    if (status == null || category is! String || !_uuid.hasMatch(category) || !_categories.contains(category) ||
        revision is! int || revision <= 0 || revision > 9007199254740991 ||
        (value.length != 3 && value.length != 4) ||
        (value.length == 4 && (status != MerchantContributionStatus.verified || conflict is! String ||
          !_uuid.hasMatch(conflict) || !_categories.contains(conflict))) ||
        value.keys.any((key) => !const {'status', 'categoryId', 'revision', 'conflictCategoryId'}.contains(key))) return _unavailable;
    return MerchantContributionResult._(status, categoryId: category, revision: revision,
      conflictCategoryId: conflict as String?);
  }
}
