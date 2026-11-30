import { AESEncryptionKey, AESSealedData, aesDecryptAsync, aesEncryptAsync, getRandomBytes } from "expo-crypto";

import { type Aead, encode, type Random, utf8 } from "./e2e";

/**
 * Sealing done by the platform: AES-GCM in native code (CryptoKit on iOS),
 * so a megabyte event opens without holding up the JavaScript thread, and
 * randomness from the system.
 */

/** Imported keys, by their bytes: a session uses two, and importing one is
 *  a trip across the bridge. */
const imported = new Map<string, Promise<AESEncryptionKey>>();

function importKey(bytes: Uint8Array): Promise<AESEncryptionKey> {
  const id = encode(bytes);
  let key = imported.get(id);
  if (!key) {
    key = AESEncryptionKey.import(bytes);
    imported.set(id, key);
    // A handful is all that is ever live: the group key and this session's.
    while (imported.size > 8) imported.delete(imported.keys().next().value as string);
  }
  return key;
}

export const nativeAead: Aead = {
  async seal(key, plaintext, aad) {
    const sealed = await aesEncryptAsync(plaintext, await importKey(key), {
      nonce: { length: 12 }, tagLength: 16, additionalData: aad,
    });
    return await sealed.combined("bytes");
  },
  async open(key, box, aad) {
    const sealed = AESSealedData.fromCombined(box, { ivLength: 12, tagLength: 16 });
    return await aesDecryptAsync(sealed, await importKey(key), { output: "bytes", additionalData: aad });
  },
};

export const nativeRandom: Random = (length) => getRandomBytes(length);

/** Seals an upload with a key of its own (lib/upload.ts). */
export async function sealUpload(bytes: Uint8Array): Promise<{ box: Uint8Array; key: string }> {
  const key = nativeRandom(32);
  return { box: await nativeAead.seal(key, bytes, utf8("upload")), key: encode(key) };
}
