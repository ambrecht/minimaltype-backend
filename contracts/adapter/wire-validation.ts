/** Shared primitive wire checks. No transport, persistence, or account authority. */

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const utcPattern = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/;
const maxDatabaseSequence = 9223372036854775807n;

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isCanonicalUuid(value: unknown): value is string {
  return typeof value === "string" && uuidPattern.test(value);
}

export function isCanonicalInstant(value: unknown): value is string {
  if (typeof value !== "string" || !utcPattern.test(value)) return false;
  const milliseconds = Date.parse(value);
  return Number.isFinite(milliseconds) && new Date(milliseconds).toISOString() === value;
}

export function isSequence(value: unknown, allowZero: boolean): value is string {
  if (typeof value !== "string") return false;
  if (!/^(0|[1-9][0-9]{0,18})$/.test(value)) return false;
  if (!allowZero && value === "0") return false;
  return BigInt(value) <= maxDatabaseSequence;
}

export function hasValidUnicodeScalars(text: string): boolean {
  for (let index = 0; index < text.length; index += 1) {
    const unit = text.charCodeAt(index);
    if (unit >= 0xd800 && unit <= 0xdbff) {
      index += 1;
      const nextUnit = text.charCodeAt(index);
      if (!(nextUnit >= 0xdc00 && nextUnit <= 0xdfff)) return false;
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false;
    }
  }
  return true;
}

export function isBoundedScalarString(value: unknown, maxCodePoints: number): value is string {
  if (typeof value !== "string" || value.length > maxCodePoints * 2) return false;
  return hasValidUnicodeScalars(value) && Array.from(value).length <= maxCodePoints;
}
