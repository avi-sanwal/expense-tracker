import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/models/transaction_item.dart';

void main() {
  group('TransactionItem', () {
    test('toMap and fromMap should preserve data', () {
      final original = TransactionItem(
        amount: 100.0,
        type: TransactionType.expense,
        merchant: 'Test Shop',
        source: 'manual',
        timestamp: DateTime(2026, 11, 28),
        autoCategory: 'Food',
        finalCategory: 'Food',
      );

      final map = original.toMap();
      final decoded = TransactionItem.fromMap(map);

      expect(decoded.amount, original.amount);
      expect(decoded.type, original.type);
      expect(decoded.merchant, original.merchant);
      expect(decoded.timestamp, original.timestamp);
    });
  });
}
