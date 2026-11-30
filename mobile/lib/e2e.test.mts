import assert from "node:assert/strict";
import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { test } from "node:test";

import {
  aad, type Aead, decode, deviceKey, encode, fromUtf8, pairProof, publicKey, requestKey, Session, utf8,
} from "./e2e.ts";

/** AES-256-GCM by Node, in the phone's box layout. With a fixed nonce, the
 *  vectors' boxes come out exactly. */
function nodeAead(fixedNonce?: Uint8Array): Aead {
  return {
    async seal(key, plaintext, data) {
      const nonce = fixedNonce ?? randomBytes(12);
      const cipher = createCipheriv("aes-256-gcm", key, nonce);
      cipher.setAAD(data);
      const body = Buffer.concat([cipher.update(plaintext), cipher.final()]);
      return new Uint8Array(Buffer.concat([nonce, body, cipher.getAuthTag()]));
    },
    async open(key, box, data) {
      const decipher = createDecipheriv("aes-256-gcm", key, box.subarray(0, 12));
      decipher.setAAD(data);
      decipher.setAuthTag(box.subarray(box.length - 16));
      return new Uint8Array(Buffer.concat([decipher.update(box.subarray(12, box.length - 16)), decipher.final()]));
    },
  };
}

const random = (n: number) => new Uint8Array(randomBytes(n));
const vectors = JSON.parse(readFileSync(new URL("../../internal/e2e/testdata/vectors.json", import.meta.url), "utf8"));

test("base64url round-trips, as the Mac writes it", () => {
  for (const length of [0, 1, 2, 3, 4, 31, 32, 33]) {
    const bytes = random(length);
    assert.deepEqual(decode(encode(bytes)), bytes);
    assert.equal(encode(bytes), Buffer.from(bytes).toString("base64url"));
  }
  assert.throws(() => decode("a"));
  assert.throws(() => decode("ab+c"));
});

test("UTF-8 comes back as it went, past the chunk and the BMP", () => {
  const text = "héllo — 你好 🙂 ".repeat(2000);
  const bytes = utf8(text);
  assert.equal(fromUtf8(bytes), text);
  const saved = globalThis.TextDecoder;
  // The written-out path, as on Hermes.
  (globalThis as { TextDecoder?: unknown }).TextDecoder = undefined;
  try {
    assert.equal(fromUtf8(bytes), text);
  } finally {
    (globalThis as { TextDecoder?: unknown }).TextDecoder = saved;
  }
});

test("keys and proof match the Mac's", () => {
  const phonePriv = decode(vectors.phonePrivate);
  const macPub = decode(vectors.macPublic);
  assert.equal(encode(publicKey(phonePriv)), vectors.phonePublic);
  assert.equal(encode(publicKey(decode(vectors.macPrivate))), vectors.macPublic);
  const device = deviceKey(phonePriv, macPub);
  assert.equal(encode(device), vectors.deviceKey);
  assert.equal(encode(requestKey(device, decode(vectors.session))), vectors.requestKey);
  assert.equal(encode(pairProof(decode(vectors.secret), publicKey(phonePriv), macPub)), vectors.proof);
});

test("boxes match the Mac's, both ways", async () => {
  const aead = nodeAead(decode(vectors.nonce));
  const plain = utf8(vectors.plaintext);
  const requestBox = await aead.seal(decode(vectors.requestKey), plain, aad.request(vectors.requestId));
  assert.equal(encode(requestBox), vectors.requestBox);
  const event = await aead.open(decode(vectors.group), decode(vectors.eventBox), aad.event(vectors.eventId, vectors.replyTo));
  assert.equal(fromUtf8(event), vectors.plaintext);
  const session = await aead.open(decode(vectors.deviceKey), decode(vectors.sessionBox), aad.session(decode(vectors.phonePublic)));
  assert.equal(fromUtf8(session), vectors.plaintext);
});

/** A Mac's side, enough to answer a session and seal an event. */
async function macAnswer(macPriv: Uint8Array, request: { pub: string; nonce: string }, grant: object) {
  const aead = nodeAead();
  const phonePub = decode(request.pub);
  // deviceKey is the phone's side; the Mac's binds the same two keys, in
  // the same order, from its own private key.
  const { x25519 } = await import("@noble/curves/ed25519.js");
  const { hkdf } = await import("@noble/hashes/hkdf.js");
  const { sha256 } = await import("@noble/hashes/sha2.js");
  const macPub = publicKey(macPriv);
  const shared = x25519.getSharedSecret(macPriv, phonePub);
  const info = new Uint8Array([...utf8("device\0"), ...macPub, ...phonePub]);
  const key = hkdf(sha256, shared, utf8("agentman e2e v1"), info, 32);
  const box = await aead.seal(key, utf8(JSON.stringify({ nonce: request.nonce, ...grant })), aad.session(phonePub));
  return { answer: { mac: encode(macPub), box: encode(box) }, key };
}

test("a session: asked, answered, sealing and opening, and refusing", async () => {
  const aead = nodeAead();
  const macPriv = random(32);
  const secret = random(16);
  const keys = { key: encode(random(32)), mac: encode(publicKey(macPriv)), secret: encode(secret) };
  const session = new Session(aead, random, keys);
  const request = session.ask();
  assert.ok(request.proof, "a scanned code's secret is proved");
  assert.equal(request.proof, encode(pairProof(secret, decode(request.pub), publicKey(macPriv))));

  const group = random(32);
  // The Mac had sealed 3 events with this group key before this session.
  const { answer } = await macAnswer(macPriv, request, { session: encode(random(16)), epoch: "e1", group: encode(group), seq: 3 });
  const kept = await session.accept(answer);
  assert.equal(kept.secret, undefined, "the secret is spent");
  assert.equal(kept.mac, keys.mac);
  assert.ok(session.ready);

  // An event sealed with the group key opens; one replayed doesn't.
  const sealEvent = async (s: number, id: string) => ({
    k: "e1", b: encode(await aead.seal(group, utf8(JSON.stringify({ s, p: { type: "sessions" } })), aad.event(id, ""))),
  });
  // One sealed before this session, kept by the relay and played again,
  // is refused; the first after it opens; a replay of that is refused.
  await assert.rejects(session.open("f0", "", await sealEvent(3, "f0")));
  assert.deepEqual(await session.open("f1", "", await sealEvent(4, "f1")), { type: "sessions" });
  await assert.rejects(session.open("f2", "", await sealEvent(4, "f2")));
  // Under another frame's id, it doesn't open: the relay can't move it.
  await assert.rejects(session.open("other", "", await sealEvent(5, "f3")));
  assert.equal(await session.open("f4", "", { k: "e2", b: "" }), "elsewhere");

  // An answer from another key than the pinned one is refused.
  const impostor = random(32);
  const again = new Session(aead, random, kept);
  const second = again.ask();
  assert.equal(second.proof, undefined, "no secret, no proof");
  const { answer: forged } = await macAnswer(impostor, second, { session: "s", epoch: "e", group: encode(group) });
  await assert.rejects(again.accept(forged));
  // An answer to another request is refused.
  const stale = await macAnswer(macPriv, { pub: second.pub, nonce: "AAAAAAAAAAAAAAAAAAAAAA" }, { session: "s", epoch: "e", group: encode(group) });
  await assert.rejects(again.accept(stale.answer));
});
