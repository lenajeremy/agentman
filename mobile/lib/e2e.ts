import { x25519 } from "@noble/curves/ed25519.js";
import { hkdf } from "@noble/hashes/hkdf.js";
import { hmac } from "@noble/hashes/hmac.js";
import { sha256 } from "@noble/hashes/sha2.js";

/**
 * The phone's half of sealing what it and its Mac say to each other, so the
 * relay between them can neither read nor change it. The Mac's half, and the
 * scheme, is internal/e2e; testdata/vectors.json there holds the two to the
 * same answers.
 *
 * Keys are X25519, from @noble/curves. The boxes are AES-256-GCM, done by
 * whatever Aead is handed in: natively on the phone (lib/e2e-native.ts), by
 * Node in tests. A box is the nonce, then the ciphertext and its tag, in
 * unpadded base64url.
 */

export interface Aead {
  /** Seals with a fresh 96-bit nonce; returns nonce, ciphertext and tag. */
  seal(key: Uint8Array, plaintext: Uint8Array, aad: Uint8Array): Promise<Uint8Array>;
  /** Opens what seal made, or throws. */
  open(key: Uint8Array, box: Uint8Array, aad: Uint8Array): Promise<Uint8Array>;
}

/** Random bytes, from the platform. */
export type Random = (length: number) => Uint8Array;

const SALT = utf8("agentman e2e v1");
const KEY_SIZE = 32;

/* ------------------------------- encoding ------------------------------- */

const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
const LOOKUP: Record<string, number> = Object.fromEntries([...ALPHABET].map((c, i) => [c, i]));

/** Unpadded base64url, as the Mac writes it. */
export function encode(bytes: Uint8Array): string {
  let out = "";
  let i = 0;
  for (; i + 2 < bytes.length; i += 3) {
    const n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    out += ALPHABET[n >> 18] + ALPHABET[(n >> 12) & 63] + ALPHABET[(n >> 6) & 63] + ALPHABET[n & 63];
  }
  if (bytes.length - i === 1) {
    const n = bytes[i] << 16;
    out += ALPHABET[n >> 18] + ALPHABET[(n >> 12) & 63];
  } else if (bytes.length - i === 2) {
    const n = (bytes[i] << 16) | (bytes[i + 1] << 8);
    out += ALPHABET[n >> 18] + ALPHABET[(n >> 12) & 63] + ALPHABET[(n >> 6) & 63];
  }
  return out;
}

/** Reads encode's form; throws on anything else. */
export function decode(text: string): Uint8Array {
  if (text.length % 4 === 1) throw new Error("e2e: malformed base64url");
  const out = new Uint8Array(Math.floor((text.length * 3) / 4));
  let bits = 0;
  let value = 0;
  let at = 0;
  for (const char of text) {
    const digit = LOOKUP[char];
    if (digit === undefined) throw new Error("e2e: malformed base64url");
    value = (value << 6) | digit;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out[at++] = (value >> bits) & 0xff;
    }
  }
  return out;
}

/** UTF-8 bytes of text. */
export function utf8(text: string): Uint8Array {
  return new TextEncoder().encode(text);
}

/** Text from UTF-8 bytes: TextDecoder where there is one, which Hermes
 *  may not have, and otherwise written out, a chunk of characters at a
 *  time, since a sealed event can be megabytes. */
export function fromUtf8(bytes: Uint8Array): string {
  const Decoder = (globalThis as { TextDecoder?: typeof TextDecoder }).TextDecoder;
  if (Decoder) return new Decoder().decode(bytes);
  const parts: string[] = [];
  const units = new Uint16Array(8192);
  let n = 0;
  for (let i = 0; i < bytes.length; ) {
    const byte = bytes[i++];
    let code: number;
    if (byte < 0x80) code = byte;
    else if (byte < 0xe0) code = ((byte & 0x1f) << 6) | (bytes[i++] & 0x3f);
    else if (byte < 0xf0) code = ((byte & 0x0f) << 12) | ((bytes[i++] & 0x3f) << 6) | (bytes[i++] & 0x3f);
    else code = ((byte & 0x07) << 18) | ((bytes[i++] & 0x3f) << 12) | ((bytes[i++] & 0x3f) << 6) | (bytes[i++] & 0x3f);
    if (code > 0xffff) {
      code -= 0x10000;
      units[n++] = 0xd800 + (code >> 10);
      units[n++] = 0xdc00 + (code & 0x3ff);
    } else {
      units[n++] = code;
    }
    if (n >= units.length - 2) {
      parts.push(String.fromCharCode.apply(null, Array.from(units.subarray(0, n))));
      n = 0;
    }
  }
  parts.push(String.fromCharCode.apply(null, Array.from(units.subarray(0, n))));
  return parts.join("");
}

function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0));
  let at = 0;
  for (const part of parts) {
    out.set(part, at);
    at += part.length;
  }
  return out;
}

/* --------------------------------- keys --------------------------------- */

/** A new private key, from random bytes. */
export function newPrivateKey(random: Random): Uint8Array {
  return random(KEY_SIZE);
}

export function publicKey(privateKey: Uint8Array): Uint8Array {
  return x25519.getPublicKey(privateKey);
}

/** The key the phone and its Mac share, bound to both public keys. */
export function deviceKey(privateKey: Uint8Array, macPub: Uint8Array): Uint8Array {
  const phonePub = publicKey(privateKey);
  const shared = x25519.getSharedSecret(privateKey, macPub);
  return hkdf(sha256, shared, SALT, concat(utf8("device\0"), macPub, phonePub), KEY_SIZE);
}

