import 'package:expense_log_app/core/backup/v1_backup_files.dart';
import 'package:expense_log_app/ui/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('export distinguishes cancellation, success, and unavailable file', (tester) async {
    var attempt = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SettingsScreen(
      monthlyLimit: 25000, yearlyLimit: 300000, onUpdated: () {},
      onSaveBackup: () async {
        attempt++;
        if (attempt == 1) return false;
        if (attempt == 2) return true;
        throw const BackupFileUnavailable();
      },
    ))));
    final save = find.widgetWithText(OutlinedButton, 'Save backup file');
    await tester.scrollUntilVisible(save, 250, scrollable: find.byType(Scrollable).first);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Backup saved.'), findsNothing);
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Backup saved.'), findsOneWidget);
    await tester.tap(save);
    await tester.pump();
    expect(find.text('Could not save the backup. Please try again.'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Restore from backup'), findsNothing);
    expect(find.textContaining('Restore is available during setup.'), findsOneWidget);
  });
}
