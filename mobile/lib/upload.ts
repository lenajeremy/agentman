/**
 * Handing an image to the relay.
 *
 * Kept apart from imagesource.ts, which pulls in the picker and the clipboard:
 * this is the part with a failure mode worth testing, and it needs nothing but
 * fetch to do it.
 */

/** Seals an image's bytes for the relay to keep: the box, and its key. */
export type Sealer = (bytes: Uint8Array) => Promise<{ box: Uint8Array; key: string }>;

/**
 * Hand one image to the relay and return the ticket for it.
 *
 * Sent as raw bytes with no JSON wrapper: base64 in a JSON body would inflate
 * it by a third, and the relay identifies the image from its own bytes rather
 * than from anything declared here.
 */
export async function uploadImage(
  relayUrl: string,
  token: string,
  base64: string,
  signal?: AbortSignal,
  seal?: Sealer,
): Promise<string> {
  // Sealed, with a key of its own that goes to the Mac in the sealed
  // message: the relay keeps a box it can't open.
  const sealed = seal ? await seal(decode(base64)) : null;
  const response = await fetch(`${relayUrl.replace(/\/+$/, "")}/upload`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": sealed ? "application/x-agentman-sealed" : "application/octet-stream",
    },
    // React Native's fetch types come from lib.dom, which does not list a
    // typed array in BodyInit — but its own convertRequestBody handles
    // ArrayBuffer and ArrayBufferView explicitly, so this is a typing gap
    // rather than an unsupported body.
    body: (sealed ? sealed.box : decode(base64)) as unknown as BodyInit,
    signal,
  });
  if (!response.ok) {
    const detail = await response.json().catch(() => null);
    throw new Error(detail?.error ?? "That image could not be sent.");
  }
  const body = await response.json();
  if (typeof body?.id !== "string" || body.id === "" || body.id.includes("~")) {
    throw new Error("The relay did not return an upload id.");
  }
  // The key rides with the id until the message is sealed (lib/client.ts).
  return sealed ? `${body.id}~${sealed.key}` : body.id;
}

/** base64 to bytes, without pulling in a polyfill for Buffer. */
function decode(base64: string): Uint8Array {
  const binary = globalThis.atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}
