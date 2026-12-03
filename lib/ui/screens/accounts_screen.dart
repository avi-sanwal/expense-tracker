import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/db/ledger_repository.dart';
import '../../core/local_id.dart';
import '../../core/logging/app_logger.dart';
import '../../core/privacy/metadata.dart';
import '../../models/account_identity.dart';

const _accountTypes = <String, AccountType>{
  'Bank savings': AccountType.bankSavings,
  'Bank current': AccountType.bankCurrent,
  'Credit card': AccountType.creditCard,
  'Wallet': AccountType.wallet,
  'Cash': AccountType.wallet,
  'Loan': AccountType.loan,
  'Fixed deposit': AccountType.fixedDeposit,
  'Investment': AccountType.investment,
};

String _accountTypeLabel(AccountType type) => _accountTypes.entries
    .firstWhere((entry) => entry.value == type).key;

String _accountLabel(Account account) =>
    '${account.alias ?? account.institution ?? _accountTypeLabel(account.type)} - ${_accountTypeLabel(account.type)}';

class AccountsScreen extends StatefulWidget {
  const AccountsScreen({super.key});

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  List<Account> _accounts = [];
  List<PaymentInstrument> _instruments = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final accounts = await repository.accounts();
      final instruments = await repository.instruments();
      if (!mounted) return;
      setState(() { _accounts = accounts; _instruments = instruments; _loading = false; _error = null; });
    } on DatabaseException {
      _loadFailed();
    } on ArgumentError {
      _loadFailed();
    }
  }

  void _loadFailed() {
    AppLogger.error('AccountsScreen', 'Could not load accounts');
    if (mounted) setState(() { _loading = false; _error = 'Could not load accounts. Please try again.'; });
  }

  Future<void> _openForm({required bool debitCard, Account? account, PaymentInstrument? instrument}) async {
    final editing = account != null || instrument != null;
    final saved = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => _AccountForm(accounts: _accounts, instruments: _instruments,
          debitCard: debitCard, account: account, instrument: instrument),
    ));
    if (mounted && (saved == true || editing)) {
      setState(() => _loading = true);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasBank = _accounts.any((account) =>
        account.type == AccountType.bankSavings || account.type == AccountType.bankCurrent);
    return Scaffold(
      appBar: AppBar(title: const Text('Accounts')),
      body: _loading ? const Center(child: CircularProgressIndicator()) : ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_error != null) ...[
            Text(_error!),
            TextButton(onPressed: () { setState(() => _loading = true); _load(); }, child: const Text('Try again')),
          ] else ...[
            const Text('Accounts are stored on this device.'),
            for (final account in _accounts)
              ListTile(
                title: Text(_accountLabel(account)),
                subtitle: Text('${account.currency}${account.suffix == null ? '' : ' - ending ${account.suffix}'}'),
                trailing: IconButton(tooltip: 'Edit account', icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _openForm(debitCard: false, account: account)),
              ),
            for (final instrument in _instruments)
              ListTile(
                title: Text('${instrument.alias ?? instrument.institution ?? 'Debit card'} - ${instrument.kind == PaymentInstrumentKind.debitCard ? 'Debit card' : 'Credit card'}'),
                subtitle: Text('${_accounts.where((account) => account.id == instrument.accountId).map(_accountLabel).firstOrNull ?? 'Account unavailable'}${instrument.suffix == null ? '' : ' - ending ${instrument.suffix}'}'),
                trailing: IconButton(tooltip: 'Edit card', icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _openForm(debitCard: true, instrument: instrument)),
              ),
            FilledButton(onPressed: () => _openForm(debitCard: false), child: const Text('Add account')),
            OutlinedButton(onPressed: hasBank ? () => _openForm(debitCard: true) : null, child: const Text('Add debit card')),
            if (!hasBank) const Text('Add a bank account before adding a debit card.'),
          ],
        ],
      ),
    );
  }
}

