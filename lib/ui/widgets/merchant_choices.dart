import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/db/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../models/app_preferences.dart';

final class MerchantFeaturesAvailability {
  const MerchantFeaturesAvailability({this.origin, this.lookup = false, this.sharing = false});
  final String? origin;
  final bool lookup;
  final bool sharing;

  String? get recipient {
    final uri = origin == null ? null : Uri.tryParse(origin!);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty ||
        (uri.path.isNotEmpty && uri.path != '/') || uri.hasQuery || uri.hasFragment) return null;
    return uri.host;
  }

  bool get available => recipient != null && (lookup || sharing);
}

final class MerchantChoices extends StatefulWidget {
  const MerchantChoices({super.key, required this.availability});
  final MerchantFeaturesAvailability availability;

  @override
  State<MerchantChoices> createState() => _MerchantChoicesState();
}

final class _MerchantChoicesState extends State<MerchantChoices> {
  MerchantChoice? _lookup;
  MerchantChoice? _sharing;
  bool _loading = true;
  bool _saving = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final preferences = await AppDatabase.instance.getAppPreferences();
      if (!mounted) return;
      setState(() {
        _lookup = preferences.merchantLookupChoice;
        _sharing = preferences.merchantShareChoice;
        _loading = false;
        _failed = false;
      });
    } on DatabaseException {
      _loadFailed();
    } on StateError {
      _loadFailed();
    } on ArgumentError {
      _loadFailed();
    }
  }

  void _loadFailed() {
    AppLogger.error('MerchantChoices', 'Could not load merchant choices');
    if (mounted) setState(() { _loading = false; _failed = true; });
  }

  Future<void> _save(MerchantChoice choice, {required bool lookup}) async {
    if (_saving) return;
    setState(() { _saving = true; _failed = false; });
    try {
      if (lookup) {
        await AppDatabase.instance.setMerchantLookupChoice(choice);
      } else {
        await AppDatabase.instance.setMerchantShareChoice(choice);
      }
      if (mounted) setState(() { if (lookup) { _lookup = choice; } else { _sharing = choice; } });
    } on DatabaseException {
      AppLogger.error('MerchantChoices', 'Could not save merchant choice');
      if (mounted) setState(() => _failed = true);
    } on StateError {
      AppLogger.error('MerchantChoices', 'Could not save merchant choice');
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _choices(MerchantChoice? current, {required bool lookup}) => Column(
    children: [
      for (final choice in MerchantChoice.values)
        RadioListTile<MerchantChoice>(
          contentPadding: EdgeInsets.zero,
          title: Semantics(
            label: '${choice == MerchantChoice.allow ? 'Allow' : 'Skip'} '
                '${lookup ? 'live merchant lookup' : 'merchant correction sharing'}',
            excludeSemantics: true,
            child: Text(choice == MerchantChoice.allow ? 'Allow' : 'Skip'),
          ),
          value: choice,
          groupValue: current,
          onChanged: _loading || _saving || _failed ? null : (value) {
            if (value != null) _save(value, lookup: lookup);
          },
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final recipient = widget.availability.recipient;
    if (recipient == null) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('These choices are optional. You can change them in Settings.'),
      if (widget.availability.lookup) ...[
        Semantics(header: true, child: const Text('Live merchant lookup')),
        Text('When an eligible merchant is unresolved, send a hash of its public catalog ID to $recipient to look up a category. No transaction details or private names are sent. The service can see your network address.'),
        _choices(_lookup, lookup: true),
      ],
      if (widget.availability.sharing) ...[
        Semantics(header: true, child: const Text('Share merchant corrections')),
        Text('Preview and choose whether to share a hash of a public catalog ID and a built-in category with $recipient each time. Reports are recorded immediately. No private categories or transaction details are sent.'),
        const Text('When enough reports agree, the category may appear in live lookups before a maintainer verifies it.'),
        _choices(_sharing, lookup: false),
      ],
      if (_loading) const LinearProgressIndicator(semanticsLabel: 'Loading merchant choices'),
      if (_failed) Semantics(liveRegion: true, child: Column(children: [
        const Text('Could not save or load merchant choices. Try again.'),
        if (!_saving) TextButton(onPressed: () { setState(() { _loading = true; _failed = false; }); _load(); }, child: const Text('Retry')),
      ])),
    ]);
  }
}
