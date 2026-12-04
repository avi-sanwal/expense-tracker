import 'dart:convert';

import 'package:expense_log_app/models/v1_backup.dart';
import 'package:flutter_test/flutter_test.dart';

const categoryId = 'a2ec940d-2627-4951-9263-65035bd72a84';

Map<String, Object?> sampleBackup() => {
  'format': 'expense-log-v1',
  'version': 1,
  'targets': {'monthly': 25000, 'yearly': 300000},
  'categories': [
    {'id': categoryId, 'name': 'Music lessons', 'primary_label': 'Family',
      'reporting_label_override': null, 'is_builtin': false},
  ],
  'accounts': [
    {'id': 'account-1', 'type': 'bankSavings', 'currency': 'INR',
      'institution': null, 'alias': 'Everyday', 'suffix': '1234'},
  ],
  'instruments': <Object?>[],
  'entries': [
    {'id': 'entry-1', 'amount': {'minor_units': '-9007199254740993',
      'currency_code': 'INR', 'currency_precision': 2},
      'source_date': '2026-12-01', 'source_date_precision': 'calendarDate',
      'source_civil_date': null, 'source': 'manual', 'source_reference': null,
      'source_reference_kind': null, 'captured_at': null,
      'merchant_label': 'Sample shop', 'selected_account_id': 'account-1',
      'selected_treatment': 'expense', 'selected_category_id': categoryId,
      'automatic_category_id': categoryId, 'category_override': true, 'category_needs_review': false,
      'confirmed_savings_counterparty_id': null,
      'needs_review': false, 'possible_duplicate': false,
      'confirmed_amount': null, 'confirmed_report_date': null},
  ],
  'duplicate_reviews': <Object?>[],
  'transfers': <Object?>[],
  'payment_components': <Object?>[],
  'refund_links': <Object?>[],
  'category_rules': [
    {'key': 'Sample Shop', 'account_id': null, 'category_id': categoryId, 'origin': 'userWritten'},
    {'key': 'sample shop', 'account_id': 'account-1', 'category_id': categoryId, 'origin': 'userVerified'},
  ],
};

Future<V1Backup> readBackup(Map<String, Object?> value) =>
    V1Backup.read(Stream.value(utf8.encode(jsonEncode(value))));

