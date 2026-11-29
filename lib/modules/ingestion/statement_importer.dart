import 'dart:convert';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/transaction_item.dart';
import '../categorisation/heuristic_categoriser.dart';

class ImportPreviewRow {
  final TransactionItem item;
  final bool isLikelyDuplicate;

  const ImportPreviewRow({
    required this.item,
    required this.isLikelyDuplicate,
  });
}

class ImportPreviewResult {
  final List<ImportPreviewRow> rows;
  final List<String> skippedReasons;

  const ImportPreviewResult({required this.rows, required this.skippedReasons});
}

class ParsedTable {
  final List<String> headers;
  final List<List<String>> rows;

  const ParsedTable({required this.headers, required this.rows});
}

class StatementImporter {
  /// Parses CSV or XLSX bytes locally; throws FormatException with explicit reason on invalid input.
  static ParsedTable parseFileBytes(Uint8List bytes, String extension) {
    if (bytes.isEmpty) {
      AppLogger.error('StatementImporter', 'Empty file selected');
      throw const FormatException('Selected file is empty (0 bytes).');
    }

    if (extension.toLowerCase() == 'xlsx' || extension.toLowerCase() == 'xls') {
      final excel = Excel.decodeBytes(bytes);
      if (excel.tables.isEmpty) {
        AppLogger.error('StatementImporter', 'Excel workbook has no sheets');
        throw const FormatException('Excel workbook contains no sheets.');
      }
      final sheet = excel.tables.values.first;
      final allRows = sheet.rows
          .map((row) => row.map((cell) => cell?.value?.toString().trim() ?? '').toList())
          .where((r) => r.any((c) => c.isNotEmpty))
          .toList();
      if (allRows.length < 2) {
        throw const FormatException('Excel sheet must contain a header row and at least one data row.');
      }
      AppLogger.info('StatementImporter', 'Parsed ${allRows.length - 1} Excel rows');
      return ParsedTable(headers: allRows.first, rows: allRows.skip(1).toList());
    }

    final csvString = utf8.decode(bytes);
    final decoded = csv.decode(csvString);
    final allRows = decoded
        .map((row) => row.map((cell) => cell?.toString().trim() ?? '').toList())
        .where((r) => r.any((c) => c.isNotEmpty))
        .toList();
    if (allRows.length < 2) {
      throw const FormatException('CSV file must contain a header row and at least one data row.');
    }
    AppLogger.info('StatementImporter', 'Parsed ${allRows.length - 1} CSV rows');
    return ParsedTable(headers: allRows.first, rows: allRows.skip(1).toList());
  }

  static BankTemplate autoDetectTemplate(List<String> headers) {
    String pick(List<String> candidates, String fallback) {
      for (final h in headers) {
        final low = h.toLowerCase();
        if (candidates.any(low.contains)) return h;
      }
      return fallback;
    }

    final first = headers.isNotEmpty ? headers.first : '';
    return BankTemplate(
      bankName: 'Custom Bank',
      dateCol: pick(['txn date', 'date', 'value dt'], first),
      descCol: pick(['narration', 'particulars', 'description', 'remarks'], first),
      debitCol: pick(['debit', 'withdrawal', 'amount'], first),
      creditCol: pick(['credit', 'deposit'], ''),
    );
  }

  /// Parses date strictly—throws FormatException instead of silently falling back to DateTime.now().
  static DateTime parseStrictDate(String raw) {
    final cleaned = raw.trim();

    bool isValidDate(int year, int month, int day) {
      if (month < 1 || month > 12 || day < 1 || day > 31) return false;
      try {
        final date = DateTime.utc(year, month, day);
        return date.year == year && date.month == month && date.day == day;
      } on ArgumentError {
        return false;
      }
    }

    final iso = DateTime.tryParse(cleaned);
    if (iso != null) {
      final parts = RegExp(r'^([+-]?\d{4,6})-?(\d{2})-?(\d{2})').firstMatch(cleaned);
      if (parts != null &&
          isValidDate(int.parse(parts.group(1)!), int.parse(parts.group(2)!), int.parse(parts.group(3)!))) {
        return iso;
      }
      throw FormatException('Invalid calendar date: "$raw"');
    }

    final dmy = RegExp(r'^(\d{1,2})[-/](\d{1,2})[-/](\d{2,4})$').firstMatch(cleaned);
    if (dmy != null) {
      final d = int.parse(dmy.group(1)!);
      final m = int.parse(dmy.group(2)!);
      var y = int.parse(dmy.group(3)!);
      if (y < 100) y += 2000;
      if (isValidDate(y, m, d)) {
        return DateTime(y, m, d);
      }
    }
    throw FormatException('Unrecognized date format: "$raw"');
  }

  static Future<ImportPreviewResult> buildPreview({
    required ParsedTable table,
    required BankTemplate template,
    required String sourceType,
  }) async {
    final dateIdx = table.headers.indexOf(template.dateCol);
    final descIdx = table.headers.indexOf(template.descCol);
    final debitIdx = table.headers.indexOf(template.debitCol);
    final creditIdx = template.creditCol != null && template.creditCol!.isNotEmpty
        ? table.headers.indexOf(template.creditCol!)
        : -1;

    if (dateIdx < 0 || descIdx < 0 || debitIdx < 0) {
      throw const FormatException('Selected Date, Description, or Debit column not found in headers.');
    }

    final db = AppDatabase.instance;
    final rules = await db.getLearnedRules();
    final preview = <ImportPreviewRow>[];
    final skippedReasons = <String>[];

    for (var i = 0; i < table.rows.length; i++) {
      final row = table.rows[i];
      final rowNum = i + 2;
      if (row.length <= dateIdx || row.length <= descIdx || row.length <= debitIdx) {
        skippedReasons.add('Row $rowNum: fewer columns than expected');
        continue;
      }

      final desc = row[descIdx].trim();
      if (desc.isEmpty) {
        skippedReasons.add('Row $rowNum: empty description');
        continue;
      }

      final debitVal = double.tryParse(row[debitIdx].replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0.0;
      final creditVal = (creditIdx >= 0 && row.length > creditIdx)
          ? (double.tryParse(row[creditIdx].replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0.0)
          : 0.0;

      final amount = debitVal > 0 ? debitVal : creditVal;
      if (amount <= 0) {
        skippedReasons.add('Row $rowNum: non-positive or missing amount');
        continue;
      }

      late final DateTime date;
      try {
        date = parseStrictDate(row[dateIdx]);
      } on FormatException catch (e) {
        skippedReasons.add('Row $rowNum: ${e.message}');
        continue;
      }

      final catResult = HeuristicCategoriser.categorize(desc, rules);
      final finalType = (creditVal > 0 && debitVal == 0 && catResult.type == TransactionType.expense)
          ? TransactionType.refund
          : catResult.type;

      final isDup = await db.isDuplicateWithinDays(amount, date, days: 2);
      preview.add(
        ImportPreviewRow(
          isLikelyDuplicate: isDup,
          item: TransactionItem(
            amount: amount,
            type: finalType,
            merchant: desc,
            source: sourceType,
            timestamp: date,
            autoCategory: catResult.category,
            finalCategory: catResult.category,
            needsReview: catResult.needsReview,
          ),
        ),
      );
    }

    if (skippedReasons.isNotEmpty) {
      AppLogger.warn('StatementImporter', 'Skipped ${skippedReasons.length} rows during import preview',
          reason: skippedReasons.take(3).join('; '));
    }

    return ImportPreviewResult(rows: preview, skippedReasons: skippedReasons);
  }
}
