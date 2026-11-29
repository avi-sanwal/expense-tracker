import 'package:expense_log_app/core/telemetry_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('accepts an HTTPS endpoint without credentials', () {
    expect(
      TelemetryConfig.parseEndpoint(' https://example.com/events '),
      Uri.parse('https://example.com/events'),
    );
  });

  test('rejects insecure or ambiguous endpoint configuration', () {
    for (final endpoint in [
      'http://example.com/events',
      '/events',
      'https:///events',
      'https://user:password@example.com/events',
      'https://@example.com/events',
      'https://example.com:invalid/events',
      'https://example.com/events?token=example',
      'https://example.com/events#fragment',
    ]) {
      expect(
        () => TelemetryConfig.parseEndpoint(endpoint),
        throwsFormatException,
        reason: 'Endpoint must be rejected: $endpoint',
      );
    }
  });
}
