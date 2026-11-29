import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../../models/app_preferences.dart';
import '../../models/local_backup.dart';
import '../../models/transaction_item.dart';
import '../telemetry_config.dart';

class DuplicateCandidateUnavailableException implements Exception {
  const DuplicateCandidateUnavailableException();

  @override
  String toString() => 'Duplicate candidate is no longer available.';
}

class AppDatabase {
  static final AppDatabase instance = AppDatabase._init();
  static Database? _db;

  AppDatabase._init();

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'expense_log_v1.db');
    _db = await openDatabase(path, version: 3, onCreate: _onCreate, onUpgrade: _onUpgrade);
    return _db!;
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        amount REAL NOT NULL,
        type TEXT NOT NULL,
        merchant TEXT NOT NULL,
        source TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        auto_category TEXT NOT NULL,
        final_category TEXT NOT NULL,
        is_corrected INTEGER NOT NULL DEFAULT 0,
        needs_review INTEGER NOT NULL DEFAULT 0,
        possible_duplicate INTEGER NOT NULL DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE learned_rules (
        keyword TEXT PRIMARY KEY,
        category TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE targets (
        id INTEGER PRIMARY KEY,
        monthly_limit REAL NOT NULL,
        yearly_limit REAL NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE bank_templates (
        bank_name TEXT PRIMARY KEY,
        date_col TEXT NOT NULL,
        desc_col TEXT NOT NULL,
        debit_col TEXT NOT NULL,
        credit_col TEXT
      )
    ''');

    await _createAnalyticsQueue(db);
    await _createAppPreferences(db, setupCompleted: false);

    await db.insert('targets', {'id': 1, 'monthly_limit': 25000.0, 'yearly_limit': 300000.0});
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE transactions ADD COLUMN possible_duplicate INTEGER NOT NULL DEFAULT 0');
    }
    if (oldVersion < 3) {
      // Corrections collected before opt-in must not enter the new queue.
      await db.execute('DROP TABLE analytics_queue');
      await _createAnalyticsQueue(db);
      await _createAppPreferences(db, setupCompleted: true);
    }
  }

  Future<void> _createAnalyticsQueue(Database db) async {
    await db.execute('''
      CREATE TABLE analytics_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        transaction_id INTEGER NOT NULL UNIQUE,
        predicted_category TEXT NOT NULL,
        corrected_category TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createAppPreferences(Database db, {required bool setupCompleted}) async {
    await db.execute('''
      CREATE TABLE app_preferences (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        setup_completed INTEGER NOT NULL CHECK (setup_completed IN (0, 1)),
        telemetry_endpoint TEXT
      )
    ''');
    await db.insert('app_preferences', {'id': 1, 'setup_completed': setupCompleted ? 1 : 0});
  }

  Future<Map<String, Object?>> _preferencesRow(DatabaseExecutor db) async {
    final rows = await db.query('app_preferences', where: 'id = 1');
    return rows.single;
  }

  Future<AppPreferences> getAppPreferences() async {
    final row = await _preferencesRow(await database);
    final endpoint = TelemetryConfig.endpoint;
    return AppPreferences(
      setupCompleted: row['setup_completed'] == 1,
      telemetryEnabled: endpoint != null && row['telemetry_endpoint'] == endpoint.toString(),
    );
  }

  String? _requestedTelemetryEndpoint(bool enabled) {
    if (!enabled) return null;
    final endpoint = TelemetryConfig.endpoint;
    if (endpoint == null) throw StateError('This build does not have a telemetry endpoint.');
    return endpoint.toString();
  }

  Future<void> _storeTelemetryConsent(
    DatabaseExecutor db,
    String? endpoint, {
    bool finishSetup = false,
  }) async {
    final row = await _preferencesRow(db);
    if (endpoint == null || row['telemetry_endpoint'] != endpoint) {
      await db.delete('analytics_queue');
    }
    await db.update('app_preferences', {
      'telemetry_endpoint': endpoint,
      if (finishSetup) 'setup_completed': 1,
    }, where: 'id = 1');
  }

  Future<void> finishSetup({
    required double monthlyLimit,
    required double yearlyLimit,
    required bool telemetryEnabled,
  }) async {
    if (!monthlyLimit.isFinite || monthlyLimit <= 0 ||
        !yearlyLimit.isFinite || yearlyLimit <= 0) {
      throw ArgumentError('Spending limits must be finite positive amounts.');
    }
    final endpoint = _requestedTelemetryEndpoint(telemetryEnabled);
    final db = await database;
    await db.transaction((transaction) async {
      await transaction.update('targets', {
        'monthly_limit': monthlyLimit,
        'yearly_limit': yearlyLimit,
      }, where: 'id = 1');
      await _storeTelemetryConsent(transaction, endpoint, finishSetup: true);
    });
  }

  Future<void> setTelemetryEnabled(bool enabled) async {
    final endpoint = _requestedTelemetryEndpoint(enabled);
    final db = await database;
    await db.transaction((transaction) => _storeTelemetryConsent(transaction, endpoint));
  }

  Future<bool> insertAlertWithPossibleDuplicate(TransactionItem item) async {
    final db = await database;
    final start = item.timestamp.subtract(const Duration(minutes: 5)).toIso8601String();
    final end = item.timestamp.add(const Duration(minutes: 5)).toIso8601String();
    return db.transaction((transaction) async {
      final rows = await transaction.query(
        'transactions',
        columns: ['id'],
        where: 'amount = ? AND timestamp BETWEEN ? AND ?',
        whereArgs: [item.amount, start, end],
        limit: 1,
      );
      final possibleDuplicate = rows.isNotEmpty;
      await transaction.insert(
        'transactions',
        item.copyWith(possibleDuplicate: item.possibleDuplicate || possibleDuplicate).toMap(),
      );
      return possibleDuplicate;
    });
  }

  Future<bool> isDuplicateWithinDays(double amount, DateTime date, {int days = 2}) async {
    return _isDuplicateWithinDays(await database, amount, date, days);
  }

  Future<bool> _isDuplicateWithinDays(
    DatabaseExecutor db,
    double amount,
    DateTime date,
    int days,
  ) async {
    final start = date.subtract(Duration(days: days)).toIso8601String();
    final end = date.add(Duration(days: days)).toIso8601String();
    final rows = await db.query(
      'transactions',
      columns: ['id'],
      where: 'amount = ? AND timestamp BETWEEN ? AND ?',
      whereArgs: [amount, start, end],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<int> insertTransaction(TransactionItem item) async {
    final db = await database;
    return db.insert('transactions', item.toMap());
  }

  Future<void> insertImportedTransactions(List<TransactionItem> items) async {
    final db = await database;
    await db.transaction((transaction) async {
      for (final item in items) {
        if (!item.possibleDuplicate &&
            await _isDuplicateWithinDays(transaction, item.amount, item.timestamp, 2)) {
          throw const StatementPreviewChangedException();
        }
      }
      for (final item in items) {
        await transaction.insert('transactions', item.toMap());
      }
    });
  }

  Future<List<TransactionItem>> getAllTransactions() async {
    final db = await database;
    final rows = await db.query('transactions', orderBy: 'timestamp DESC');
    return rows.map(TransactionItem.fromMap).toList();
  }

  Future<void> deleteTransaction(TransactionItem original) async {
    final db = await database;
    final snapshot = original.toMap();
    await db.transaction((transaction) async {
      final deleted = await transaction.delete(
        'transactions',
        where: _matchTransaction(snapshot),
        whereArgs: snapshot.values.toList(),
      );
      if (deleted != 1) throw const TransactionChangedException();
      await transaction.delete(
        'analytics_queue',
        where: 'transaction_id = ?',
        whereArgs: [original.id],
      );
    });
  }

  Future<void> keepPossibleDuplicate(int id) async {
    final db = await database;
    final updated = await db.update(
      'transactions',
      {'possible_duplicate': 0},
      where: 'id = ? AND possible_duplicate = 1',
      whereArgs: [id],
    );
    if (updated != 1) throw const DuplicateCandidateUnavailableException();
  }

  Future<void> deletePossibleDuplicate(int id) async {
    final db = await database;
    await db.transaction((transaction) async {
      final deleted = await transaction.delete(
        'transactions',
        where: 'id = ? AND possible_duplicate = 1',
        whereArgs: [id],
      );
      if (deleted != 1) throw const DuplicateCandidateUnavailableException();
      await transaction.delete('analytics_queue', where: 'transaction_id = ?', whereArgs: [id]);
    });
  }

  String _matchTransaction(Map<String, dynamic> snapshot) =>
      snapshot.keys.map((column) => '$column = ?').join(' AND ');

  Future<void> updateTransaction({
    required TransactionItem original,
    required TransactionItem edited,
    String? learnedKeyword,
  }) async {
    final db = await database;
    final snapshot = original.toMap();
    await db.transaction((transaction) async {
      final updated = await transaction.update(
        'transactions',
        edited.toMap()..remove('id'),
        where: _matchTransaction(snapshot),
        whereArgs: snapshot.values.toList(),
      );
      if (updated != 1) throw const TransactionChangedException();

      final now = DateTime.now().toIso8601String();
      if (learnedKeyword != null && learnedKeyword.isNotEmpty) {
        await transaction.insert(
          'learned_rules',
          {'keyword': learnedKeyword, 'category': edited.finalCategory, 'updated_at': now},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      final categoryChanged = edited.finalCategory != original.finalCategory;
      final correction = edited.finalCategory != original.autoCategory;
      if (categoryChanged || !correction) {
        await transaction.delete(
          'analytics_queue',
          where: 'transaction_id = ?',
          whereArgs: [original.id],
        );
      }
      final endpoint = TelemetryConfig.endpoint;
      if (categoryChanged && correction && endpoint != null &&
          (await _preferencesRow(transaction))['telemetry_endpoint'] == endpoint.toString()) {
        await transaction.insert('analytics_queue', {
          'transaction_id': original.id,
          'predicted_category': original.autoCategory,
          'corrected_category': edited.finalCategory,
        });
      }
    });
  }

  Future<Map<String, String>> getLearnedRules() async {
    final db = await database;
    final rows = await db.query('learned_rules');
    return {for (final r in rows) r['keyword'] as String: r['category'] as String};
  }

  Future<void> saveBankTemplate(BankTemplate template) async {
    final db = await database;
    await db.insert('bank_templates', template.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<BankTemplate>> getBankTemplates() async {
    final db = await database;
    final rows = await db.query('bank_templates');
    return rows.map(BankTemplate.fromMap).toList();
  }

  Future<List<AnalyticsEvent>> getQueuedAnalytics({int? limit}) async {
    final db = await database;
    final rows = await db.query('analytics_queue', orderBy: 'id ASC', limit: limit);
    return rows
        .map((r) => AnalyticsEvent(
              id: r['id'] as int,
              predictedCategory: r['predicted_category'] as String,
              correctedCategory: r['corrected_category'] as String,
            ))
        .toList();
  }

  Future<void> clearAnalyticsQueue(List<int> ids) async {
    if (ids.isEmpty) return;
    final db = await database;
    final placeholders = List.filled(ids.length, '?').join(',');
    await db.delete('analytics_queue', where: 'id IN ($placeholders)', whereArgs: ids);
  }

  Future<Map<String, double>> getTargets() async {
    final db = await database;
    final rows = await db.query('targets', where: 'id = 1');
    if (rows.isEmpty) return {'monthly': 25000.0, 'yearly': 300000.0};
    return {
      'monthly': (rows.first['monthly_limit'] as num).toDouble(),
      'yearly': (rows.first['yearly_limit'] as num).toDouble(),
    };
  }

  Future<void> updateTargets(double monthly, double yearly) async {
    final db = await database;
    await db.update('targets', {'monthly_limit': monthly, 'yearly_limit': yearly}, where: 'id = 1');
  }

  Future<String> exportAsJson() async {
    final db = await database;
    return db.transaction((snapshot) async {
      final transactions = await snapshot.query('transactions', orderBy: 'timestamp DESC');
      final rules = await snapshot.query('learned_rules');
      final targets = await snapshot.query('targets', where: 'id = 1');
      final target = targets.single;
      return LocalBackup.encode(
        exportedAt: DateTime.now().toUtc(),
        targets: {
          'monthly': (target['monthly_limit'] as num).toDouble(),
          'yearly': (target['yearly_limit'] as num).toDouble(),
        },
        learnedRules: {
          for (final row in rules)
            row['keyword'] as String: row['category'] as String,
        },
        transactions: transactions.map(TransactionItem.fromMap).toList(),
      );
    });
  }

  Future<void> replaceFromBackup(LocalBackup backup) async {
    final db = await database;
    await db.transaction((transaction) async {
      final batch = transaction.batch();
      batch.delete('transactions');
      batch.delete('learned_rules');
      batch.delete('analytics_queue', where: 'transaction_id IS NOT NULL');
      for (final item in backup.transactions) {
        batch.insert('transactions', item.toMap());
      }
      final updatedAt = DateTime.now().toIso8601String();
      for (final rule in backup.learnedRules.entries) {
        batch.insert('learned_rules', {
          'keyword': rule.key,
          'category': rule.value,
          'updated_at': updatedAt,
        });
      }
      batch.insert('targets', {
        'id': 1,
        'monthly_limit': backup.monthlyLimit,
        'yearly_limit': backup.yearlyLimit,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await batch.commit(noResult: true);
    });
  }
}

class TransactionChangedException implements Exception {
  const TransactionChangedException();
}

class StatementPreviewChangedException implements Exception {
  const StatementPreviewChangedException();
}
