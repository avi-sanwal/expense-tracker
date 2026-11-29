class AnalyticsEndpoint {
  static Uri parse(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.authority.contains('@')) {
      throw const FormatException(
        'Enter a valid HTTPS analytics URL without embedded credentials.',
      );
    }
    return uri;
  }
}
