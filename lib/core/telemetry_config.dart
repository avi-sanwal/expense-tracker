import 'logging/app_logger.dart';

class TelemetryConfig {
  static final Uri? endpoint = _configuredEndpoint();

  static Uri? _configuredEndpoint() {
    const value = String.fromEnvironment('EXPENSE_TELEMETRY_URL');
    if (value.trim().isEmpty) return null;
    try {
      return parseEndpoint(value);
    } on FormatException {
      AppLogger.warn('TelemetryConfig', 'Telemetry disabled because its build endpoint is invalid');
      return null;
    }
  }

  static Uri parseEndpoint(String value) {
    final endpoint = value.trim();
    final authority = RegExp(r'^https://([^/?#]*)', caseSensitive: false)
        .firstMatch(endpoint)
        ?.group(1);
    final uri = Uri.tryParse(endpoint);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty ||
        authority == null || authority.contains('@') ||
        uri.hasQuery || uri.hasFragment) {
      throw const FormatException('Telemetry requires an HTTPS endpoint without credentials, query, or fragment.');
    }
    return uri;
  }
}
