import 'dart:convert';
import 'dart:typed_data';
import 'package:csv/csv.dart';
import 'package:excel_ce/excel_ce.dart';
import '../../core/calendar_date.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../core/privacy/metadata.dart';
import '../../models/transaction_item.dart';
import '../../models/inr_paise_parser.dart';
import '../../models/ledger_entry.dart';
import '../categorisation/heuristic_categoriser.dart';

enum StatementDirection { debit, credit }

class StatementEvidence {
  const StatementEvidence._({
    this.amountMinorUnits,
    this.direction,
    this.currency,
    this.sourceDate,
    this.eventInstant,
    this.sourceDatePrecision,
    this.impsRrn,
  });

  final int? amountMinorUnits;
  final StatementDirection? direction;
  final String? currency;
  /// A UTC date value representing the calendar day in the source, not an instant.
  final DateTime? sourceDate;
  final DateTime? eventInstant;
  final LedgerEntryDatePrecision? sourceDatePrecision;
  final String? impsRrn;

  factory StatementEvidence.fromMappedFields({
    required String date,
    required String debit,
    required String? credit,
    required bool hasDistinctCreditColumn,
    required bool debitColumnIsExplicit,
    String? currency,
    String? productType,
    String? rrn,
  }) {
    int? amount;
    StatementDirection? direction;
    if (currency == 'INR' && (!hasDistinctCreditColumn || credit != null)) {
      final debitText = debit.trim();
      final creditText = credit?.trim() ?? '';
      final debitValue = debitText.isEmpty ? 0 : _parseStatementRupees(debitText);
      final creditValue = creditText.isEmpty ? 0 : _parseStatementRupees(creditText);
      if (debitValue != null && creditValue != null &&
          debitValue >= 0 && creditValue >= 0 &&
          !debitText.startsWith('-') && !creditText.startsWith('-')) {
        if (debitValue > 0 && creditValue == 0 &&
            (hasDistinctCreditColumn || debitColumnIsExplicit)) {
          amount = -debitValue;
          direction = StatementDirection.debit;
        } else if (creditValue > 0 && debitValue == 0 && hasDistinctCreditColumn) {
          amount = creditValue;
          direction = StatementDirection.credit;
        }
      }
    }

    DateTime? sourceDate;
    DateTime? instant;
    LedgerEntryDatePrecision? precision;
    final cleaned = date.trim();
    final dateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(cleaned) ||
        RegExp(r'^\d{1,2}[-/]\d{1,2}[-/]\d{2,4}$').hasMatch(cleaned);
    final timestamp = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})[Tt ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,6}))?)?([Zz]|[+-]\d{2}:\d{2})$',
    ).firstMatch(cleaned);
    if (dateOnly) {
      try {
        final parsed = StatementImporter.parseStrictDate(cleaned);
        sourceDate = DateTime.utc(parsed.year, parsed.month, parsed.day);
        precision = LedgerEntryDatePrecision.calendarDate;
      } on FormatException {
        // Invalid source dates do not become evidence.
      }
    } else if (timestamp != null && hasValidIsoCalendarDate(cleaned)) {
      final parsed = DateTime.tryParse(cleaned);
      final zone = timestamp.group(8)!;
      final hours = zone.toLowerCase() == 'z' ? 0 : int.parse(zone.substring(1, 3));
      final minutes = zone.toLowerCase() == 'z' ? 0 : int.parse(zone.substring(4, 6));
      final hourOfDay = int.parse(timestamp.group(4)!);
      final minuteOfHour = int.parse(timestamp.group(5)!);
      final secondOfMinute = int.tryParse(timestamp.group(6) ?? '0')!;
      if (parsed != null && hours <= 23 && minutes <= 59 &&
          hourOfDay <= 23 && minuteOfHour <= 59 && secondOfMinute <= 59) {
        sourceDate = DateTime.utc(int.parse(timestamp.group(1)!),
            int.parse(timestamp.group(2)!), int.parse(timestamp.group(3)!));
        instant = parsed.toUtc();
        precision = LedgerEntryDatePrecision.instant;
      }
    }
    return StatementEvidence._(
      amountMinorUnits: amount, direction: direction,
      currency: amount == null ? null : 'INR', sourceDate: sourceDate,
      eventInstant: instant, sourceDatePrecision: precision,
      impsRrn: productType?.trim().toUpperCase() == 'IMPS' &&
          rrn != null && RegExp(r'^[0-9]{12}$').hasMatch(rrn.trim())
          ? rrn.trim() : null,
    );
  }
}

