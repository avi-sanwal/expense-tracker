import 'package:expense_log_app/modules/analytics/analytics_endpoint.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts an HTTPS endpoint without credentials', () {
    expect(
      AnalyticsEndpoint.parse(' https://example.com/events '),
      Uri.parse('https://example.com/events'),
    );
  });

  test('rejects insecure, malformed, and credential-bearing endpoints', () {
    for (final endpoint in [
      'http://example.com/events',
      '/events',
      'https:///events',
      'https://user:password@example.com/events',
      'https://@example.com/events',
      'https://example.com:invalid/events',
    ]) {
      expect(
        () => AnalyticsEndpoint.parse(endpoint),
        throwsFormatException,
        reason: 'Endpoint must be rejected: $endpoint',
      );
    }
  });
}