/** The key the phone seals its requests with in one session. */
export function requestKey(device: Uint8Array, session: Uint8Array): Uint8Array {
  return hkdf(sha256, device, SALT, concat(utf8("requests\0"), session), KEY_SIZE);
}

/** Proof, for the Mac, that this phone saw the secret in its QR code. */
export function pairProof(secret: Uint8Array, phonePub: Uint8Array, macPub: Uint8Array): Uint8Array {
  return hmac(sha256, secret, concat(utf8("pair\0"), phonePub, macPub));
}

export const aad = {
  session: (phonePub: Uint8Array) => concat(utf8("session\0"), phonePub),
  request: (id: string) => utf8("request\0" + id),
  event: (id: string, replyTo: string) => utf8("event\0" + id + "\0" + replyTo),
};

export function sameBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

/* ------------------------------- sessions ------------------------------- */

/** What the phone keeps, per Mac, to seal with it. */
export interface SealingKeys {
  /** This phone's private key for that Mac. */
  key: string;
  /** The Mac's public key, once known: from its QR code, or its first
   *  answer. Known, the phone never talks to that Mac unsealed again. */
  mac?: string;
  /** The one-time secret from the QR code, until the first session. */
  secret?: string;
}

export interface Sealed {
  k: string;
  b: string;
}

/** The answer to e2e_open. */
export interface SessionAnswer {
  mac: string;
  box: string;
}

/**
 * One session with a Mac: opened by asking, then sealing requests and
 * opening events until the connection ends or the Mac says to open again.
 */
export class Session {
  private nonce = "";
  private id = "";
  private reqKey: Uint8Array | null = null;
  private epoch = "";
  private group: Uint8Array | null = null;
  private seq = 0;
  private last = 0;

  private readonly aead: Aead;
  private readonly random: Random;
  keys: SealingKeys;

  constructor(aead: Aead, random: Random, keys: SealingKeys) {
    this.aead = aead;
    this.random = random;
    this.keys = keys;
  }

  /** Keeps other keys from now on: the Mac's, once learned, with the
   *  secret spent. */
  remember(keys: SealingKeys): void {
    this.keys = keys;
  }

  /** Whether a session is open. */
  get ready(): boolean {
    return this.reqKey !== null;
  }

  /** The e2e_open request's body: a fresh nonce, and proof of the QR
   *  secret, if there is one. */
  ask(): { pub: string; nonce: string; proof?: string } {
    this.reqKey = null;
    this.group = null;
    this.nonce = encode(this.random(16));
    const priv = decode(this.keys.key);
    const pub = publicKey(priv);
    const request: { pub: string; nonce: string; proof?: string } = { pub: encode(pub), nonce: this.nonce };
    if (this.keys.secret && this.keys.mac) {
      request.proof = encode(pairProof(decode(this.keys.secret), pub, decode(this.keys.mac)));
    }
    return request;
  }

  /**
   * Takes the Mac's answer. Returns the keys to keep from now on (the Mac's
   * pinned, the secret spent), or throws: an answer from another key than
   * the one pinned, or one that doesn't open, is not the Mac's.
   */
  async accept(answer: SessionAnswer): Promise<SealingKeys> {
    const macPub = decode(answer.mac);
    if (macPub.length !== KEY_SIZE) throw new Error("e2e: malformed Mac key");
    if (this.keys.mac && !sameBytes(macPub, decode(this.keys.mac))) {
      throw new Error("e2e: answered with another key than this Mac's");
    }
    const priv = decode(this.keys.key);
    const device = deviceKey(priv, macPub);
    const plain = await this.aead.open(device, decode(answer.box), aad.session(publicKey(priv)));
    const grant = JSON.parse(fromUtf8(plain)) as { nonce?: string; session?: string; epoch?: string; group?: string; seq?: unknown };
    if (grant.nonce !== this.nonce || !grant.session || !grant.epoch || !grant.group) {
      throw new Error("e2e: the answer is to another request");
    }
    const since = grant.seq ?? 0;
    if (typeof since !== "number" || !Number.isSafeInteger(since) || since < 0) {
      throw new Error("e2e: malformed session");
    }
    const group = decode(grant.group);
    if (group.length !== KEY_SIZE) throw new Error("e2e: malformed group key");
    this.id = grant.session;
    this.reqKey = requestKey(device, decode(grant.session));
    this.epoch = grant.epoch;
    this.group = group;
    this.seq = 0;
    // Only events sealed after this session was granted: one from before,
    // kept by the relay and played again, is refused.
    this.last = since;
    return { key: this.keys.key, mac: answer.mac };
  }

  /** Seals a request for frame id. */
  async seal(id: string, request: unknown): Promise<Sealed> {
    if (!this.reqKey) throw new Error("e2e: no session");
    this.seq += 1;
    const body = utf8(JSON.stringify({ s: this.seq, p: request }));
    const box = await this.aead.seal(this.reqKey, body, aad.request(id));
    return { k: this.id, b: encode(box) };
  }

  /**
   * Opens an event sealed for frame id. "elsewhere" is one sealed under a
   * group key this session doesn't hold: the Mac has moved on, and a
   * session is to be opened again. Throws on one that doesn't open or
   * comes out of order.
   */
  async open(id: string, replyTo: string, sealed: Sealed): Promise<unknown | "elsewhere"> {
    if (!this.group || sealed.k !== this.epoch) return "elsewhere";
    const plain = await this.aead.open(this.group, decode(sealed.b), aad.event(id, replyTo));
    const body = JSON.parse(fromUtf8(plain)) as { s?: number; p?: unknown };
    if (typeof body.s !== "number" || body.s <= this.last) throw new Error("e2e: event replayed");
    this.last = body.s;
    return body.p;
  }
}
