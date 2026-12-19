import { randomBytes, timingSafeEqual } from 'node:crypto';

// The operator reads this code in the terminal and types it into the browser.
// Keep the default lifetime short enough that an unwatched terminal cannot be
// paired long after the server starts.
export const defaultCodeTtlMs = 5 * 60 * 1000;
export const sessionCookiePrefix = 'pi_web_';

function randomToken(bytes) {
  return randomBytes(bytes).toString('base64url');
}

function constantTimeEqual(left, right) {
  if (typeof left !== 'string' || typeof right !== 'string' || !left || !right) return false;
  const a = Buffer.from(left, 'utf8');
  const b = Buffer.from(right, 'utf8');
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}

// Parse the Cookie request header conservatively. Only the first spelling of a
// name is used, so a smuggled duplicate cannot override the session cookie.
export function parseCookies(header) {
  const cookies = new Map();
  if (typeof header !== 'string') return cookies;
  for (const part of header.split(';')) {
    const separator = part.indexOf('=');
    if (separator <= 0) continue;
    const name = part.slice(0, separator).trim();
    if (!name || cookies.has(name)) continue;
    cookies.set(name, part.slice(separator + 1).trim());
  }
  return cookies;
}

// In-memory one-time pairing state. Every mutation is synchronous, so Node's
// single-threaded request handling makes redemption atomic without locks.
export class PairingState {
  constructor({ clock = () => Date.now(), codeTtlMs = defaultCodeTtlMs, cookieName } = {}) {
    if (typeof clock !== 'function') throw new TypeError('clock must be a function');
    if (!Number.isFinite(codeTtlMs) || codeTtlMs <= 0) throw new RangeError('codeTtlMs must be a positive number');
    this._clock = clock;
    this._codeTtlMs = codeTtlMs;
    this.cookieName = cookieName ?? `${sessionCookiePrefix}${randomBytes(8).toString('hex')}`;
    this.expiresAt = null;
    this._code = null;
    this._active = false;
    this._consumed = false;
    this._session = null;
  }

  // Generate the code once the listener is actually bound, so the expiry
  // window starts when the URL can first be reached.
  begin() {
    if (this._active) return this;
    this._active = true;
    this.expiresAt = this._clock() + this._codeTtlMs;
    this._code = randomToken(24);
    return this;
  }

  // The live, unredeemed terminal code, or null once it has been consumed or
  // invalidated. Notifications must read it before pairing starts.
  get code() {
    return !this._active || this._consumed ? null : this._code;
  }

  get expired() {
    return this._active && this._clock() >= this.expiresAt;
  }

  get paired() {
    return this._session !== null;
  }

  // Consume the code on an exact match and return a fresh session token.
  // Invalid codes do not consume the code, so the legitimate operator can
  // still pair; expired or already consumed codes return null.
  redeem(candidate) {
    if (!this._active || this._consumed) return null;
    if (this.expired) {
      this.invalidate();
      return null;
    }
    if (!constantTimeEqual(candidate, this._code)) return null;
    this._consumed = true;
    this._code = null;
    this._session = randomToken(32);
    return this._session;
  }

  // Authorize a request by its Cookie header. Multiple connections may reuse
  // the same in-memory session; restarting the server drops it.
  authorize(cookieHeader) {
    if (this._session === null) return false;
    return constantTimeEqual(parseCookies(cookieHeader).get(this.cookieName), this._session);
  }

  invalidate() {
    this._active = false;
    this._consumed = true;
    this._code = null;
    this._session = null;
  }
}
