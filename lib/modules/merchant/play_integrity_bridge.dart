import 'dart:async';

import 'package:flutter/services.dart';

final class PlayIntegrityUnavailable implements Exception {
  const PlayIntegrityUnavailable();

  @override
  String toString() => 'Play Integrity unavailable';
}

/// Call only after the user has chosen an eligible contribution.
final class PlayIntegrityBridge {
  const PlayIntegrityBridge();

  static const _channel = MethodChannel('com.expenselog/play_integrity');
  static final _project = RegExp(r'[1-9][0-9]{0,18}');
  static final _hash = RegExp(r'[0-9a-f]{64}');
  static final _token = RegExp(r'[\x21-\x7e]+');
  static final _maxProject = BigInt.parse('9223372036854775807');

  static bool _matches(RegExp pattern, String value) {
    final match = pattern.matchAsPrefix(value);
    return match != null && match.end == value.length;
  }

  Future<String> requestToken({
    required String projectNumber,
    required String requestHash,
  }) async {
    if (!_matches(_project, projectNumber) ||
        BigInt.parse(projectNumber) > _maxProject ||
        !_matches(_hash, requestHash)) {
      throw const FormatException('Invalid integrity request');
    }
    try {
      final token = await _channel.invokeMethod<String>('requestToken', {
        'projectNumber': projectNumber,
        'requestHash': requestHash,
      }).timeout(const Duration(minutes: 1));
      if (token == null || token.isEmpty || token.length > 16384 ||
          !_matches(_token, token)) {
        throw const PlayIntegrityUnavailable();
      }
      return token;
    } on PlatformException {
      throw const PlayIntegrityUnavailable();
    } on MissingPluginException {
      throw const PlayIntegrityUnavailable();
    } on TimeoutException {
      throw const PlayIntegrityUnavailable();
    }
  }
}
