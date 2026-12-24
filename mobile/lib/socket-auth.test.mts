import assert from "node:assert/strict";
import test from "node:test";

import {
  APP_SUBPROTOCOL,
  APP_TOKEN_SUBPROTOCOL_PREFIX,
  webSocketProtocols,
} from "./socket-auth.ts";

test("the web socket offers the app protocol first and the token second", () => {
  assert.deepEqual(webSocketProtocols("abc.def"), [
    "agentman.v1",
    "agentman.token.abc.def",
  ]);
  assert.equal(webSocketProtocols("x")[0], APP_SUBPROTOCOL);
  assert.ok(webSocketProtocols("x")[1].startsWith(APP_TOKEN_SUBPROTOCOL_PREFIX));
});

test("a device token is a legal subprotocol name", () => {
  // RFC 6455 subprotocols are RFC 7230 tokens. Device tokens are base64url
  // plus '.', which the browser accepts without throwing a SyntaxError.
  const tchar = /^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/;
  for (const protocol of webSocketProtocols("eyJhIjoxfQ.c2lnX-_")) {
    assert.match(protocol, tchar);
  }
});