void main() {
  test('round trips category review and rejects incompatible states', () async {
    final value = sampleBackup();
    final entry = (value['entries'] as List).single;
    entry['category_override'] = false;
    entry['selected_category_id'] = null;
    entry['category_needs_review'] = true;
    final backup = await readBackup(value);
    expect(backup.entries.single.categoryNeedsReview, isTrue);
    expect((jsonDecode(backup.encode())['entries'] as List).single['category_needs_review'], isTrue);
    entry['category_override'] = true;
    await expectLater(readBackup(value), throwsFormatException);
    entry['category_override'] = false;
    entry['selected_treatment'] = 'transfer';
    await expectLater(readBackup(value), throwsFormatException);
    entry['selected_treatment'] = 'expense';
    entry['category_needs_review'] = 'true';
    await expectLater(readBackup(value), throwsFormatException);
  });
  test('independent concurrent reads return validated backups', () async {
    final first = sampleBackup();
    final second = sampleBackup();
    (second['entries'] as List).single['merchant_label'] = 'Another shop';
    final backups = await Future.wait([readBackup(first), readBackup(second)]);
    expect(backups.first.entries.single.observation.merchantLabel, 'Sample shop');
    expect(backups.last.entries.single.observation.merchantLabel, 'Another shop');
  });

  test('bounds JSON nesting without treating quoted punctuation as structure', () async {
    final value = sampleBackup();
    (value['entries'] as List).single['merchant_label'] = 'Shop [a:b], "branch"';
    expect((await readBackup(value)).entries.single.observation.merchantLabel,
        'Shop [a:b], "branch"');
    final nested = '${List.filled(33, '[').join()}0${List.filled(33, ']').join()}';
    await expectLater(V1Backup.read(Stream.value(utf8.encode(nested))),
        throwsA(isA<FormatException>().having((error) => error.message,
            'message', 'Backup JSON exceeds complexity limit.')));
  });

  test('round trips exact signed money and local graph without precision loss', () async {
    final backup = await readBackup(sampleBackup());
    final restored = jsonDecode(backup.encode()) as Map<String, dynamic>;
    final entries = restored['entries'] as List<dynamic>;
    expect(entries.single['amount']['minor_units'], '-9007199254740993');
    expect(restored['accounts'].single['suffix'], '1234');
    expect(restored['categories'].single['name'], 'Music lessons');
    expect(backup.categoryRules.map((rule) => rule.key), ['sample shop', 'sample shop']);
    expect(backup.entries.single.automaticCategoryId, categoryId);
    expect(backup.entries.single.hasCategoryOverride, isTrue);
    expect(backup.savingsCounterparties, isEmpty);
  });

  test('preserves explicit Uncategorized and validates durable field references', () async {
    final value = sampleBackup();
    final entry = (value['entries'] as List).single;
    entry['selected_category_id'] = null;
    final backup = await readBackup(value);
    expect(backup.entries.single.hasCategoryOverride, isTrue);
    expect(backup.entries.single.userSelectedCategoryId, isNull);
    expect(backup.entries.single.automaticCategoryId, categoryId);

    entry['automatic_category_id'] = 'b2ec940d-2627-4951-9263-65035bd72a84';
    await expectLater(readBackup(value), throwsFormatException);
    entry['automatic_category_id'] = categoryId;
    entry['confirmed_savings_counterparty_id'] = 'missing-account';
    await expectLater(readBackup(value), throwsFormatException);
    entry['confirmed_savings_counterparty_id'] = null;
    entry['category_override'] = false;
    entry['selected_category_id'] = categoryId;
    await expectLater(readBackup(value), throwsFormatException);
  });

  test('validates one-sided savings against actual reviewed transfer accounts', () async {
    final value = sampleBackup();
    (value['accounts'] as List).add({
      'id': 'account-2', 'type': 'investment', 'currency': 'INR',
      'institution': null, 'alias': null, 'suffix': null,
    });
    final entry = (value['entries'] as List).single;
    entry['selected_treatment'] = 'transfer';
    entry['confirmed_savings_counterparty_id'] = 'account-2';
    expect((await readBackup(value)).savingsCounterparties['entry-1'], 'account-2');
    entry['needs_review'] = true;
    await expectLater(readBackup(value), throwsFormatException);
    entry['needs_review'] = false;
    entry['confirmed_savings_counterparty_id'] = 'account-1';
    await expectLater(readBackup(value), throwsFormatException);
    entry['confirmed_savings_counterparty_id'] = 'account-2';
    (value['accounts'] as List).last['currency'] = 'USD';
    await expectLater(readBackup(value), throwsFormatException);
    (value['accounts'] as List).last['currency'] = 'INR';
    entry['source_date'] = null;
    entry['source_date_precision'] = null;
    await expectLater(readBackup(value), throwsFormatException);
    entry['source_date'] = '2026-12-01';
    entry['source_date_precision'] = 'calendarDate';
    entry['possible_duplicate'] = true;
    await expectLater(readBackup(value), throwsFormatException);
  });

  test('rejects invalid category UUIDs, rule references and duplicate normalized slots', () async {
    final uuid = sampleBackup();
    (uuid['categories'] as List).single['id'] = 'cat-1';
    await expectLater(readBackup(uuid), throwsFormatException);
    final dangling = sampleBackup();
    (dangling['category_rules'] as List).singleWhere((row) => row['account_id'] == null)['category_id'] =
        'b2ec940d-2627-4951-9263-65035bd72a84';
    await expectLater(readBackup(dangling), throwsFormatException);
    final missingAccount = sampleBackup();
    (missingAccount['category_rules'] as List).last['account_id'] = 'missing-account';
    await expectLater(readBackup(missingAccount), throwsFormatException);
    final duplicate = sampleBackup();
    (duplicate['category_rules'] as List).add(
      {'key': ' sample  shop ', 'account_id': null, 'category_id': categoryId, 'origin': 'userVerified'},
    );
    await expectLater(readBackup(duplicate), throwsFormatException);
    final legacy = sampleBackup()..['user_rules'] = {'sample': 'Other'};
    await expectLater(readBackup(legacy), throwsFormatException);
  });

  test('accepts only explicitly typed trusted IMPS references', () async {
    final value = sampleBackup();
    final entry = (value['entries'] as List).single;
    entry['source'] = 'statement';
    entry['source_reference'] = '123456789012';
    entry['source_reference_kind'] = 'impsRrn';
    expect((await readBackup(value)).entries.single.observation.provenance.sourceReference, '123456789012');
    entry['source_reference_kind'] = 'unknown';
    await expectLater(readBackup(value), throwsFormatException);
  });

  test('rejects legacy versions, extra private fields, and dangling identities', () async {
    final legacy = sampleBackup()..['version'] = 2;
    await expectLater(readBackup(legacy), throwsFormatException);
    final raw = sampleBackup()..['raw_notification'] = 'sample';
    await expectLater(readBackup(raw), throwsFormatException);
    final missingFields = sampleBackup();
    (missingFields['entries'] as List).single.remove('category_override');
    await expectLater(readBackup(missingFields), throwsFormatException);
    final dangling = sampleBackup();
    (dangling['accounts'] as List).clear();
    await expectLater(readBackup(dangling), throwsFormatException);
  });

  test('rejects full account numbers and unsafe integer encodings', () async {
    final unsafe = sampleBackup();
    (unsafe['accounts'] as List).single['suffix'] = '12345678';
    await expectLater(readBackup(unsafe), throwsFormatException);
    final number = sampleBackup();
    (number['entries'] as List).single['amount']['minor_units'] = -9007199254740993;
    await expectLater(readBackup(number), throwsFormatException);
  });

  test('account and instrument IDs reject external-number-shaped values', () async {
    for (final id in [
      '12345678', '1234-5678', '1234_5678',
      'account_123456789012', 'card-4111111111111111',
      '12345678-1234-1234-1234-123456789012',
    ]) {
      final account = sampleBackup();
      (account['accounts'] as List).single['id'] = id;
      await expectLater(readBackup(account), throwsFormatException);

      final instrument = sampleBackup();
      (instrument['instruments'] as List).add({
        'id': id, 'account_id': 'account-1', 'kind': 'debitCard',
        'institution': null, 'alias': null, 'suffix': '1234',
      });
      await expectLater(readBackup(instrument), throwsFormatException);
    }
    final valid = sampleBackup();
    (valid['instruments'] as List).add({
      'id': '12345678-1234-4234-8234-123456789012', 'account_id': 'account-1',
      'kind': 'debitCard', 'institution': null, 'alias': null, 'suffix': '1234',
    });
    expect((await readBackup(valid)).instruments.single.id,
        '12345678-1234-4234-8234-123456789012');
  });

  test('validates relationship targets and payment component evidence', () async {
    final graph = sampleBackup();
    final entries = graph['entries'] as List;
    final second = Map<String, Object?>.from(entries.single as Map);
    second['id'] = 'entry-2';
    second['amount'] = {'minor_units': '25', 'currency_code': 'INR', 'currency_precision': 2};
    second['selected_treatment'] = 'refund';
    entries.add(second);
    graph['refund_links'] = [{'refund_id': 'entry-2', 'expense_id': 'entry-1', 'component_kind': null}];
    graph['payment_components'] = [
      {'entry_id': 'entry-1', 'kind': 'principal', 'minor_units': '-9007199254740900'},
      {'entry_id': 'entry-1', 'kind': 'fee', 'minor_units': '-50'},
    ];
    final backup = await readBackup(graph);
    expect(backup.refunds.single.expenseId, 'entry-1');
    expect(backup.splits['entry-1']!.unresolvedAmountMinorUnits, BigInt.from(-43));
    (graph['payment_components'] as List).add(
      {'entry_id': 'entry-1', 'kind': 'fee', 'minor_units': '-1'},
    );
    await expectLater(readBackup(graph), throwsFormatException);
  });

  test('rejects oversized streams and unsafe retained metadata', () async {
    await expectLater(
      V1Backup.read(Stream.value(List<int>.filled(V1Backup.maxBytes + 1, 32))),
      throwsFormatException,
    );
    final value = sampleBackup();
    (value['entries'] as List).single['merchant_label'] = 'Account 12345678';
    await expectLater(readBackup(value), throwsFormatException);
  });

  test('malformed JSON and UTF-8 errors do not expose source data', () async {
    const privateValue = 'sample-sensitive-value';
    for (final bytes in [
      utf8.encode('{"note":"$privateValue",'),
      [...utf8.encode(privateValue), 0xff],
    ]) {
      await expectLater(
        V1Backup.read(Stream.value(bytes)),
        throwsA(isA<FormatException>().having(
          (error) => error.toString(), 'message',
          allOf(contains('Invalid backup JSON or UTF-8.'), isNot(contains(privateValue))),
        )),
      );
    }
  });

  test('rejects payment identifiers in metadata without blocking ordinary labels', () async {
    for (final field in ['alias', 'institution']) {
      final account = sampleBackup();
      (account['accounts'] as List).single[field] = 'name@bank';
      await expectLater(readBackup(account), throwsFormatException);
      final instrument = sampleBackup();
      instrument['instruments'] = [
        {'id': 'instrument-1', 'account_id': 'account-1', 'kind': 'debitCard',
          'institution': null, 'alias': null, 'suffix': '1234', field: 'name@bank'},
      ];
      await expectLater(readBackup(instrument), throwsFormatException);
    }
    final entry = sampleBackup();
    (entry['entries'] as List).single['merchant_label'] = 'name@bank';
    await expectLater(readBackup(entry), throwsFormatException);
    final ordinary = sampleBackup();
    (ordinary['accounts'] as List).single['alias'] = 'Coffee @ Home';
    (ordinary['entries'] as List).single['merchant_label'] = 'Coffee @ Home';
    expect((await readBackup(ordinary)).entries.single.observation.merchantLabel, 'Coffee @ Home');
  });
}
