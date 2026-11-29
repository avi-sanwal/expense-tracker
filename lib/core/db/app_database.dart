import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../../models/transaction_item.dart';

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
    _db = await openDatabase(path, version: 2, onCreate: _onCreate, onUpgrade: _onUpgrade);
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

    await db.execute('''
      CREATE TABLE analytics_queue (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        keyword_token TEXT NOT NULL,
        predicted_category TEXT NOT NULL,
        corrected_category TEXT NOT NULL,
        timestamp TEXT NOT NULL,
        transaction_id INTEGER
      )
    ''');

    await db.execute('''
      CREATE UNIQUE INDEX analytics_queue_transaction_id_idx
      ON analytics_queue(transaction_id) WHERE transaction_id IS NOT NULL
    ''');

    await db.insert('targets', {'id': 1, 'monthly_limit': 25000.0, 'yearly_limit': 300000.0});
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('ALTER TABLE transactions ADD COLUMN possible_duplicate INTEGER NOT NULL DEFAULT 0');
      await db.execute('ALTER TABLE analytics_queue ADD COLUMN transaction_id INTEGER');
      await db.execute('''
        CREATE UNIQUE INDEX analytics_queue_transaction_id_idx
        ON analytics_queue(transaction_id) WHERE transaction_id IS NOT NULL
      ''');
    }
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
    final db = await database;
    final start = date.subtract(Duration(days: days)).toIso8601String();
    final end = date.add(Duration(days: days)).toIso8601String();
    final rows = await db.query(
      'transactions',
      where: 'amount = ? AND timestamp BETWEEN ? AND ?',
      whereArgs: [amount, start, end],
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
        await transaction.insert('transactions', item.toMap());
      }
    });
  }

  Future<List<TransactionItem>> getAllTransactions() async {
    final db = await database;
    final rows = await db.query('transactions', orderBy: 'timestamp DESC');
    return rows.map(TransactionItem.fromMap).toList();
  }

  Future<void> deleteTransaction(int id) async {
    final db = await database;
    await db.transaction((transaction) async {
      await transaction.delete('transactions', where: 'id = ?', whereArgs: [id]);
      await transaction.delete('analytics_queue', where: 'transaction_id = ?', whereArgs: [id]);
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

  Future<void> updateTransactionCategory({
    required int id,
    required String newCategory,
    required String autoCategory,
    required String? scrubbedToken,
  }) async {
    final db = await database;
    await db.transaction((transaction) async {
      final rows = await transaction.query(
        'transactions',
        columns: ['final_category'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('Transaction $id not found');
      }
      final previousCategory = rows.single['final_category'] as String;
      await transaction.update(
        'transactions',
        {
          'final_category': newCategory,
          'is_corrected': newCategory != autoCategory ? 1 : 0,
          'needs_review': 0,
        },
        where: 'id = ?',
        whereArgs: [id],
      );

      if (previousCategory != newCategory || newCategory == autoCategory) {
        await transaction.delete(
          'analytics_queue',
          where: 'transaction_id = ?',
          whereArgs: [id],
        );
      }

      if (previousCategory != newCategory &&
          newCategory != autoCategory &&
          scrubbedToken != null &&
          scrubbedToken.isNotEmpty) {
        await transaction.insert('analytics_queue', {
          'transaction_id': id,
          'keyword_token': scrubbedToken,
          'predicted_category': autoCategory,
          'corrected_category': newCategory,
          'timestamp': DateTime.now().toIso8601String(),
        });
      }
    });
  }

  Future<void> saveLearnedRule(String keyword, String category) async {
    if (keyword.isEmpty) return;
    final db = await database;
    await db.insert(
      'learned_rules',
      {'keyword': keyword, 'category': category, 'updated_at': DateTime.now().toIso8601String()},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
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

  Future<List<AnalyticsEvent>> getQueuedAnalytics() async {
    final db = await database;
    final rows = await db.query('analytics_queue', orderBy: 'id ASC');
    return rows
        .map((r) => AnalyticsEvent(
              id: r['id'] as int?,
              transactionId: r['transaction_id'] as int?,
              keywordToken: r['keyword_token'] as String,
              predictedCategory: r['predicted_category'] as String,
              correctedCategory: r['corrected_category'] as String,
              timestamp: r['timestamp'] as String,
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
    final txs = await getAllTransactions();
    final rules = await getLearnedRules();
    final targets = await getTargets();
    return const JsonEncoder.withIndent('  ').convert({
      'exported_at': DateTime.now().toIso8601String(),
      'targets': targets,
      'learned_rules': rules,
      'transactions': txs.map((t) => t.toMap()).toList(),
    });
  }
}
