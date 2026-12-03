import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/models/inr_paise_parser.dart';

void main() {
  group('parseRupeesToPaise', () {
    test('parses rupees without floating-point conversion', () {
      expect(parseRupeesToPaise('12'), 1200);
      expect(parseRupeesToPaise('.5'), 50);
      expect(parseRupeesToPaise('12.'), 1200);
      expect(parseRupeesToPaise(' 0001.2 '), 120);
      expect(parseRupeesToPaise('1.2300'), 123);
      expect(parseRupeesToPaise('-.50'), -50);
    });

    test('rejects fractional paise', () {
      expect(parseRupeesToPaise('1.001'), isNull);
    });

    test('bounds raw amount text while allowing ordinary zero padding', () {
      expect(parseRupeesToPaise('${'0' * 253}1.2'), 120);
      expect(parseRupeesToPaise('${'0' * 254}1.2'), isNull);
      expect(parseRupeesToPaise('${' ' * 256}1'), isNull);
      expect(parseRupeesToPaise('0001.2300'), 123);
    });

    test('rejects non-decimal or ambiguous input', () {
      for (final input in ['', '.', 'Infinity', '1e2', '1,000.00']) {
        expect(parseRupeesToPaise(input), isNull, reason: input);
      }
    });

    test('rejects values outside signed 64-bit paise range', () {
      expect(parseRupeesToPaise('92233720368547758.08'), isNull);
      expect(parseRupeesToPaise('-92233720368547758.09'), isNull);
    });
  });
}