class _AccountForm extends StatefulWidget {
  const _AccountForm({required this.accounts, required this.instruments, required this.debitCard,
    this.account, this.instrument});
  final List<Account> accounts;
  final List<PaymentInstrument> instruments;
  final bool debitCard;
  final Account? account;
  final PaymentInstrument? instrument;

  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  final _form = GlobalKey<FormState>();
  final _alias = TextEditingController();
  final _institution = TextEditingController();
  final _currency = TextEditingController(text: 'INR');
  final _suffix = TextEditingController();
  String? _type;
  String? _bankId;
  bool _saving = false;
  bool _saved = false;
  bool _stale = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _alias.text = widget.account?.alias ?? widget.instrument?.alias ?? '';
    _institution.text = widget.account?.institution ?? widget.instrument?.institution ?? '';
    _suffix.text = widget.account?.suffix ?? widget.instrument?.suffix ?? '';
  }

  @override
  void dispose() {
    _alias.dispose();
    _institution.dispose();
    _currency.dispose();
    _suffix.dispose();
    super.dispose();
  }

  String? _privateLabelError(String? value) {
    final label = value?.trim() ?? '';
    if (containsTooManyAccountDigits(label) || label.contains('@')) {
      return 'Do not include account or card numbers or payment addresses.';
    }
    return null;
  }

  bool get _suffixCollision {
    if (_type == 'Cash' || _suffix.text.length != 4 || !RegExp(r'^[0-9]{4}$').hasMatch(_suffix.text)) return false;
    return resolveAccountSuffix(_suffix.text, widget.accounts, widget.instruments).matches.any((match) =>
      !(match.recordKind == AccountSuffixRecordKind.account && match.recordId == widget.account?.id) &&
      !(match.recordKind == AccountSuffixRecordKind.instrument && match.recordId == widget.instrument?.id));
  }

  Future<void> _save() async {
    if (_saving || _stale || !_form.currentState!.validate()) return;
    setState(() { _saving = true; _error = null; });
    try {
      final repository = LedgerRepository(await AppDatabase.instance.database);
      final enteredAlias = _alias.text.trim();
      final alias = enteredAlias.isEmpty && _type == 'Cash' ? 'Cash' : enteredAlias;
      final institution = _institution.text.trim();
      final suffix = _suffix.text.isEmpty || _type == 'Cash' ? null : _suffix.text;
      if (widget.account case final account?) {
        await repository.updateAccountMetadata(expected: account,
          alias: alias.isEmpty ? null : alias, institution: institution.isEmpty ? null : institution, suffix: suffix);
      } else if (widget.instrument case final instrument?) {
        await repository.updateInstrumentMetadata(expected: instrument,
          alias: alias.isEmpty ? null : alias, institution: institution.isEmpty ? null : institution, suffix: suffix);
      } else if (widget.debitCard) {
        await repository.insertInstrument(PaymentInstrument(
          id: newLocalId(), accountId: _bankId!, kind: PaymentInstrumentKind.debitCard,
          alias: alias.isEmpty ? null : alias, institution: institution.isEmpty ? null : institution,
          suffix: suffix,
        ));
      } else {
        await repository.insertAccount(Account(
          id: newLocalId(), type: _accountTypes[_type]!, currency: _currency.text.trim(),
          alias: alias.isEmpty ? null : alias, institution: institution.isEmpty ? null : institution,
          suffix: suffix,
        ));
      }
      if (mounted) {
        setState(() => _saved = true);
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) Navigator.pop(context, true);
      }
    } on DatabaseException {
      _saveFailed();
    } on ArgumentError {
      _saveFailed();
    } on StateError {
      AppLogger.error('AccountsScreen', 'Account metadata changed');
      if (mounted) setState(() {
        _saving = false;
        _stale = true;
        _error = 'This record changed. Close and reopen it.';
      });
    }
  }

  void _saveFailed() {
    AppLogger.error('AccountsScreen', 'Could not save account');
    if (mounted) setState(() { _saving = false; _error = 'Could not save. Please try again.'; });
  }

  @override
  Widget build(BuildContext context) {
    final banks = widget.accounts.where((account) =>
        account.type == AccountType.bankSavings || account.type == AccountType.bankCurrent);
    final editing = widget.account != null || widget.instrument != null;
    final title = widget.account != null ? 'Edit account' : widget.instrument != null
        ? (widget.instrument!.kind == PaymentInstrumentKind.debitCard ? 'Edit debit card' : 'Edit credit card')
        : (widget.debitCard ? 'Add debit card' : 'Add account');
    return PopScope(
      canPop: !_saving || _saved,
      child: Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (widget.account case final account?) ...[
              Text('Account type: ${_accountTypeLabel(account.type)}'),
              Text('Currency: ${account.currency}'),
            ] else if (widget.instrument case final instrument?) ...[
              Text('Card type: ${instrument.kind == PaymentInstrumentKind.debitCard ? 'Debit card' : 'Credit card'}'),
              Text('Linked account: ${widget.accounts.where((account) => account.id == instrument.accountId).map(_accountLabel).firstOrNull ?? 'Account unavailable'}'),
            ] else if (widget.debitCard)
              DropdownButtonFormField<String>(
                key: const Key('card-bank-account'),
                initialValue: _bankId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Bank account'),
                items: [for (final bank in banks) DropdownMenuItem(value: bank.id, child: Text(_accountLabel(bank)))],
                onChanged: _saving ? null : (value) => setState(() => _bankId = value),
                validator: (value) => value == null ? 'Choose a bank account.' : null,
              )
            else
              DropdownButtonFormField<String>(
                key: const Key('account-type'),
                initialValue: _type,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Account type'),
                items: [for (final label in _accountTypes.keys) DropdownMenuItem(value: label, child: Text(label))],
                onChanged: _saving ? null : (value) => setState(() => _type = value),
                validator: (value) => value == null ? 'Choose an account type.' : null,
              ),
            TextFormField(controller: _alias, enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Alias (optional)'), validator: _privateLabelError),
            TextFormField(controller: _institution, enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Institution (optional)'), validator: _privateLabelError),
            if (!widget.debitCard && !editing)
              TextFormField(controller: _currency, enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Currency'),
                validator: (value) => RegExp(r'^[A-Z]{3}$').hasMatch(value?.trim() ?? '')
                    ? null : 'Enter a three-letter uppercase currency code.'),
            if (_type != 'Cash')
              TextFormField(
                key: Key(widget.debitCard ? 'card-suffix' : 'account-suffix'),
                controller: _suffix, enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Last four digits (optional)'),
                onChanged: (_) => setState(() {}),
                validator: (value) => value == null || value.isEmpty ||
                    (value.length == 4 && RegExp(r'^[0-9]{4}$').hasMatch(value))
                    ? null : 'Enter exactly four digits or leave blank.',
              ),
            if (_suffixCollision)
              const Text('This ending is already used. Both records will remain separate.'),
            if (_error != null) Semantics(liveRegion: true, child: Text(_error!)),
            const SizedBox(height: 16),
            FilledButton(onPressed: _saving || _stale ? null : _save, child: const Text('Save')),
          ],
        ),
      ),
      ),
    );
  }
}
