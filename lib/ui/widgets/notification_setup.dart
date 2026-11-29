import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../modules/ingestion/alert_parser.dart';

Future<void> openNotificationAccessSettings(BuildContext context) async {
  final error = await AlertParser.openNotificationSettings();
  if (error != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }
}

Future<void> selectNotificationApps(BuildContext context) async {
  try {
    final apps = await AlertParser.getNotificationApps();
    if (!context.mounted) return;
    final selected = {for (final app in apps) if (app.selected) app.packageName};
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Select notification apps'),
          scrollable: true,
          content: SizedBox(
            width: double.maxFinite,
            child: apps.isEmpty
                ? const Text('No launchable apps were found.')
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Choose which apps Expense Log can read.'),
                      for (final app in apps)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(app.label),
                          value: selected.contains(app.packageName),
                          onChanged: (value) => setDialogState(() {
                            if (value == true) {
                              selected.add(app.packageName);
                            } else {
                              selected.remove(app.packageName);
                            }
                          }),
                        ),
                    ],
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, selected),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    await AlertParser.setNotificationApps(result);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Notification app selection saved.')),
    );
  } on PlatformException {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not configure notification apps.')),
    );
  } on MissingPluginException {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Notification app selection is available on Android.')),
    );
  }
}
