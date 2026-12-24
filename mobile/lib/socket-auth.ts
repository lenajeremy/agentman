/**
 * How the web build authenticates the app's websocket.
 *
 * A browser's WebSocket cannot set an Authorization header, and a token in the
 * URL ends up in proxy access logs. It can offer subprotocols, so the web
 * build offers APP_SUBPROTOCOL plus the device token under
 * APP_TOKEN_SUBPROTOCOL_PREFIX. The relay (internal/relay/server.go) reads the
 * token and selects only APP_SUBPROTOCOL, so the token is never echoed back.
 */
export const APP_SUBPROTOCOL = "agentman.v1";
export const APP_TOKEN_SUBPROTOCOL_PREFIX = "agentman.token.";

export function webSocketProtocols(token: string): string[] {
  return [APP_SUBPROTOCOL, APP_TOKEN_SUBPROTOCOL_PREFIX + token];
}
