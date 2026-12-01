import * as Haptics from "expo-haptics";
import { useRouter } from "expo-router";
import { useCallback, useState } from "react";
import { Platform } from "react-native";

import type { Credentials } from "./client";
import { setPhoneName } from "./device";
import { useStore } from "./store";

/**
 * Pairing's last step, the same from a typed code, a scanned link or a
 * link opened from the camera: the phone keeps the Mac, takes the name
 * given to it, and opens on Today.
 */
export function usePairing() {
  const store = useStore();
  const router = useRouter();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const pairWith = useCallback(async (credentials: () => Promise<Credentials>, name?: string) => {
    setBusy(true);
    setError(null);
    try {
      const creds = await credentials();
      if (name?.trim()) setPhoneName(name);
      await store.signIn(creds);
      if (Platform.OS !== "web") {
        void Haptics.notificationAsync(Haptics.NotificationFeedbackType.Success).catch(() => {});
      }
      if (router.canDismiss()) router.dismissAll();
      router.replace("/");
    } catch (problem) {
      setError(problem instanceof Error ? problem.message : "Pairing didn't work. Try again.");
    } finally {
      setBusy(false);
    }
  }, [store, router]);

  return { busy, error, setError, pairWith };
}
