import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/local_id.dart';
import '../../core/logging/app_logger.dart';
import '../../models/account_identity.dart';
import '../../models/ledger_entry.dart';
import '../../models/transaction_item.dart';
import '../../modules/ingestion/ledger_intake.dart';
import '../../modules/ingestion/statement_importer.dart';
import '../../modules/ingestion/statement_reconciliation.dart';
import '../format_ledger_money.dart';

class _StatementPreviewChanged implements Exception {
  const _StatementPreviewChanged(this.matches);
  final Map<String, Set<String>> matches;
}

const _safeFileErrorMessages = <String>{
  'Selected file is empty (0 bytes).',
  'Excel workbook contains no sheets.',
  'Excel sheet must contain a header row and at least one data row.',
  'CSV file must contain a header row and at least one data row.',
};

const _safePreviewErrorMessages = <String>{
  'Selected Date, Description, or Debit column not found in headers.',
  'Choose a different statement column for each field.',
};

class ImportScreen extends StatefulWidget {
  final VoidCallback onImported;
  final VoidCallback? onReviewRequested;

  const ImportScreen({super.key, required this.onImported, this.onReviewRequested});

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  ParsedTable? _table;
  String _dateCol = '';
  String _descCol = '';
  String _debitCol = '';
  String _creditCol = '';
  List<LedgerEntry> _preview = [];
  Map<String, Set<String>> _previewMatches = {};
  List<Account> _accounts = [];
  String? _selectedAccountId;
  AccountSuffixMatchStatus _accountMatchStatus = AccountSuffixMatchStatus.missing;
  bool _currencyInr = false;
  List<String> _skippedReasons = [];
  String? _errorBanner;
  bool _pickingFile = false;
  bool _buildingPreview = false;
  bool _importing = false;
  int _previewGeneration = 0;

  bool get _controlsDisabled => _importing || _pickingFile;

  Future<void> _pickFile() async {
    _previewGeneration++;
    setState(() {
      _pickingFile = true;
      _buildingPreview = false;
    });
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['csv', 'xlsx', 'xls'],
      );
      if (!mounted) return;
      if (file == null) {
        if (_table != null) await _buildPreview();
        return;
      }
      final bytes = await file.readAsBytes();
      if (!mounted) return;

