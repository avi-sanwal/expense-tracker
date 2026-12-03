export type IntegrityPolicy = {
  packageName: string;
  allowedSignersByVersion: Readonly<Record<string, readonly string[]>>;
  maxAgeMillis: number;
  maxFutureSkewMillis: number;
};

export type IntegrityDecision =
  | { accepted: true }
  | { accepted: false; reason: 'invalid' | 'mismatch' | 'expired' | 'untrusted' };

type ObjectValue = Record<string, unknown>;
const object = (value: unknown): value is ObjectValue =>
  typeof value === 'object' && value !== null && !Array.isArray(value);
const positiveVersion = (value: unknown): value is string =>
  typeof value === 'string' && /^[1-9][0-9]{0,18}$/.test(value) &&
  BigInt(value) <= 9_223_372_036_854_775_807n;
const signer = (value: unknown): value is string =>
  typeof value === 'string' && /^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]=?$/.test(value);
const normalizedSigner = (value: string): string => value.endsWith('=') ? value.slice(0, -1) : value;

export function validatePlayIntegrityVerdict(
  decoded: unknown, expectedHash: string, nowMillis: number, policy: IntegrityPolicy,
): IntegrityDecision {
  const invalid: IntegrityDecision = { accepted: false, reason: 'invalid' };
  if (typeof expectedHash !== 'string' || expectedHash.length === 0 || expectedHash.length > 500 ||
      new TextEncoder().encode(expectedHash).length > 500 || !Number.isSafeInteger(nowMillis) || nowMillis < 0 ||
      !object(policy) || typeof policy.packageName !== 'string' || policy.packageName.length === 0 ||
      !Number.isSafeInteger(policy.maxAgeMillis) || policy.maxAgeMillis < 0 ||
      !Number.isSafeInteger(policy.maxFutureSkewMillis) || policy.maxFutureSkewMillis < 0 ||
      !object(policy.allowedSignersByVersion)) return invalid;
  const versions = Object.entries(policy.allowedSignersByVersion);
  if (versions.length === 0 || versions.some(([version, values]) =>
    !positiveVersion(version) || !Array.isArray(values) || values.length === 0 || !values.every(signer))) return invalid;
  if (!object(decoded) || !object(decoded.tokenPayloadExternal)) return invalid;
  const payload = decoded.tokenPayloadExternal;
  if (!object(payload.requestDetails) || !object(payload.appIntegrity) ||
      !object(payload.deviceIntegrity) || !object(payload.accountDetails)) return invalid;
  if (payload.testingDetails !== undefined &&
      (!object(payload.testingDetails) || payload.testingDetails.isTestingResponse !== false)) return invalid;

  const request = payload.requestDetails;
  if (request.requestPackageName !== policy.packageName || request.requestHash !== expectedHash) {
    return { accepted: false, reason: 'mismatch' };
  }
  const timestamp = request.timestampMillis;
  if (typeof timestamp !== 'string' || !/^(?:0|[1-9][0-9]{0,15})$/.test(timestamp)) return invalid;
  const time = Number(timestamp);
  if (!Number.isSafeInteger(time)) return invalid;
  const age = BigInt(nowMillis) - BigInt(time);
  if (age > BigInt(policy.maxAgeMillis) || age < -BigInt(policy.maxFutureSkewMillis)) {
    return { accepted: false, reason: 'expired' };
  }

  const app = payload.appIntegrity;
  if (app.appRecognitionVerdict !== 'PLAY_RECOGNIZED' || app.packageName !== policy.packageName ||
      !positiveVersion(app.versionCode) || !Object.hasOwn(policy.allowedSignersByVersion, app.versionCode)) {
    return { accepted: false, reason: 'untrusted' };
  }
  const certificates = app.certificateSha256Digest;
  if (!Array.isArray(certificates) || certificates.length === 0 || !certificates.every(signer)) return invalid;
  const allowed = policy.allowedSignersByVersion[app.versionCode].map(normalizedSigner);
  if (!certificates.every((certificate: string) => allowed.includes(normalizedSigner(certificate)))) {
    return { accepted: false, reason: 'untrusted' };
  }
  const device = payload.deviceIntegrity.deviceRecognitionVerdict;
  if (!Array.isArray(device) || !device.every((label) => typeof label === 'string') ||
      !device.includes('MEETS_DEVICE_INTEGRITY') || payload.accountDetails.appLicensingVerdict !== 'LICENSED') {
    return { accepted: false, reason: 'untrusted' };
  }
  return { accepted: true };
}
