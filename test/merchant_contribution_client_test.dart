import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/modules/merchant/merchant_contribution_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

final class FakeClient extends http.BaseClient {
  FakeClient(this.reply);
  final Future<http.StreamedResponse> Function(http.BaseRequest) reply;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => reply(request);
  @override
  void close() { closed = true; }
}

http.StreamedResponse response(int status, String body) =>
    http.StreamedResponse(Stream.value(utf8.encode(body)), status);

void main() {
  final categories = BuiltInCategoryCatalog.fromJsonString(File(BuiltInCategoryCatalog.assetPath).readAsStringSync());
  final category = categories.categories.first.uuid.toLowerCase();
  const requestId = '11111111-1111-4111-8111-111111111111';
  BundledMerchantMatch match(String mode) => BundledMerchantCatalog.fromJsonStrings(
    registryJson: jsonEncode({'version': 1, 'merchants': [{'id': 'sample-shop', 'categoryMode': mode,
      'aliases': [{'name': 'Sample Shop', 'provenance': 'sample'}]}]}),
    verifiedMappingsJson: '[]', categories: categories).matchAlias('Sample Shop')!;

  test('explicit retry keeps binding and gets a fresh token each time', () async {
    final hashes = <String>[];
    final bodies = <Map<String, dynamic>>[];
    final clients = <FakeClient>[];
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (hash) async { hashes.add(hash); return 'token-${hashes.length}'; },
      createClient: () { final fake = FakeClient((request) async {
        expect(request.url.toString(), 'https://example.invalid/v1/merchants/contribute');
        expect(request.method, 'POST');
        expect(request.followRedirects, isFalse);
        expect(request.headers['content-type'], 'application/json; charset=utf-8');
        bodies.add(jsonDecode(utf8.decode(await request.finalize().toBytes())) as Map<String, dynamic>);
        return response(200, '{"status":"pending"}');
      }); clients.add(fake); return fake; });
    final prepared = client.prepare(match: match('single'), categoryId: category, requestId: requestId);
    expect(prepared.categoryId, category);
    expect(prepared.requestId, requestId);
    expect(prepared.merchantId, 'sample-shop');
    expect(prepared.recipient.toString(), 'https://example.invalid/v1/merchants/contribute');
    for (var i = 0; i < 2; i++) {
      final result = await client.submit(prepared, enabled: true, confirmed: true);
      expect(result.status, MerchantContributionStatus.pending);
    }
    expect(hashes, hasLength(2));
    expect(hashes[0], hashes[1]);
    expect(bodies.map((body) => body['requestId']), [requestId, requestId]);
    expect(bodies.map((body) => body['integrityToken']), ['token-1', 'token-2']);
    expect(bodies.first.keys.toSet(), {'action', 'schemaVersion', 'requestId', 'merchantDigest', 'categoryId', 'integrityToken'});
    expect(clients.every((client) => client.closed), isTrue);
  });

  test('unconfirmed, disabled, multi or private category never attests or sends', () async {
    var tokens = 0;
    var clients = 0;
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (_) async { tokens++; return 'token'; },
      createClient: () { clients++; return FakeClient((_) async => response(200, '{}')); });
    final prepared = client.prepare(match: match('single'), categoryId: category, requestId: requestId);
    expect((await client.submit(prepared, enabled: false, confirmed: true)).status, MerchantContributionStatus.disabled);
    expect((await client.submit(prepared, enabled: true, confirmed: false)).status, MerchantContributionStatus.disabled);
    expect(() => client.prepare(match: match('multi'), categoryId: category, requestId: requestId), throwsFormatException);
    expect(() => client.prepare(match: match('single'), categoryId: '11111111-1111-4111-8111-111111111111', requestId: requestId), throwsFormatException);
    expect(() => client.prepare(match: match('single'), categoryId: category, requestId: 'bad'), throwsFormatException);
    expect(tokens, 0);
    expect(clients, 0);
  });

  test('only strict public receipt shapes are accepted', () async {
    for (final sample in <(int, String, MerchantContributionStatus)>[
      (200, '{"status":"pending"}', MerchantContributionStatus.pending),
      (200, jsonEncode({'status': 'accepted', 'categoryId': category, 'revision': 1}), MerchantContributionStatus.accepted),
      (200, jsonEncode({'status': 'verified', 'categoryId': category, 'revision': 1}), MerchantContributionStatus.verified),
      (409, '{}', MerchantContributionStatus.conflict),
      (200, '{"status":"pending","extra":"private"}', MerchantContributionStatus.unavailable),
      (200, '{"status":"pending","status":"pending"}', MerchantContributionStatus.unavailable),
      (200, '{"status":"accepted","categoryId":"11111111-1111-4111-8111-111111111111","revision":1}', MerchantContributionStatus.unavailable),
      (200, 'x' * 4097, MerchantContributionStatus.unavailable),
      (302, '{}', MerchantContributionStatus.unavailable),
    ]) {
      final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
        requestToken: (_) async => 'token', createClient: () => FakeClient((_) async => response(sample.$1, sample.$2)));
      final prepared = client.prepare(match: match('single'), categoryId: category, requestId: requestId);
      expect((await client.submit(prepared, enabled: true, confirmed: true)).status, sample.$3);
    }
  });

  test('unavailable attestation and wrong prepared recipient never create an HTTP client', () async {
    var clients = 0;
    var tokens = 0;
    MerchantContributionClient create(String origin) => MerchantContributionClient(
      origin: Uri.parse(origin), categories: categories,
      requestToken: (_) async { tokens++; throw const MerchantAttestationUnavailable(); },
      createClient: () { clients++; return FakeClient((_) async => response(200, '{}')); },
    );
    final first = create('https://example.invalid');
    final prepared = first.prepare(match: match('single'), categoryId: category, requestId: requestId);
    expect((await create('https://other.invalid').submit(prepared, enabled: true, confirmed: true)).status, MerchantContributionStatus.unavailable);
    expect(tokens, 0);
    expect((await first.submit(prepared, enabled: true, confirmed: true)).status, MerchantContributionStatus.unavailable);
    expect(tokens, 1);
    expect(clients, 0);
  });

  test('requires an HTTPS origin without path or query', () {
    for (final origin in ['http://example.invalid', 'https://example.invalid/path', 'https://example.invalid?private=1', 'https://user@example.invalid']) {
      expect(() => MerchantContributionClient(origin: Uri.parse(origin), categories: categories,
        requestToken: (_) async => null), throwsArgumentError);
    }
  });

  test('TLS handshake failure returns unavailable and closes the client', () async {
    final fake = FakeClient((_) async => throw const HandshakeException('private transport detail'));
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (_) async => 'token', createClient: () => fake);
    final prepared = client.prepare(match: match('single'), categoryId: category, requestId: requestId);
    expect((await client.submit(prepared, enabled: true, confirmed: true)).status, MerchantContributionStatus.unavailable);
    expect(fake.closed, isTrue);
  });
}
