import assert from "node:assert/strict";
import test from "node:test";

import {
  DEFAULT_RELAY,
  normalizeCredentials,
  normalizeRelayUrl,
  pairingProblem,
  parsePairingPayload,
} from "./pairing.ts";

test("hostnames default to HTTPS and websocket schemes canonicalize", () => {
  assert.equal(normalizeRelayUrl("relay.example.com/"), "https://relay.example.com");
  assert.equal(normalizeRelayUrl("wss://relay.example.com/base/"), "https://relay.example.com/base");
});

test("cleartext is limited to actual loopback hosts", () => {
  assert.equal(normalizeRelayUrl("http://localhost:8787"), "http://localhost:8787");
  assert.equal(normalizeRelayUrl("ws://127.8.9.10:8787"), "http://127.8.9.10:8787");
  assert.equal(normalizeRelayUrl("http://[::1]:8787"), "http://[::1]:8787");
  assert.throws(() => normalizeRelayUrl("http://relay.example.com"), /HTTPS is required/);
  assert.throws(() => normalizeRelayUrl("http://192.168.1.10:8787"), /HTTPS is required/);
});

test("relay bases reject credential and routing confusion", () => {
  assert.throws(() => normalizeRelayUrl("https://user:pass@relay.example.com"), /cannot contain/);
  assert.throws(() => normalizeRelayUrl("https://relay.example.com?next=evil"), /cannot contain/);
  assert.throws(() => normalizeRelayUrl("ftp://relay.example.com"), /must use HTTPS/);
});

test("pairing payload matches the exact deep-link route", () => {
  assert.deepEqual(parsePairingPayload("agentman://pair?token=once"), {
    relayUrl: DEFAULT_RELAY,
    token: "once",
  });
  assert.deepEqual(
    parsePairingPayload(
      "agentman://pair?relay=http%3A%2F%2Flocalhost%3A8787&token=local",
    ),
    { relayUrl: "http://localhost:8787", token: "local" },
  );
  assert.equal(parsePairingPayload("agentman://pairing?token=once"), null);
  assert.equal(
    parsePairingPayload("agentman://pair?relay=http%3A%2F%2Fexample.com&token=once"),
    null,
  );
});

test("stored credentials are normalized and insecure legacy values are rejected", () => {
  assert.deepEqual(normalizeCredentials({ relayUrl: "relay.example.com/", token: "device" }), {
    relayUrl: "https://relay.example.com",
    token: "device",
  });
  assert.equal(
    normalizeCredentials({ relayUrl: "http://relay.example.com", token: "device" }),
    null,
  );
  assert.equal(normalizeCredentials({ relayUrl: "https://relay.example.com", token: "" }), null);
  assert.equal(
    normalizeCredentials({ relayUrl: "https://relay.example.com", token: "bad\r\nheader" }),
    null,
  );
  assert.equal(parsePairingPayload("agentman://pair?token=bad%0Aheader"), null);
});

test("a code from a Mac that seals carries its key and secret, together or not at all", () => {
  const mac = "js2NqtqUd5oNjqoWtw7UlvbRh8L0bO3vdWXQLQyaqFg";
  const secret = "AAAAAAAAAAAAAAAAAAAAAA";
  assert.deepEqual(parsePairingPayload(`agentman://pair?token=once&k=${mac}&s=${secret}`), {
    relayUrl: DEFAULT_RELAY, token: "once", mac, secret,
  });
  assert.deepEqual(parsePairingPayload(`agentman://pair?token=once&k=${mac}`), { relayUrl: DEFAULT_RELAY, token: "once" });
  assert.deepEqual(parsePairingPayload(`agentman://pair?token=once&k=short&s=${secret}`), { relayUrl: DEFAULT_RELAY, token: "once" });
});

test("stored sealing keys survive, and malformed ones are dropped", () => {
  const key = "posD-Btwgg-OkMFbBgQsYJ65IrKyFSIIhkZCQYs7xHQ";
  const mac = "js2NqtqUd5oNjqoWtw7UlvbRh8L0bO3vdWXQLQyaqFg";
  const kept = normalizeCredentials({ relayUrl: "https://relay.example", token: "t", e2e: { key, mac } });
  assert.deepEqual(kept?.e2e, { key, mac });
  const bad = normalizeCredentials({ relayUrl: "https://relay.example", token: "t", e2e: { key: "x" } });
  assert.equal(bad?.e2e, undefined);
  // A secret without the Mac's key is no use, and not kept.
  const orphan = normalizeCredentials({ relayUrl: "https://relay.example", token: "t", e2e: { key, secret: "AAAAAAAAAAAAAAAAAAAAAA" } });
  assert.deepEqual(orphan?.e2e, { key });
});

test("a code the relay turns down is said in the app's words", () => {
  assert.match(pairingProblem(403, "pairing code is not valid — generate a fresh one with `am pair`"), /^Invalid or expired code/);
  assert.equal(pairingProblem(429), "Too many attempts. Wait a minute, then try a new code.");
  assert.equal(
    pairingProblem(503, "the computer that made this code isn't connected right now — try again in a moment"),
    "The computer that made this code isn't connected right now — try again in a moment.",
  );
  assert.match(pairingProblem(500), /Generate a new code on your Mac/);
});
