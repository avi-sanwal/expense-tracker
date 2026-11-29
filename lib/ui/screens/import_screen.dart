import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/transaction_item.dart';
import '../../modules/ingestion/statement_importer.dart';

class ImportScreen extends StatefulWidget {
  final VoidCallback onImported;

  const ImportScreen({super.key, required this.onImported});

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  final _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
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

  Future<void> _pickFile() async {
    _previewGeneration++;
    setState(() {
      _pickingFile = true;
      _buildingPreview = false;
      _preview = [];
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
    } catch (e, st) {
      AppLogger.error('ImportScreen', 'Statement file load failed', error: e, stackTrace: st);
      if (!mounted) return;
      setState(() {
        _errorBanner = 'Import failed: $e';
        _table = null;
        _preview = [];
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
    } catch (e, st) {
      AppLogger.error('ImportScreen', 'Preview generation failed', error: e, stackTrace: st);
      if (!mounted || generation != _previewGeneration) return;
      setState(() {
        _errorBanner = 'Preview error: $e';
        _buildingPreview = false;
      });
    }
  }

  Future<void> _commitImport() async {
    if (_importing || _buildingPreview) return;
    final items = _preview
        .where((row) => !_skipDuplicates || !row.isLikelyDuplicate)
        .map((row) => row.item)
        .toList();
    setState(() => _importing = true);
    try {
      await AppDatabase.instance.insertImportedTransactions(items);
    } on Exception catch (error, stackTrace) {
      AppLogger.error('ImportScreen', 'Statement import failed', error: error, stackTrace: stackTrace);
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

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Import Bank / Card Statement', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        const Text(
          'Supports .csv and .xlsx files locally on-device with ±2-day duplicate detection.',
          style: TextStyle(fontSize: 13, color: Colors.black54),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _importing || _pickingFile ? null : _pickFile,
          icon: const Icon(Icons.upload_file),
          label: const Text('Choose CSV or Excel File'),
        ),
        if (_errorBanner != null) ...[
          const SizedBox(height: 12),
          Card(
            color: Colors.red.shade50,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_errorBanner!, style: TextStyle(color: Colors.red.shade900, fontSize: 13)),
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
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Skip ±2-day likely duplicates'),
                    value: _skipDuplicates,
                    onChanged: _importing || _pickingFile ? null : (v) => setState(() => _skipDuplicates = v),
                  ),
                ],
              ),
            ),
          ),
          if (_skippedReasons.isNotEmpty) ...[
            const SizedBox(height: 8),
            Card(
              color: Colors.amber.shade50,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  'Skipped ${_skippedReasons.length} invalid rows:\n${_skippedReasons.take(5).join('\n')}',
                  style: TextStyle(fontSize: 12, color: Colors.amber.shade900),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text('Preview (${_preview.length} rows)', style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ..._preview.take(25).map((r) => Card(
                color: r.isLikelyDuplicate ? Colors.amber.shade50 : null,
                child: ListTile(
                  title: Text(r.item.merchant, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${r.item.finalCategory}${r.isLikelyDuplicate ? ' · Likely Duplicate (±2d)' : ''}'),
                  trailing: Text(_inr.format(r.item.amount), style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              )),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _preview.isEmpty || _buildingPreview || _importing || _pickingFile ? null : _commitImport,
            child: const Text('Confirm & Import Locally'),
          ),
        ],
      ],
    );
  }

  Widget _colDropdown(String label, String current, List<String> headers, ValueChanged<String> onChanged) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 13)),
          DropdownButton<String>(
            value: headers.contains(current) ? current : headers.first,
            onChanged: _importing || _pickingFile ? null : (v) {
              if (v != null) onChanged(v);
            },
            items: headers.map((h) => DropdownMenuItem(value: h, child: Text(h))).toList(),
          ),
        ],
      ),
    );
  }
}