int? _parseStatementRupees(String value) {
  if (!value.contains(',')) return parseRupeesToPaise(value);
  final grouped = RegExp(
    r'^[+]?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,2}(?:,[0-9]{2})+,[0-9]{3})(?:\.[0-9]*)?$',
  );
  if (!grouped.hasMatch(value)) return null;
  return parseRupeesToPaise(value.replaceAll(',', ''));
}

class ImportPreviewRow {
  final TransactionItem item;
  final StatementEvidence? evidence;

  const ImportPreviewRow({required this.item, this.evidence});

  bool get isLikelyDuplicate => item.possibleDuplicate;
}

class ImportPreviewResult {
  final List<ImportPreviewRow> rows;
  final List<String> skippedReasons;

  const ImportPreviewResult({required this.rows, required this.skippedReasons});
}

class ParsedTable {
  final List<String> headers;
  final List<List<String>> rows;
  final String? accountSuffix;

  const ParsedTable({required this.headers, required this.rows, this.accountSuffix});
}

class LedgerStatementPreview {
  const LedgerStatementPreview({required this.rows, required this.merchantLabels, required this.skippedReasons});
  final List<StatementEvidence> rows;
  final List<String?> merchantLabels;
  final List<String> skippedReasons;
}

class StatementImporter {
  static LedgerStatementPreview buildLedgerPreview({
    required ParsedTable table,
    required BankTemplate template,
    String? evidenceCurrency,
  }) {
    final date = table.headers.indexOf(template.dateCol);
    final description = table.headers.indexOf(template.descCol);
    final debit = table.headers.indexOf(template.debitCol);
    final credit = template.creditCol == null || template.creditCol!.isEmpty
        ? -1 : table.headers.indexOf(template.creditCol!);
    if (date < 0 || description < 0 || debit < 0 ||
        (template.creditCol != null && template.creditCol!.isNotEmpty && credit < 0)) {
      throw const FormatException('Selected Date, Description, or Debit column not found in headers.');
    }
    final columns = [date, description, debit, if (credit >= 0) credit];
    if (columns.toSet().length != columns.length) {
      throw const FormatException('Choose a different statement column for each field.');
    }
    final rows = <StatementEvidence>[];
    final labels = <String?>[];
    final skipped = <String>[];
    final productColumns = <int>[
      for (var i = 0; i < table.headers.length; i++)
        if (table.headers[i].trim().toLowerCase() == 'product type') i,
    ];
    final rrnColumns = <int>[
      for (var i = 0; i < table.headers.length; i++)
        if (table.headers[i].trim().toLowerCase() == 'rrn') i,
    ];
    for (var i = 0; i < table.rows.length; i++) {
      final row = table.rows[i];
      if (row.length <= date || row.length <= description || row.length <= debit) {
        skipped.add('Row ${i + 2}: fewer columns than expected');
        continue;
      }
      if (row[description].trim().isEmpty) {
        skipped.add('Row ${i + 2}: empty description');
        continue;
      }
      rows.add(StatementEvidence.fromMappedFields(
        date: row[date], debit: row[debit],
        credit: credit >= 0 && row.length > credit ? row[credit] : null,
        hasDistinctCreditColumn: credit >= 0,
        debitColumnIsExplicit: RegExp(r'\b(debit|withdrawal)\b', caseSensitive: false)
            .hasMatch(template.debitCol),
        currency: evidenceCurrency,
        productType: productColumns.length == 1 && row.length > productColumns.single
            ? row[productColumns.single] : null,
        rrn: rrnColumns.length == 1 && row.length > rrnColumns.single
            ? row[rrnColumns.single] : null,
      ));
      labels.add(_statementLabel(row[description]));
    }
    return LedgerStatementPreview(rows: rows, merchantLabels: labels, skippedReasons: skipped);
  }

