import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../../models/app_preferences.dart';
import '../../modules/categories/built_in_category_catalog.dart';
import '../../modules/categorisation/bundled_merchant_catalog.dart';
import '../../modules/merchant/merchant_contribution_client.dart';

enum MerchantSharePreviewOutcome { unavailable, canceled, recorded }

Future<MerchantSharePreviewOutcome> showMerchantSharePreview(
  BuildContext context, {
  required MerchantContributionClient client,
  required BuiltInCategoryCatalog categories,
  required BundledMerchantMatch match,
  required String categoryId,
  required String requestId,
  required bool available,
  required Future<MerchantChoice?> Function() readSharingChoice,
}) async {
  if (!available || await _sharingAllowed(readSharingChoice) != true || !context.mounted) {
    return MerchantSharePreviewOutcome.unavailable;
  }
  final category = categories.categories.where((item) => item.uuid.toLowerCase() == categoryId).firstOrNull;
  if (category == null) return MerchantSharePreviewOutcome.unavailable;
  PreparedMerchantContribution prepared;
  try {
    prepared = client.prepare(match: match, categoryId: categoryId, requestId: requestId);
  } on FormatException {
    return MerchantSharePreviewOutcome.unavailable;
  }
  if (!context.mounted) return MerchantSharePreviewOutcome.unavailable;
  return await showDialog<MerchantSharePreviewOutcome>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _MerchantShareDialog(client: client, categories: categories,
      prepared: prepared, categoryName: category.primaryName, readSharingChoice: readSharingChoice),
  ) ?? MerchantSharePreviewOutcome.canceled;
}

Future<bool> _sharingAllowed(Future<MerchantChoice?> Function() read) async {
  try {
    return await read() == MerchantChoice.allow;
  } on DatabaseException {
    return false;
  } on StateError {
    return false;
  } on ArgumentError {
    return false;
  }
}

final class _MerchantShareDialog extends StatefulWidget {
  const _MerchantShareDialog({required this.client, required this.categories, required this.prepared,
    required this.categoryName, required this.readSharingChoice});
  final MerchantContributionClient client;
  final BuiltInCategoryCatalog categories;
  final PreparedMerchantContribution prepared;
  final String categoryName;
  final Future<MerchantChoice?> Function() readSharingChoice;

  @override
  State<_MerchantShareDialog> createState() => _MerchantShareDialogState();
}

final class _MerchantShareDialogState extends State<_MerchantShareDialog> {
  bool _busy = false;
  MerchantContributionResult? _result;
  bool _permissionUnavailable = false;

  Future<void> _share() async {
    if (_busy) return;
    setState(() { _busy = true; _permissionUnavailable = false; });
    final allowed = await _sharingAllowed(widget.readSharingChoice);
    if (!mounted) return;
    if (!allowed) {
      setState(() { _busy = false; _permissionUnavailable = true; });
      return;
    }
    final result = await widget.client.submit(widget.prepared, enabled: true, confirmed: true);
    if (!mounted) return;
    setState(() { _busy = false; _result = result; });
  }

  bool get _recorded => _result?.status == MerchantContributionStatus.pending ||
      _result?.status == MerchantContributionStatus.accepted ||
      _result?.status == MerchantContributionStatus.verified;

  String _resultText() {
    final result = _result;
    if (result == null) return '';
    if (result.status == MerchantContributionStatus.pending) return 'Contribution recorded. The mapping is pending.';
    if (result.status == MerchantContributionStatus.accepted || result.status == MerchantContributionStatus.verified) {
      final category = widget.categories.categories.where((item) => item.uuid.toLowerCase() == result.categoryId).firstOrNull;
      final state = result.status == MerchantContributionStatus.verified ? 'verified' : 'accepted';
      return 'Contribution recorded. Current $state category: ${category?.primaryName ?? 'Unknown'}.';
    }
    if (result.status == MerchantContributionStatus.conflict) return 'Could not share: the request conflicts with an earlier request.';
    return 'Could not share. You can retry.';
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !_busy) {
        Navigator.pop(context, _recorded ? MerchantSharePreviewOutcome.recorded : MerchantSharePreviewOutcome.canceled);
      }
    },
    child: AlertDialog(
      title: const Text('Preview merchant correction'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Recipient: ${widget.prepared.recipient}'),
          Text('Public merchant: ${widget.prepared.merchantId}'),
          Text('Public merchant digest: ${widget.prepared.merchantDigest}'),
          Text('Built-in category: ${widget.categoryName} (${widget.prepared.categoryId})'),
          const SizedBox(height: 12),
          const Text('Sharing sends the public digest and category. Google Play Integrity checks app, licensing and device integrity to help block abuse. A temporary verification token and request ID go to the merchant service, which can also see connection details such as your network address. No transaction details or private categories are sent. Reports are recorded immediately.'),
          if (_busy) const LinearProgressIndicator(semanticsLabel: 'Sharing correction'),
          if (_permissionUnavailable) Semantics(liveRegion: true, child: const Text('Sharing is unavailable. Check your choice in Settings.')),
          if (_result != null) Semantics(liveRegion: true, child: Text(_resultText())),
        ])),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context,
          _recorded ? MerchantSharePreviewOutcome.recorded : MerchantSharePreviewOutcome.canceled),
          child: Text(_recorded ? 'Close' : 'Cancel')),
        if (!_recorded && _result?.status != MerchantContributionStatus.conflict)
          FilledButton(onPressed: _busy ? null : _share, child: Text(_result == null ? 'Share' : 'Retry')),
      ],
    ),
  );
}
