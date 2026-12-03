/// A local balance-holding account. External numbers are represented only by
/// an optional four-digit suffix; the ID is independent of that suffix.
enum AccountType {
  bankSavings,
  bankCurrent,
  creditCard,
  wallet,
  loan,
  fixedDeposit,
  investment,
}

enum PaymentInstrumentKind { debitCard, creditCard }

class Account {
  Account({
    required this.id,
    required this.type,
    required this.currency,
    this.institution,
    this.alias,
    String? suffix,
  }) : suffix = _validateSuffix(suffix);

  final String id;
  final AccountType type;
  final String currency;
  final String? institution;
  final String? alias;
  final String? suffix;
}

class PaymentInstrument {
  PaymentInstrument({
    required this.id,
    required this.accountId,
    required this.kind,
    this.institution,
    this.alias,
    String? suffix,
  }) : suffix = _validateSuffix(suffix);

  final String id;
  final String accountId;
  final PaymentInstrumentKind kind;
  final String? institution;
  final String? alias;
  final String? suffix;
}

String? _validateSuffix(String? suffix) {
  if (suffix != null && !_isSuffix(suffix)) {
    throw ArgumentError('Suffix must contain exactly four ASCII digits');
  }
  return suffix;
}

bool _isSuffix(String value) =>
    value.length == 4 && RegExp(r'^[0-9]{4}$').hasMatch(value);

enum AccountSuffixMatchStatus { missing, invalid, unmatched, unique, ambiguous }

enum AccountSuffixRecordKind { account, instrument }

class AccountSuffixMatch {
  const AccountSuffixMatch({
    required this.recordId,
    required this.recordKind,
    required this.accountId,
  });

  final String recordId;
  final AccountSuffixRecordKind recordKind;
  final String accountId;
}

class AccountSuffixResolution {
  AccountSuffixResolution._(this.status, List<AccountSuffixMatch> matches)
      : matches = List.unmodifiable(matches);

  final AccountSuffixMatchStatus status;
  final List<AccountSuffixMatch> matches;

  String? get accountId =>
      status == AccountSuffixMatchStatus.unique ? matches.single.accountId : null;
}

/// Resolves source-identified suffix evidence, never arbitrary free text.
AccountSuffixResolution resolveAccountSuffix(
  String? suffix,
  Iterable<Account> accounts,
  Iterable<PaymentInstrument> instruments,
) {
  if (suffix == null) {
    return AccountSuffixResolution._(AccountSuffixMatchStatus.missing, []);
  }
  if (!_isSuffix(suffix)) {
    return AccountSuffixResolution._(AccountSuffixMatchStatus.invalid, []);
  }
  final accountList = accounts.toList(growable: false);
  final accountIds = accountList.map((account) => account.id).toSet();
  final matches = <AccountSuffixMatch>[
    for (final account in accountList)
      if (account.suffix == suffix)
        AccountSuffixMatch(
          recordId: account.id,
          recordKind: AccountSuffixRecordKind.account,
          accountId: account.id,
        ),
    for (final instrument in instruments)
      if (instrument.suffix == suffix &&
          accountIds.contains(instrument.accountId))
        AccountSuffixMatch(
          recordId: instrument.id,
          recordKind: AccountSuffixRecordKind.instrument,
          accountId: instrument.accountId,
        ),
  ];
  final status = switch (matches.length) {
    0 => AccountSuffixMatchStatus.unmatched,
    1 => AccountSuffixMatchStatus.unique,
    _ => AccountSuffixMatchStatus.ambiguous,
  };
  return AccountSuffixResolution._(status, matches);
}