  static String? _statementLabel(String value) {
    if (value.length > 160) return null;
    final label = value.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), '').trim();
    if (label.isEmpty || containsExternalNumber(label) || label.contains('@') ||
        RegExp(r'\b(?:account|acct|card)\b|\ba/c\b', caseSensitive: false).hasMatch(label)) {
      return null;
    }
    return label;
  }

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
          .map((row) {
            final label = row.isEmpty ? '' : row.first?.value?.toString().trim().toLowerCase() ?? '';
            final metadata = label == 'statement account number' || label == 'statement account ending';
            return [for (var i = 0; i < row.length; i++)
              if (metadata && i == 1 && row[i]?.value is! TextCellValue) ''
              else row[i]?.value?.toString().trim() ?? ''];
          })
          .where((r) => r.any((c) => c.isNotEmpty))
          .toList();
      return _parseTableRows(allRows, 'Excel');
    }

    final csvString = utf8.decode(bytes);
    final decoded = csv.decode(csvString);
    final allRows = decoded
        .map((row) => row.map((cell) => cell?.toString().trim() ?? '').toList())
        .where((r) => r.any((c) => c.isNotEmpty))
        .toList();
    return _parseTableRows(allRows, 'CSV');
  }

  static ParsedTable _parseTableRows(List<List<String>> rows, String kind) {
    var start = 0;
    var metadataCount = 0;
    String? suffix;
    while (start < rows.length && rows[start].isNotEmpty) {
      final row = rows[start];
      final label = row.first.trim().toLowerCase();
      if (label != 'statement account number' && label != 'statement account ending') break;
      metadataCount++;
      final value = row.length > 1 ? row[1].trim() : '';
      final validLength = label == 'statement account ending'
          ? value.length == 4 : value.length >= 4 && value.length <= 128;
      if (metadataCount == 1 && validLength &&
          RegExp(r'^[0-9]+$').hasMatch(value) && row.skip(2).every((cell) => cell.isEmpty)) {
        suffix = value.substring(value.length - 4);
      } else {
        suffix = null;
      }
      start++;
    }
    if (rows.length - start < 2) {
      throw FormatException(kind == 'CSV'
          ? 'CSV file must contain a header row and at least one data row.'
          : 'Excel sheet must contain a header row and at least one data row.');
    }
    final dataRows = rows.skip(start + 1).toList();
    AppLogger.info('StatementImporter', 'Parsed ${dataRows.length} $kind rows');
    return ParsedTable(headers: rows[start], rows: dataRows, accountSuffix: suffix);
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

    final iso = DateTime.tryParse(cleaned);
    if (iso != null) {
      if (hasValidIsoCalendarDate(cleaned)) return iso;
      throw const FormatException('Invalid calendar date');
    }

    final dmy = RegExp(r'^(\d{1,2})[-/](\d{1,2})[-/](\d{2,4})$').firstMatch(cleaned);
    if (dmy != null) {
      final d = int.parse(dmy.group(1)!);
      final m = int.parse(dmy.group(2)!);
      var y = int.parse(dmy.group(3)!);
      if (y < 100) y += 2000;
      if (isValidCalendarDate(y, m, d)) {
        return DateTime(y, m, d);
      }
    }
    throw const FormatException('Unrecognized date format');
  }

  static Future<ImportPreviewResult> buildPreview({
    required ParsedTable table,
    required BankTemplate template,
    required String sourceType,
    String? evidenceCurrency,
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
    final columns = [dateIdx, descIdx, debitIdx, if (creditIdx >= 0) creditIdx];
    if (columns.toSet().length != columns.length) {
      throw const FormatException('Choose a different statement column for each field.');
    }

    final db = AppDatabase.instance;
    final rules = await db.getCategoryRules();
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

      final catResult = HeuristicCategoriser.categorize(
        desc,
        rules.userOwned,
        modelGeneratedRules: rules.modelGenerated,
      );
      final finalType = (creditVal > 0 && debitVal == 0 && catResult.type == TransactionType.expense)
          ? TransactionType.refund
          : catResult.type;

      final isDup = await db.isDuplicateWithinDays(amount, date, days: 2);
      preview.add(
        ImportPreviewRow(
          evidence: StatementEvidence.fromMappedFields(
            date: row[dateIdx],
            debit: row[debitIdx],
            credit: creditIdx >= 0 && row.length > creditIdx ? row[creditIdx] : null,
            hasDistinctCreditColumn: creditIdx >= 0,
            debitColumnIsExplicit: RegExp(r'\b(debit|withdrawal)\b', caseSensitive: false)
                .hasMatch(template.debitCol),
            currency: evidenceCurrency,
          ),
          item: TransactionItem(
            amount: amount,
            type: finalType,
            merchant: desc,
            source: sourceType,
            timestamp: date,
            autoCategory: catResult.category,
            finalCategory: catResult.category,
            needsReview: catResult.needsReview,
            possibleDuplicate: isDup,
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
