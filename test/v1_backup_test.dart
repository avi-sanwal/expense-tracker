import 'dart:convert';

import 'package:expense_log_app/models/v1_backup.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> sampleBackup() => {
  'format': 'expense-log-v1',
  'version': 1,
  'targets': {'monthly': 25000, 'yearly': 300000},
  'categories': [
    {'id': 'cat-1', 'name': 'Music lessons', 'primary_label': 'Family',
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
      'selected_treatment': 'expense', 'selected_category_id': 'cat-1',
      'needs_review': false, 'possible_duplicate': false,
      'confirmed_amount': null, 'confirmed_report_date': null},
  ],
  'duplicate_reviews': <Object?>[],
  'transfers': <Object?>[],
  'payment_components': <Object?>[],
  'refund_links': <Object?>[],
  'user_rules': <String, Object?>{},
  'model_rules': <String, Object?>{},
};

Future<V1Backup> readBackup(Map<String, Object?> value) =>
    V1Backup.read(Stream.value(utf8.encode(jsonEncode(value))));

void main() {
  test('round trips exact signed money and local graph without precision loss', () async {
    final backup = await readBackup(sampleBackup());
    final restored = jsonDecode(backup.encode()) as Map<String, dynamic>;
    final entries = restored['entries'] as List<dynamic>;
    expect(entries.single['amount']['minor_units'], '-9007199254740993');
    expect(restored['accounts'].single['suffix'], '1234');
    expect(restored['categories'].single['name'], 'Music lessons');
  });

  test('rejects legacy versions, extra private fields, and dangling identities', () async {
    final legacy = sampleBackup()..['version'] = 2;
    await expectLater(readBackup(legacy), throwsFormatException);
    final raw = sampleBackup()..['raw_notification'] = 'sample';
    await expectLater(readBackup(raw), throwsFormatException);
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
}
