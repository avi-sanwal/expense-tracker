import 'package:flutter_test/flutter_test.dart';
import 'package:expense_log_app/modules/merchant/merchant_contribution_binding.dart';

void main() {
  const requestId = '11111111-1111-4111-8111-111111111111';
  const merchantDigest =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  const categoryId = '22222222-2222-4222-8222-222222222222';

  MerchantContributionBinding sample({String id = requestId, String digest = merchantDigest, String category = categoryId}) =>
      MerchantContributionBinding(requestId: id, merchantDigest: digest, categoryId: category);

  test('binds the Worker canonical vector and excludes the token', () {
    final binding = sample();
    expect(binding.requestHash, '9f77b9e698b810201341f49d7267f6b2e2c28c4bb55fb640857955723b65d941');
    expect(binding.toEnvelope('opaque.token'), {
      'action': 'merchant-correction', 'schemaVersion': 1, 'requestId': requestId,
      'merchantDigest': merchantDigest, 'categoryId': categoryId,
      'integrityToken': 'opaque.token',
    });
    expect(binding.toEnvelope('another-token')['integrityToken'], 'another-token');
    expect(binding.requestHash, '9f77b9e698b810201341f49d7267f6b2e2c28c4bb55fb640857955723b65d941');
    expect(sample(id: '33333333-3333-4333-8333-333333333333').requestHash, isNot(binding.requestHash));
    expect(sample(digest: 'f' * 64).requestHash, isNot(binding.requestHash));
    expect(sample(category: '44444444-4444-4444-8444-444444444444').requestHash, isNot(binding.requestHash));
  });

  test('rejects noncanonical or malformed public fields and tokens', () {
    for (final invalid in ['', 'request_1', '11111111-1111-4111-8111-11111111111A', '$requestId\n']) {
      expect(() => sample(id: invalid), throwsFormatException);
    }
    for (final invalid in ['', 'A' * 64, 'a' * 63, '${'a' * 64}\n']) {
      expect(() => sample(digest: invalid), throwsFormatException);
    }
    expect(() => sample(category: 'private'), throwsFormatException);
    expect(() => sample(category: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaA'), throwsFormatException);
    for (final invalid in ['', 'x y', 'x\ny', 'x' * 16385]) {
      expect(() => sample().toEnvelope(invalid), throwsFormatException);
    }
    expect(sample().toEnvelope('x' * 16384)['integrityToken'], hasLength(16384));
  });
}
