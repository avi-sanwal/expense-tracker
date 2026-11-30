enum TransactionType {
  expense,
  savings,
  refund,
  transfer;

  static TransactionType fromString(String value) {
    return TransactionType.values.firstWhere(
      (e) => e.name == value,
      orElse: () => TransactionType.expense,
    );
  }
}

class TransactionItem {
  final int? id;
  final double amount;
  final TransactionType type;
  final String merchant;
  final String source; // 'manual', 'notification', 'csv', 'excel'
  final DateTime timestamp;
  final String autoCategory;
  final String finalCategory;
  final bool isCorrected;
  final bool needsReview;
  final bool possibleDuplicate;

  const TransactionItem({
    this.id,
    required this.amount,
    required this.type,
    required this.merchant,
    required this.source,
    required this.timestamp,
    required this.autoCategory,
    required this.finalCategory,
    this.isCorrected = false,
    this.needsReview = false,
    this.possibleDuplicate = false,
  });

  TransactionItem copyWith({
    int? id,
    double? amount,
    TransactionType? type,
    String? merchant,
    String? source,
    DateTime? timestamp,
    String? autoCategory,
    String? finalCategory,
    bool? isCorrected,
    bool? needsReview,
    bool? possibleDuplicate,
  }) {
    return TransactionItem(
      id: id ?? this.id,
      amount: amount ?? this.amount,
      type: type ?? this.type,
      merchant: merchant ?? this.merchant,
      source: source ?? this.source,
      timestamp: timestamp ?? this.timestamp,
      autoCategory: autoCategory ?? this.autoCategory,
      finalCategory: finalCategory ?? this.finalCategory,
      isCorrected: isCorrected ?? this.isCorrected,
      needsReview: needsReview ?? this.needsReview,
      possibleDuplicate: possibleDuplicate ?? this.possibleDuplicate,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'amount': amount,
        'type': type.name,
        'merchant': merchant,
        'source': source,
        'timestamp': timestamp.toIso8601String(),
        'auto_category': autoCategory,
        'final_category': finalCategory,
        'is_corrected': isCorrected ? 1 : 0,
        'needs_review': needsReview ? 1 : 0,
        'possible_duplicate': possibleDuplicate ? 1 : 0,
      };

  factory TransactionItem.fromMap(Map<String, dynamic> map) => TransactionItem(
        id: map['id'] as int?,
        amount: (map['amount'] as num).toDouble(),
        type: TransactionType.fromString(map['type'] as String),
        merchant: map['merchant'] as String,
        source: map['source'] as String,
        timestamp: DateTime.parse(map['timestamp'] as String),
        autoCategory: map['auto_category'] as String,
        finalCategory: map['final_category'] as String,
        isCorrected: (map['is_corrected'] as int) == 1,
        needsReview: (map['needs_review'] as int) == 1,
        possibleDuplicate: (map['possible_duplicate'] as int) == 1,
      );
}

class BankTemplate {
  final String bankName;
  final String dateCol;
  final String descCol;
  final String debitCol;
  final String? creditCol;

  const BankTemplate({
    required this.bankName,
    required this.dateCol,
    required this.descCol,
    required this.debitCol,
    this.creditCol,
  });

  Map<String, dynamic> toMap() => {
        'bank_name': bankName,
        'date_col': dateCol,
        'desc_col': descCol,
        'debit_col': debitCol,
        'credit_col': creditCol,
      };

  factory BankTemplate.fromMap(Map<String, dynamic> map) => BankTemplate(
        bankName: map['bank_name'] as String,
        dateCol: map['date_col'] as String,
        descCol: map['desc_col'] as String,
        debitCol: map['debit_col'] as String,
        creditCol: map['credit_col'] as String?,
      );
}

class AnalyticsEvent {
  final int? id;
  final int? transactionId;
  final String keywordToken;
  final String predictedCategory;
  final String correctedCategory;
  final String timestamp;

  const AnalyticsEvent({
    this.id,
    this.transactionId,
    required this.keywordToken,
    required this.predictedCategory,
    required this.correctedCategory,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'keyword_token': keywordToken,
        'predicted_category': predictedCategory,
        'corrected_category': correctedCategory,
        'timestamp': timestamp,
      };
}
