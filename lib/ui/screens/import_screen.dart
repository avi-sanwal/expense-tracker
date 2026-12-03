import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/transaction_item.dart';
import '../../modules/ingestion/statement_importer.dart';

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

  const ImportScreen({super.key, required this.onImported});

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹');
  ParsedTable? _table;
  String _fileExt = 'csv';
  String _dateCol = '';
  String _descCol = '';
  String _debitCol = '';
  String _creditCol = '';
  List<ImportPreviewRow> _preview = [];
  List<String> _skippedReasons = [];
  String? _errorBanner;
  bool _skipDuplicates = false;
  bool _pickingFile = false;
  bool _buildingPreview = false;
  bool _importing = false;
  int _previewGeneration = 0;

  Iterable<ImportPreviewRow> get _importableRows =>
      _preview.where((row) => !_skipDuplicates || !row.isLikelyDuplicate);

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
      setState(() {
        _table = parsed;
        _fileExt = ext;
        _dateCol = guessed.dateCol;
        _descCol = guessed.descCol;
        _debitCol = guessed.debitCol;
        _creditCol = guessed.creditCol ?? '';
        _preview = [];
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
      final res = await StatementImporter.buildPreview(
        table: _table!,
        template: template,
        sourceType: _fileExt == 'csv' ? 'csv' : 'excel',
      );
      if (!mounted || generation != _previewGeneration) return;
      setState(() {
        _preview = res.rows;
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

  Future<void> _commitImport() async {
    if (_controlsDisabled || _buildingPreview) return;
    final items = _importableRows.map((row) => row.item).toList();
    if (items.isEmpty) return;
    setState(() {
      _importing = true;
      _errorBanner = null;
    });
    try {
      await AppDatabase.instance.insertImportedTransactions(items);
    } on StatementPreviewChangedException {
      if (!mounted) return;
      setState(() => _importing = false);
      await _buildPreview();
      if (!mounted || _errorBanner != null) return;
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
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Imported ${items.length} transactions locally.')));
    setState(() {
      _table = null;
      _preview = [];
      _skippedReasons = [];
      _importing = false;
    });
  }

  String _safeFailureMessage(
    Object error,
    Set<String> safeFormatMessages,
    String fallback,
  ) {
    if (error is FormatException &&
        error.message is String &&
        safeFormatMessages.contains(error.message)) {
      return error.message as String;
    }
    return fallback;
  }

  @override
  Widget build(BuildContext context) {
    final likelyDuplicates = _preview.where((row) => row.isLikelyDuplicate).toList();
    final ready = _importableRows.toList();
    final skippedReasons = _skippedReasons;
    final transactionLabel = ready.length == 1 ? 'transaction' : 'transactions';
    final duplicateLabel = likelyDuplicates.length == 1 ? 'duplicate' : 'duplicates';
    final invalidLabel = skippedReasons.length == 1 ? 'row' : 'rows';
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Import bank or card statement', style: theme.textTheme.titleLarge),
        const SizedBox(height: 6),
        const Text(
          'Import a CSV or Excel workbook on this device. Entries with matching amounts within two days are flagged as likely duplicates.',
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
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Skip likely duplicates'),
                    value: _skipDuplicates,
                    onChanged: _controlsDisabled ? null : (v) => setState(() => _skipDuplicates = v),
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
              title: '${ready.length} ready to import',
              icon: Icons.check_circle_outline,
              count: ready.length,
              itemBuilder: (_, index) => _previewRow(ready[index]),
            ),
            _previewLink(
              title: '${likelyDuplicates.length} likely $duplicateLabel',
              subtitle: likelyDuplicates.isEmpty
                  ? null
                  : (_skipDuplicates ? 'Excluded from import' : 'Included for review and excluded from totals'),
              icon: Icons.copy_outlined,
              count: likelyDuplicates.length,
              itemBuilder: (_, index) => _previewRow(likelyDuplicates[index]),
            ),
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

  Widget _previewRow(ImportPreviewRow row) {
    final item = row.item;
    final date = DateFormat.yMMMd().format(item.timestamp.toLocal());
    return ListTile(
      title: Text(item.merchant),
      subtitle: Text('$date · ${item.type.name} · ${item.finalCategory}'),
      trailing: Text(_inr.format(item.amount)),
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
