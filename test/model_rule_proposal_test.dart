import 'package:expense_log_app/modules/categorisation/model_rule_proposal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';

void main() {
  const categories = ['Food & Dining', 'Groceries'];
  const merchant = 'UPI BLUE-FINCH CAFE 42';

  test('llamadart compiles the production rule response schema', () {
    expect(
      () => LlamaStructuredOutput<Map<String, dynamic>>.jsonSchema(
        schema: ModelRuleProposal.schema(categories),
        decoder: (value) => value,
      ),
      returnsNormally,
    );
  });

  test(
    'accepts a reusable literal merchant phrase and an allowed category',
    () {
      final proposal = ModelRuleProposal.parse(
        '{"rules":[{"merchant_phrase":"blue finch cafe","category":"Food & Dining"}]}',
        merchant: merchant,
        allowedCategories: categories,
      );
      expect(proposal?.keyword, 'blue finch cafe');
      expect(proposal?.category, 'Food & Dining');
    },
  );

  test('accepts abstention when a reusable rule cannot be inferred', () {
    expect(
      ModelRuleProposal.parse(
        '{"rules":[]}',
        merchant: merchant,
        allowedCategories: categories,
      ),
      isNull,
    );
  });

  test(
    'rejects single-message classifications and unsafe rule suggestions',
    () {
      for (final response in [
        '{"category":"Food & Dining"}',
        '{"rules":[{"merchant_phrase":"blue finch","category":"Food & Dining","amount":42}]}',
        '{"rules":[{"merchant_phrase":".*","category":"Groceries"}]}',
        '{"rules":[{"merchant_phrase":"upi","category":"Groceries"}]}',
        '{"rules":[{"merchant_phrase":"other shop","category":"Groceries"}]}',
        '{"rules":[{"merchant_phrase":"blue finch","category":"Transfer / Ignore"}]}',
        '{"rules":[{"merchant_phrase":"blue finch","category":"Groceries"},'
            '{"merchant_phrase":"cafe","category":"Food & Dining"}]}',
      ]) {
        expect(
          () => ModelRuleProposal.parse(
            response,
            merchant: merchant,
            allowedCategories: categories,
          ),
          throwsFormatException,
          reason: response,
        );
      }
    },
  );
}
