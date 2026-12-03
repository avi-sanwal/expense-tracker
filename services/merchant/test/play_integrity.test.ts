import { describe, expect, it } from 'vitest';
import { validatePlayIntegrityVerdict, type IntegrityPolicy } from '../src/play_integrity';

const cert = 'A'.repeat(43);
const otherCert = 'B'.repeat(42) + 'A';
const now = 1_800_000_000_000;
const policy: IntegrityPolicy = {
  packageName: 'com.example.expense', allowedSignersByVersion: { '42': [cert] },
  maxAgeMillis: 60_000, maxFutureSkewMillis: 5_000,
};
const verdict = () => ({ tokenPayloadExternal: {
  requestDetails: { requestPackageName: policy.packageName, requestHash: 'digest', timestampMillis: String(now) },
  appIntegrity: { appRecognitionVerdict: 'PLAY_RECOGNIZED', packageName: policy.packageName,
    versionCode: '42', certificateSha256Digest: [cert] },
  deviceIntegrity: { deviceRecognitionVerdict: ['MEETS_DEVICE_INTEGRITY'] },
  accountDetails: { appLicensingVerdict: 'LICENSED' },
} });
const check = (value: unknown) => validatePlayIntegrityVerdict(value, 'digest', now, policy);

describe('Play Integrity verdict validation', () => {
  it('accepts expected request, released signer, licensed app and device', () => {
    expect(check(verdict())).toEqual({ accepted: true });
  });
  it('rejects mismatched request binding and both package fields', () => {
    const hash = verdict(); hash.tokenPayloadExternal.requestDetails.requestHash = 'other';
    const request = verdict(); request.tokenPayloadExternal.requestDetails.requestPackageName = 'other';
    const app = verdict(); app.tokenPayloadExternal.appIntegrity.packageName = 'other';
    for (const value of [hash, request, app]) expect(check(value).accepted).toBe(false);
  });
  it('enforces age, future skew and decimal-string milliseconds', () => {
    for (const timestamp of [String(now - 60_001), String(now + 5_001), '-1', '1e3', '9007199254740992', '']) {
      const value = verdict(); value.tokenPayloadExternal.requestDetails.timestampMillis = timestamp;
      expect(check(value).accepted, timestamp).toBe(false);
    }
    for (const timestamp of [String(now - 60_000), String(now + 5_000)]) {
      const value = verdict(); value.tokenPayloadExternal.requestDetails.timestampMillis = timestamp;
      expect(check(value)).toEqual({ accepted: true });
    }
    const value = verdict();
    expect(check({ tokenPayloadExternal: { ...value.tokenPayloadExternal,
      requestDetails: { ...value.tokenPayloadExternal.requestDetails, timestampMillis: now } } }).accepted).toBe(false);
  });
  it('requires recognized app and approved version-specific signer', () => {
    const app = verdict(); app.tokenPayloadExternal.appIntegrity.appRecognitionVerdict = 'UNEVALUATED';
    const version = verdict(); version.tokenPayloadExternal.appIntegrity.versionCode = '43';
    const signer = verdict(); signer.tokenPayloadExternal.appIntegrity.certificateSha256Digest = [otherCert];
    for (const value of [app, version, signer]) expect(check(value).accepted).toBe(false);
    const rotation = verdict(); rotation.tokenPayloadExternal.appIntegrity.certificateSha256Digest = [otherCert, cert];
    expect(check(rotation).accepted).toBe(false);
    expect(validatePlayIntegrityVerdict(rotation, 'digest', now,
      { ...policy, allowedSignersByVersion: { '42': [cert, otherCert] } })).toEqual({ accepted: true });
  });
  it('requires device integrity and Play license, and rejects testing overrides', () => {
    const device = verdict(); device.tokenPayloadExternal.deviceIntegrity.deviceRecognitionVerdict = ['MEETS_BASIC_INTEGRITY'];
    expect(check(device).accepted).toBe(false);
    for (const licensing of ['UNLICENSED', 'UNEVALUATED', 'UNKNOWN']) {
      const value = verdict(); value.tokenPayloadExternal.accountDetails.appLicensingVerdict = licensing;
      expect(check(value).accepted).toBe(false);
    }
    const value = verdict();
    expect(check({ tokenPayloadExternal: { ...value.tokenPayloadExternal, testingDetails: { isTestingResponse: true } } }).accepted).toBe(false);
    expect(check({ tokenPayloadExternal: { ...value.tokenPayloadExternal, testingDetails: {} } }).accepted).toBe(false);
    expect(check({ tokenPayloadExternal: { ...value.tokenPayloadExternal, testingDetails: { isTestingResponse: false } } })).toEqual({ accepted: true });
    expect(check({ tokenPayloadExternal: { ...value.tokenPayloadExternal, deviceIntegrity: {} } }).accepted).toBe(false);
  });
  it('rejects malformed provider data, policy and caller inputs', () => {
    for (const value of [null, {}, [], { tokenPayloadExternal: {} }, { tokenPayloadExternal: [] }]) {
      expect(check(value).accepted).toBe(false);
    }
    expect(validatePlayIntegrityVerdict(verdict(), '', now, policy).accepted).toBe(false);
    expect(validatePlayIntegrityVerdict(verdict(), 'digest', Number.NaN, policy).accepted).toBe(false);
    expect(validatePlayIntegrityVerdict(verdict(), 'digest', now, { ...policy, maxAgeMillis: -1 }).accepted).toBe(false);
  });
});
