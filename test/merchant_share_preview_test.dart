import 'dart:convert';
import 'dart:io';

import 'package:expense_log_app/models/app_preferences.dart';
import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:expense_log_app/modules/categorisation/bundled_merchant_catalog.dart';
import 'package:expense_log_app/modules/merchant/merchant_contribution_client.dart';
import 'package:expense_log_app/ui/widgets/merchant_share_preview.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

final class _Client extends http.BaseClient {
  _Client(this.sendRequest);
  final Future<http.StreamedResponse> Function(http.BaseRequest) sendRequest;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => sendRequest(request);
}

void main() {
  final categories = BuiltInCategoryCatalog.fromJsonString(File(BuiltInCategoryCatalog.assetPath).readAsStringSync());
  final category = categories.categories.first;
  BundledMerchantMatch match(String mode) => BundledMerchantCatalog.fromJsonStrings(
    registryJson: jsonEncode({'version': 1, 'merchants': [{'id': 'sample-shop', 'categoryMode': mode,
      'aliases': [{'name': 'Sample Shop', 'provenance': 'sample'}]}]}),
    verifiedMappingsJson: '[]', categories: categories).matchAlias('Sample Shop')!;
  const requestId = '11111111-1111-4111-8111-111111111111';

  testWidgets('preview cancel sends nothing and shows exact public data', (tester) async {
    var tokens = 0;
    var requests = 0;
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (_) async { tokens++; return 'token'; },
      createClient: () => _Client((_) async { requests++; return http.StreamedResponse(Stream.value(utf8.encode('{"status":"pending"}')), 200); }));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () => showMerchantSharePreview(context, client: client, categories: categories, match: match('single'),
        categoryId: category.uuid.toLowerCase(), requestId: requestId, available: true,
        readSharingChoice: () async => MerchantChoice.allow), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('example.invalid'), findsOneWidget);
    expect(find.textContaining(category.primaryName), findsOneWidget);
    expect(find.textContaining('5a17b54956df68812ea3aa7ef51bf4d188755f208beb32b9da3090cd2c440dbc'), findsOneWidget);
    expect(find.textContaining('Google Play Integrity checks app, licensing and device integrity'), findsOneWidget);
    expect(find.textContaining('No transaction details or private categories are sent.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tokens, 0);
    expect(requests, 0);
  });

  testWidgets('gates unavailable, private category, multi and no sharing choice', (tester) async {
    var tokens = 0;
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (_) async { tokens++; return 'token'; });
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (value) { context = value; return const Text('Ready'); }))));
    for (final option in [
      (false, match('single'), category.uuid.toLowerCase(), MerchantChoice.allow),
      (true, match('multi'), category.uuid.toLowerCase(), MerchantChoice.allow),
      (true, match('single'), '11111111-1111-4111-8111-111111111111', MerchantChoice.allow),
      (true, match('single'), category.uuid.toLowerCase(), MerchantChoice.skip),
    ]) {
      final result = await showMerchantSharePreview(context, client: client, categories: categories, match: option.$2,
        categoryId: option.$3, requestId: requestId, available: option.$1, readSharingChoice: () async => option.$4);
      expect(result, MerchantSharePreviewOutcome.unavailable);
    }
    expect(find.byType(AlertDialog), findsNothing);
    expect(tokens, 0);
  });

  testWidgets('unavailable needs explicit retry with same ID and a fresh token', (tester) async {
    var tokens = 0;
    var requests = 0;
    final ids = <String>[];
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (_) async { tokens++; return 'token-$tokens'; },
      createClient: () => _Client((request) async {
        requests++;
        final body = jsonDecode(utf8.decode(await request.finalize().toBytes())) as Map<String, dynamic>;
        ids.add(body['requestId'] as String);
        return http.StreamedResponse(Stream.value(utf8.encode(requests == 1 ? '{}' : '{"status":"pending"}')), requests == 1 ? 503 : 200);
      }));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () => showMerchantSharePreview(context, client: client, categories: categories, match: match('single'),
        categoryId: category.uuid.toLowerCase(), requestId: requestId, available: true,
        readSharingChoice: () async => MerchantChoice.allow), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not share'), findsOneWidget);
    expect(requests, 1);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Contribution recorded. The mapping is pending.'), findsOneWidget);
    expect(ids, [requestId, requestId]);
    expect(tokens, 2);
  });

  testWidgets('revoking the sharing choice before Share prevents attestation', (tester) async {
    var tokens = 0;
    var choice = MerchantChoice.allow;
    final client = MerchantContributionClient(origin: Uri.parse('https://example.invalid'), categories: categories,
      requestToken: (_) async { tokens++; return 'token'; });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () => showMerchantSharePreview(context, client: client, categories: categories, match: match('single'),
        categoryId: category.uuid.toLowerCase(), requestId: requestId, available: true,
        readSharingChoice: () async => choice), child: const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    choice = MerchantChoice.skip;
    await tester.tap(find.text('Share'));
    await tester.pumpAndSettle();
    expect(find.text('Sharing is unavailable. Check your choice in Settings.'), findsOneWidget);
    expect(tokens, 0);
  });
}