      final ext = (file.extension ?? 'csv').toLowerCase();
      final parsed = StatementImporter.parseFileBytes(bytes, ext);
      final guessed = StatementImporter.autoDetectTemplate(parsed.headers);
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final accounts = await repository.accounts();
      final instruments = parsed.accountSuffix == null
          ? <PaymentInstrument>[] : await repository.instruments();
      final accountMatch = resolveAccountSuffix(parsed.accountSuffix, accounts, instruments);
      if (!mounted) return;
      setState(() {
        _table = parsed;
        _dateCol = guessed.dateCol;
        _descCol = guessed.descCol;
        _debitCol = guessed.debitCol;
        _creditCol = guessed.creditCol ?? '';
        _currencyInr = _hasInrHeader(guessed.debitCol) &&
            (_creditCol.isEmpty || _hasInrHeader(_creditCol));
        _accounts = accounts;
        _selectedAccountId = accountMatch.accountId;
        _accountMatchStatus = accountMatch.status;
        _preview = [];
        _previewMatches = {};
        _skippedReasons = [];
        _errorBanner = null;
      });
      await _buildPreview();
    } on Exception catch (error) {
      AppLogger.error('ImportScreen', 'Statement file load failed');
      if (!mounted) return;
      setState(() {
        _errorBanner = 'Import failed. ${_safeFailureMessage(
          error,
          _safeFileErrorMessages,
          'Could not open or read the selected file. Check the file and try again.',
        )}';
        _table = null;
        _preview = [];
        _skippedReasons = [];
      });
    } finally {
      if (mounted) setState(() => _pickingFile = false);
    }
  }

  Future<void> _buildPreview() async {
    if (_table == null) return;
    final generation = ++_previewGeneration;
    setState(() {
      _buildingPreview = true;
      _preview = [];
      _skippedReasons = [];
      _errorBanner = null;
    });
    try {
      final template = BankTemplate(
        bankName: 'Imported',
        dateCol: _dateCol,
        descCol: _descCol,
        debitCol: _debitCol,
        creditCol: _creditCol.isEmpty ? null : _creditCol,
      );
      final res = StatementImporter.buildLedgerPreview(
        table: _table!,
        template: template,
        evidenceCurrency: _currencyInr ? 'INR' : null,
      );
      final entries = [for (var i = 0; i < res.rows.length; i++)
        statementLedgerEntry(id: newLocalId(), evidence: res.rows[i],
          capturedAt: DateTime.now(), merchantLabel: res.merchantLabels[i]).entry];
      final existing = _selectedAccountId == null ? <LedgerEntry>[] :
          await LedgerRepository(await AppDatabase.instance.database).entries();
      final matches = findPossibleStatementDuplicates(entries, existing, _selectedAccountId);
      if (!mounted || generation != _previewGeneration) return;
      setState(() {
        _preview = entries;
        _previewMatches = matches;
        _skippedReasons = res.skippedReasons;
        _errorBanner = null;
        _buildingPreview = false;
      });
    } on Exception catch (error) {
      AppLogger.error('ImportScreen', 'Preview generation failed');
      if (!mounted || generation != _previewGeneration) return;
      setState(() {
        _errorBanner = 'Preview error: ${_safeFailureMessage(
          error,
          _safePreviewErrorMessages,
          'Could not build the preview. Check your column choices or try another file.',
        )}';
        _buildingPreview = false;
      });
    }
  }

  bool _sameMatches(Map<String, Set<String>> a, Map<String, Set<String>> b) =>
      a.length == b.length && a.entries.every((entry) {
        final other = b[entry.key];
        return other != null && entry.value.length == other.length && other.containsAll(entry.value);
      });

  Future<void> _selectAccount(String? accountId) async {
    final generation = ++_previewGeneration;
    setState(() { _selectedAccountId = accountId; _buildingPreview = true; });
    try {
      final existing = accountId == null ? <LedgerEntry>[] :
          await LedgerRepository(await AppDatabase.instance.database).entries();
      final matches = findPossibleStatementDuplicates(_preview, existing, accountId);
      if (mounted && generation == _previewGeneration) {
        setState(() { _previewMatches = matches; _buildingPreview = false; });
      }
    } on Exception {
      if (mounted && generation == _previewGeneration) {
        setState(() { _buildingPreview = false; _errorBanner = 'Could not check possible duplicates. Try again.'; });
      }
    }
  }

  Future<void> _commitImport() async {
    if (_controlsDisabled || _buildingPreview) return;
    final items = _preview.map((entry) => LedgerEntry(
      id: entry.id, observation: entry.observation,
      userSelectedAccountId: _selectedAccountId,
      needsReview: entry.needsReview,
      possibleDuplicate: _previewMatches.containsKey(entry.id),
    )).toList();
    if (items.isEmpty) return;
    setState(() {
      _importing = true;
      _errorBanner = null;
    });
    try {
      final db = await AppDatabase.instance.database;
      await db.transaction((transaction) async {
        final repository = LedgerRepository.inTransaction(transaction);
        final existing = _selectedAccountId == null ? <LedgerEntry>[] : await repository.entries();
        final matches = findPossibleStatementDuplicates(items, existing, _selectedAccountId);
        if (!_sameMatches(_previewMatches, matches)) throw _StatementPreviewChanged(matches);
        for (final item in items) {
          await repository.insertEntry(item);
          final candidates = matches[item.id];
          if (candidates != null && candidates.length == 1) {
            await repository.recordDuplicateCandidate(candidateEntryId: item.id, originalEntryId: candidates.single);
          }
        }
        await reconcileStatementTransfers(transaction, importedEntryIds: items.map((item) => item.id).toSet());
      });
    } on _StatementPreviewChanged catch (error) {
      if (!mounted) return;
      setState(() { _importing = false; _previewMatches = error.matches; });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('New possible duplicates were found. Review the refreshed preview before importing.'),
      ));
      return;
    } on Exception {
      AppLogger.error('ImportScreen', 'Statement import failed');
      if (!mounted) return;
      setState(() {
        _importing = false;
        _errorBanner = 'Import failed. No transactions were saved.';
      });
      return;
    }
    if (!mounted) return;
    AppLogger.info('ImportScreen', 'Committed ${items.length} imported transactions');
    widget.onImported();
    if (!mounted) return;
    final review = widget.onReviewRequested;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Imported ${items.length} transactions locally.'),
      action: review != null && items.any((item) => item.needsReview || item.possibleDuplicate)
          ? SnackBarAction(label: 'Review', onPressed: review) : null,
    ));
    setState(() {
      _table = null;
      _preview = [];
      _previewMatches = {};
      _skippedReasons = [];
      _importing = false;
    });
  }

  bool _hasInrHeader(String header) =>
      RegExp(r'\bINR\b', caseSensitive: false).hasMatch(header);

  String _safeFailureMessage(
    Object error,
    Set<String> safeFormatMessages,
    String fallback,
  ) {
    if (error is FormatException &&
        safeFormatMessages.contains(error.message)) {
      return error.message;
    }
    return fallback;
  }

  @override
  Widget build(BuildContext context) {
    final ready = _preview;
    final skippedReasons = _skippedReasons;
    final transactionLabel = ready.length == 1 ? 'transaction' : 'transactions';
    final invalidLabel = skippedReasons.length == 1 ? 'row' : 'rows';
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_importing,
      child: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Import bank or card statement', style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        const Text(
          'Import a CSV or Excel workbook on this device. Entries need review after import.',
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _controlsDisabled ? null : _pickFile,
          icon: const Icon(Icons.upload_file),
          label: Text(_pickingFile ? 'Opening file...' : 'Choose CSV or Excel File'),
        ),
        if (_errorBanner != null) ...[
          const SizedBox(height: 12),
          Card(
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_errorBanner!, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
            ),
          ),
        ],
        if (_table != null) ...[
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Column Mapper', style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  _colDropdown('Date Column', _dateCol, _table!.headers, (v) {
                    setState(() => _dateCol = v);
                    _buildPreview();
                  }),
                  _colDropdown('Description Column', _descCol, _table!.headers, (v) {
                    setState(() => _descCol = v);
                    _buildPreview();
                  }),
                  _colDropdown('Debit / Amount Column', _debitCol, _table!.headers, (v) {
                    setState(() => _debitCol = v);
                    _buildPreview();
                  }),
                  _colDropdown(
                    'Credit / Refund Column (optional)',
                    _creditCol,
                    _table!.headers,
                    (v) {
                      setState(() => _creditCol = v);
                      _buildPreview();
                    },
                    optional: true,
                    key: const Key('statement-credit-column'),
                  ),
                  SwitchListTile(
                    title: const Text('Amounts are in INR'),
                    value: _currencyInr,
                    onChanged: _controlsDisabled ? null : (value) {
                      setState(() => _currencyInr = value);
                      _buildPreview();
                    },
                  ),
                  Text(_table!.accountSuffix == null
                      ? 'Last four not detected'
                      : 'Statement account ending ${_table!.accountSuffix}'),
                  if (_accountMatchStatus == AccountSuffixMatchStatus.ambiguous)
                    const Text('Multiple accounts match. Choose an account or leave it unassigned.')
                  else if (_accountMatchStatus == AccountSuffixMatchStatus.unmatched)
                    const Text('No account matches. Choose an account or leave it unassigned.'),
                  DropdownButton<String>(
                    isExpanded: true,
                    value: _selectedAccountId ?? '',
                    onChanged: _controlsDisabled || _buildingPreview ? null : (value) =>
                        _selectAccount(value == '' ? null : value),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('Unassigned')),
                      for (final account in _accounts)
                        DropdownMenuItem(value: account.id, child: Text(
                          '${account.alias ?? account.institution ?? 'Account'} · ${account.type.name}',
                        )),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_buildingPreview)
            const LinearProgressIndicator(semanticsLabel: 'Building statement preview')
          else if (_preview.isNotEmpty || skippedReasons.isNotEmpty) ...[
            Text('Import preview', style: theme.textTheme.titleMedium),
            _previewLink(
              title: '${ready.length} entries to review',
              icon: Icons.check_circle_outline,
              count: ready.length,
              itemBuilder: (_, index) => _previewRow(ready[index]),
            ),
            if (_previewMatches.isNotEmpty)
              Text('${_previewMatches.length} possible duplicate entries require Review.'),
            _previewLink(
              title: '${skippedReasons.length} invalid $invalidLabel',
              icon: Icons.error_outline,
              count: skippedReasons.length,
              itemBuilder: (_, index) => ListTile(title: Text(skippedReasons[index])),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: ready.isEmpty || _controlsDisabled ? null : _commitImport,
              child: Text(_importing ? 'Importing...' : 'Import ${ready.length} $transactionLabel'),
            ),
          ],
        ],
      ],
      ),
    );
  }

  Widget _colDropdown(
    String label,
    String current,
    List<String> headers,
    ValueChanged<String> onChanged, {
    bool optional = false,
    Key? key,
  }) {
    final options = headers.where((header) => header.isNotEmpty).toSet();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          DropdownButton<String>(
            key: key,
            isExpanded: true,
            value: options.contains(current) || (optional && current.isEmpty) ? current : null,
            hint: const Text('Select a column'),
            onChanged: _controlsDisabled
                ? null
                : (value) {
                    if (value != null) onChanged(value);
                  },
            items: [
              if (optional) const DropdownMenuItem(value: '', child: Text('No separate credit column')),
              for (final header in options)
                DropdownMenuItem(value: header, child: Text(header, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _previewRow(LedgerEntry row) {
    final observation = row.observation;
    final day = observation.sourceCivilDate ?? observation.sourceDate;
    final date = day == null ? 'Date unknown' : DateFormat.yMMMd().format(day);
    final amount = observation.amount;
    return ListTile(
      title: Text(observation.merchantLabel ?? 'Statement entry'),
      subtitle: Text('$date · ${_previewMatches.containsKey(row.id) ? 'Possible duplicate · ' : ''}Review'),
      trailing: Text(amount == null ? 'Amount unknown' : formatLedgerMinorUnits(
        BigInt.from(amount.minorUnits),
        (currencyCode: amount.currencyCode, currencyPrecision: amount.currencyPrecision),
      )),
    );
  }

  Widget _previewLink({
    required String title,
    String? subtitle,
    required IconData icon,
    required int count,
    required IndexedWidgetBuilder itemBuilder,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle),
      trailing: count == 0 ? null : const Icon(Icons.chevron_right),
      onTap: count == 0 || _controlsDisabled
          ? null
          : () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                useSafeArea: true,
                builder: (sheetContext) => FractionallySizedBox(
                  heightFactor: 0.8,
                  child: SafeArea(
                    top: false,
                    child: Column(
                      children: [
                        ListTile(
                          title: Text(title, style: Theme.of(sheetContext).textTheme.titleLarge),
                          trailing: IconButton(
                            tooltip: 'Close',
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.of(sheetContext).pop(),
                          ),
                        ),
                        Expanded(child: ListView.builder(itemCount: count, itemBuilder: itemBuilder)),
                      ],
                    ),
                  ),
                ),
              ),
    );
  }
}
