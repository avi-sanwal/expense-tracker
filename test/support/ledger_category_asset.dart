import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:expense_log_app/modules/categories/built_in_category_catalog.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Keep the actual catalog data while avoiding Flutter's large-string decode
// isolate inside the widget test's fake-async scope.
BuiltInCategoryCatalog installLedgerCategoryAsset() {
  const assetPath = BuiltInCategoryCatalog.assetPath;
  const channel = 'flutter/assets';
  final json = jsonEncode(jsonDecode(File(assetPath).readAsStringSync()));
  final bytes = Uint8List.fromList(utf8.encode(json));
  expect(bytes.length, lessThan(50 * 1024));
  final response = ByteData.sublistView(bytes);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  expect(messenger.checkMockMessageHandler(channel, null), isTrue);
  rootBundle.evict(assetPath);
  messenger.setMockMessageHandler(channel, (message) {
    final key = const StringCodec().decodeMessage(message);
    return SynchronousFuture<ByteData?>(key == assetPath ? response : null);
  });
  addTearDown(() {
    messenger.setMockMessageHandler(channel, null);
    rootBundle.evict(assetPath);
  });
  return BuiltInCategoryCatalog.fromJsonString(json);
}
