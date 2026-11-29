class AnalyticsEndpoint {
  static Uri parse(String value) {
    final endpoint = value.trim();
    final rawAuthority = RegExp(r'^https://([^/?#]*)', caseSensitive: false)
        .firstMatch(endpoint)
        ?.group(1);
    final uri = Uri.tryParse(endpoint);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        rawAuthority == null ||
        rawAuthority.contains('@')) {
      throw const FormatException(
        'Enter a valid HTTPS analytics URL without embedded credentials.',
      );
    }
    return uri;
  }
}
