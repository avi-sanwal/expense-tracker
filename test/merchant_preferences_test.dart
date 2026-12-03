import 'package:expense_log_app/core/db/app_database.dart';
import 'package:expense_log_app/models/app_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('lookup and sharing choices persist independently with unset preserved', () async {
    final previousFactory = databaseFactoryOrNull;
    databaseFactory = databaseFactorySqflitePlugin;
    const channel = MethodChannel('com.tekartik.sqflite');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final row = <String, Object?>{'id': 1, 'setup_completed': 0, 'setup_step': 'welcome',
      'assistance_choice': null, 'telemetry_endpoint': null, 'merchant_lookup_choice': null,
      'merchant_share_choice': null};
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final sql = args?['sql'] as String? ?? '';
      final values = (args?['arguments'] as List<Object?>?) ?? [];
      switch (call.method) {
        case 'getDatabasesPath': return '/sample';
        case 'openDatabase': return {'id': 1};
        case 'query':
          if (sql == 'PRAGMA user_version') return [{'user_version': 1}];
          if (sql.contains('FROM app_preferences')) return [Map<String, Object?>.from(row)];
          throw StateError('Unexpected query');
        case 'execute': return null;
        case 'update':
          final update = RegExp(r'SET (merchant_(?:lookup|share)_choice) = (\?|NULL)', caseSensitive: false).firstMatch(sql);
          if (update == null) throw StateError('Unexpected update');
          final isNull = update.group(2) == 'NULL';
          if (values.length != (isNull ? 1 : 2) || values.last != 1) throw StateError('Unexpected update');
          row[update.group(1)!] = isNull ? null : values.first;
          return 1;
        default: throw StateError('Unexpected database call');
      }
    });
    addTearDown(() { messenger.setMockMethodCallHandler(channel, null); databaseFactory = previousFactory; });
    final db = AppDatabase.instance;
    var prefs = await db.getAppPreferences();
    expect(prefs.merchantLookupChoice, isNull);
    expect(prefs.merchantShareChoice, isNull);
    await db.setMerchantLookupChoice(MerchantChoice.allow);
    prefs = await db.getAppPreferences();
    expect(prefs.merchantLookupChoice, MerchantChoice.allow);
    expect(prefs.merchantShareChoice, isNull);
    await db.setMerchantShareChoice(MerchantChoice.skip);
    prefs = await db.getAppPreferences();
    expect(prefs.merchantLookupChoice, MerchantChoice.allow);
    expect(prefs.merchantShareChoice, MerchantChoice.skip);
    await db.setMerchantLookupChoice(null);
    prefs = await db.getAppPreferences();
    expect(prefs.merchantLookupChoice, isNull);
    expect(prefs.merchantShareChoice, MerchantChoice.skip);
  });
}
