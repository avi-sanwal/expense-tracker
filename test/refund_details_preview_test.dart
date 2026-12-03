import 'dart:io';

import 'package:expense_log_app/models/ledger_entry.dart';
import 'package:expense_log_app/ui/widgets/transaction_details_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'support/ledger_category_asset.dart';

const _previewKey = Key('refund-preview-frame');
const _refundId = 'sample-credit';
const _purchaseId = 'sample-purchase';
const _paymentId = 'sample-payment';
const _purchaseMerchant = 'Maple Stationery';
const _amount = 12947;

void main() {
  final materialIconFont = Platform.environment['MATERIAL_ICON_FONT'];
  testWidgets('capture saved refund, target picker and linked target', (tester) async {
    await tester.runAsync(() async {
      await _loadFont(
        'PreviewSans',
        '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
      );
      await _loadFont('MaterialIcons', materialIconFont!);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    installLedgerCategoryAsset();
    final database = _PreviewRefundDatabase()..install();
    final refund = LedgerEntry(
      id: _refundId,
      userSelectedTreatment: LedgerEntryTreatment.refund,
      observation: LedgerEntryObservation(
        amount: MinorUnitMoney(
          minorUnits: _amount,
          currencyCode: 'INR',
          currencyPrecision: 2,
        ),
        sourceDate: DateTime(2026, 11, 26),
        sourceDatePrecision: LedgerEntryDatePrecision.calendarDate,
        merchantLabel: _purchaseMerchant,
        provenance: const LedgerEntryProvenance(source: LedgerEntrySource.manual),
      ),
    );

    await tester.pumpWidget(RepaintBoundary(
      key: _previewKey,
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF059669)),
          useMaterial3: true,
          fontFamily: 'PreviewSans',
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('Expense Log')),
          body: Builder(builder: (context) => ListTile(
            title: const Text(_purchaseMerchant),
            subtitle: const Text('Refund'),
            trailing: const Text('\u20b9129.47'),
            onTap: () => showTransactionDetailsSheet(context, refund),
          )),
        ),
      ),
    ));

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    Future<void> capture(String name) => expectLater(
      find.byKey(_previewKey), matchesGoldenFile('goldens/$name.png'),
    );

    final refundRow = find.byWidgetPredicate(
      (widget) => widget is ListTile && widget.trailing is Text,
    );
    await tap(refundRow);
    final linkButton = find.widgetWithText(OutlinedButton, 'Link refund');
    await tester.ensureVisible(linkButton);
    await tester.pumpAndSettle();
    await capture('refund-review');

    await tap(linkButton);
    final picker = find.byType(AlertDialog);
    expect(find.text('Choose refund target'), findsOneWidget);
    expect(find.textContaining('Available: \u20b9689.45'), findsOneWidget);
    expect(find.textContaining('Available: \u20b9185.75'), findsOneWidget);
    await tap(find.descendant(of: picker, matching: find.text(_purchaseMerchant)));
    await capture('refund-target-picker');
    await tap(find.widgetWithText(FilledButton, 'Link refund'));
    expect(database.links.single['expense_entry_id'], _purchaseId);

    await tap(refundRow);
    await tester.ensureVisible(find.text('Unlink refund'));
    await tester.pumpAndSettle();
    expect(find.text('Linked refund target'), findsOneWidget);
    await capture('refund-linked-details');
  }, skip: materialIconFont == null);
}

Future<void> _loadFont(String family, String path) async {
  final font = await File(path).readAsBytes();
  await (FontLoader(family)..addFont(Future.value(font.buffer.asByteData()))).load();
}

class _PreviewRefundDatabase {
  final links = <Map<String, Object?>>[];
  final entries = [
    _entry(_refundId, _purchaseMerchant, _amount, 'refund', '2026-11-26'),
    _entry(_purchaseId, _purchaseMerchant, -68945, 'expense', '2026-11-18'),
    _entry(_paymentId, 'Harbor Card Payment', -98100, 'transfer', '2026-11-22'),
  ];
  var _nextTransaction = 0;

  void install() {
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = List<Object?>.from(args?['arguments'] as List? ?? const []);
      switch (call.method) {
        case 'getDatabasesPath':
          return '/sample';
        case 'openDatabase':
          return {'id': 1};
        case 'execute':
          if (sql.startsWith('BEGIN')) return {'transactionId': ++_nextTransaction};
          return null;
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM ledger_payment_components AS component')) {
            return [{
              'entry_id': _paymentId,
              'kind': 'fee',
              'minor_units': -18575,
              'effective_minor_units': -98100,
              'effective_currency_code': 'INR',
              'effective_currency_precision': 2,
            }];
          }
          if (sql.contains('FROM ledger_entries')) {
            return entries.where((row) => values.isEmpty || values.contains(row['id'])).toList();
          }
          if (sql.contains('FROM ledger_refund_links')) {
            return links.where((row) {
              if (values.isEmpty) return true;
              if (sql.contains('refund_entry_id = ?')) return row['refund_entry_id'] == values.first;
              return row['expense_entry_id'] == values.first;
            }).toList();
          }
          return <Map<String, Object?>>[];
        case 'insert':
          if (sql.contains('INTO ledger_refund_links')) {
            links.add({
              'refund_entry_id': values[0],
              'expense_entry_id': values[1],
              'component_kind': values.length > 2 ? values[2] : null,
            });
            return 1;
          }
      }
      throw StateError('Unexpected preview database operation: ${call.method}');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      databaseFactory = previousFactory;
    });
  }
}

Map<String, Object?> _entry(
  String id, String merchant, int minorUnits, String treatment, String date,
) => {
  'id': id,
  'merchant_label': merchant,
  'minor_units': minorUnits,
  'currency_code': 'INR',
  'currency_precision': 2,
  'selected_treatment': treatment,
  'source': 'manual',
  'source_date': date,
  'source_date_precision': 'calendarDate',
  'needs_review': 0,
  'possible_duplicate': 0,
};
