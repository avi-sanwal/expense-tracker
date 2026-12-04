import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/modules/categorisation/merchant_live_lookup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

final class FakeClient extends http.BaseClient {
  FakeClient(this.response);
  final Future<http.StreamedResponse> Function(http.BaseRequest) response;
  int calls = 0;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    calls++;
    return response(request);
  }
  @override
  void close() { closed = true; }
}

http.StreamedResponse reply(int status, String body) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), status);

void main() {
  final categories = BuiltInCategoryCatalog.fromJsonString(
    File(BuiltInCategoryCatalog.assetPath).readAsStringSync());
  final categoryId = categories.categories.first.uuid.toLowerCase();
  BundledMerchantMatch match(String mode) => BundledMerchantCatalog.fromJsonStrings(
    registryJson: jsonEncode({'version': 1, 'merchants': [{'id': 'sample-shop', 'categoryMode': mode,
      'aliases': [{'name': 'Sample Shop', 'provenance': 'sample'}]}]}),
    verifiedMappingsJson: '[]', categories: categories).matchAlias('Sample Shop')!;
  const digest = '5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc';

  test('opt-in posts only the canonical digest to the fixed path', () async {
    final client = FakeClient((request) async {
      expect(request.method, 'POST');
      expect(request.url.toString(), 'https://example.invalid/v1/merchants/lookup');
      expect(request.followRedirects, isFalse);
      expect(request.headers['content-type'], 'text/plain; charset=utf-8');
      expect(utf8.decode(await request.finalize().toBytes()), digest);
      return reply(200, jsonEncode({'categoryId': categoryId, 'status': 'accepted', 'revision': 7}));
    });
    final lookup = MerchantLiveLookup(origin: Uri.parse('https://example.invalid'), categories: categories, createClient: () => client);
    final result = await lookup.lookup(match('single'), optedIn: true);
    expect(result.status, MerchantLookupStatus.found);
    expect(result.categoryId, categoryId);
    expect(result.revision, 7);
    expect(client.closed, isTrue);
  });

  test('disabled and multi-category requests create no client', () async {
    var clients = 0;
    final lookup = MerchantLiveLookup(origin: Uri.parse('https://example.invalid'), categories: categories,
      createClient: () { clients++; return FakeClient((_) async => reply(404, '')); });
    expect((await lookup.lookup(match('single'), optedIn: false)).status, MerchantLookupStatus.disabled);
    expect((await lookup.lookup(match('multi'), optedIn: true)).status, MerchantLookupStatus.unavailable);
    expect(clients, 0);
  });

  test('network failures return unavailable without exposing details', () async {
    final client = FakeClient((_) async => throw http.ClientException('private transport detail'));
    final lookup = MerchantLiveLookup(origin: Uri.parse('https://example.invalid'), categories: categories,
      createClient: () => client);
    final result = await lookup.lookup(match('single'), optedIn: true);
    expect(result.status, MerchantLookupStatus.unavailable);
    expect(client.closed, isTrue);
  });

  test('TLS handshake failure returns unavailable and closes the client', () async {
    final client = FakeClient((_) async => throw const HandshakeException('private transport detail'));
    final lookup = MerchantLiveLookup(origin: Uri.parse('https://example.invalid'), categories: categories,
      createClient: () => client);
    expect((await lookup.lookup(match('single'), optedIn: true)).status, MerchantLookupStatus.unavailable);
    expect(client.closed, isTrue);
  });

  test('miss and unrecognized categories are distinct; malformed and oversized responses are unavailable', () async {
    for (final entry in <(int, String, MerchantLookupStatus)>[
      (404, '{"error":"not found"}', MerchantLookupStatus.miss),
      (503, '{}', MerchantLookupStatus.unavailable),
      (302, '{}', MerchantLookupStatus.unavailable),
      (200, '{"categoryId":"11111111-1111-4111-8111-111111111111","status":"accepted","revision":1}', MerchantLookupStatus.unknownCategory),
      (200, jsonEncode({'categoryId': categoryId, 'status': 'proposed', 'revision': 1}), MerchantLookupStatus.unavailable),
      (200, jsonEncode({'categoryId': categoryId, 'status': 'verified', 'revision': 0}), MerchantLookupStatus.unavailable),
      (200, 'x' * 4097, MerchantLookupStatus.unavailable),
    ]) {
      final lookup = MerchantLiveLookup(origin: Uri.parse('https://example.invalid'), categories: categories,
        createClient: () => FakeClient((_) async => reply(entry.$1, entry.$2)));
      expect((await lookup.lookup(match('single'), optedIn: true)).status, entry.$3);
    }
  });

  test('rejects non-HTTPS and mutable URL components', () {
    for (final origin in ['http://example.invalid', 'https://example.invalid/path', 'https://example.invalid?x=1', 'https://user@example.invalid']) {
      expect(() => MerchantLiveLookup(origin: Uri.parse(origin), categories: categories), throwsArgumentError);
    }
  });
}
