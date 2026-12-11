import AsyncStorage from "@react-native-async-storage/async-storage";
import Feather from "@expo/vector-icons/Feather";
import * as LocalAuthentication from "expo-local-authentication";
import { createContext, ReactNode, useCallback, useContext, useEffect, useRef, useState } from "react";
import { AppState, Platform, StyleSheet, Text, View } from "react-native";

import { useStyles, useTheme } from "../lib/appearance";
import { LockState, nextLockState } from "../lib/app-lock-policy";
import { simulatorLocked, simulatorRoute } from "../lib/simulator";
import { font, Palette, radius, scaled, size, space } from "../lib/theme";
import { BrandMark } from "./BrandMark";
import { MotionPressable } from "./MotionPressable";

/**
 * Face ID for Agentman, if the user turns it on: whoever holds the phone,
 * unlocked, otherwise has its paired Macs' agents. The app opens locked and
 * locks again after time away; until Face ID or the passcode says so, a
 * cover hides it. With the lock on, the cover also hides the app's screens
 * in the app switcher while it is away. Connections carry on underneath, so
 * nothing has to load again once it opens.
 */

const STORAGE_KEY = "agentman.appLock";

interface AppLockValue {
  /** Whether the user turned the lock on. */
  enabled: boolean;
  /** Turns it on, once Face ID or the passcode works, or off. Returns why
   *  not, or null. */
  setEnabled(next: boolean): Promise<string | null>;
  /** What unlocks it here: "Face ID", "Touch ID", or "Passcode". */
  method: string;
  /** Whether the app is hidden now: locked, or, with the lock on, away. A
   *  pop-up (a menu, a viewer) is drawn above everything, the cover too, so
   *  each one hides itself while this is, from the app switcher too. */
  hidden: boolean;
}

const AppLockContext = createContext<AppLockValue>({
  enabled: false,
  setEnabled: async () => "Not available here.",
  method: "Face ID",
  hidden: false,
});

export function useAppLock(): AppLockValue {
  return useContext(AppLockContext);
}

async function unlockMethod(): Promise<string> {
  try {
    const kinds = await LocalAuthentication.supportedAuthenticationTypesAsync();
    if (kinds.includes(LocalAuthentication.AuthenticationType.FACIAL_RECOGNITION)) return "Face ID";
    if (kinds.includes(LocalAuthentication.AuthenticationType.FINGERPRINT)) return "Touch ID";
  } catch {}
  return "Passcode";
}

async function authenticate(prompt: string): Promise<boolean> {
  try {
    const result = await LocalAuthentication.authenticateAsync({ promptMessage: prompt, disableDeviceFallback: false });
    return result.success;
  } catch {
    return false;
  }
}

export function AppLockProvider({ children }: { children: ReactNode }) {
  const supported = Platform.OS === "ios" || Platform.OS === "android";
  const [enabled, setEnabledState] = useState(false);
  const [loaded, setLoaded] = useState(!supported);
  const [state, setState] = useState<LockState>({ locked: false, awaySince: null });
  const [away, setAway] = useState(false);
  const [method, setMethod] = useState("Face ID");
  const asking = useRef(false);
  const enabledRef = useRef(false);

  useEffect(() => {
    if (!supported) return;
    void unlockMethod().then(setMethod);
    AsyncStorage.getItem(STORAGE_KEY)
      .then((stored) => {
        const on = stored === "on" || simulatorLocked();
        enabledRef.current = on;
        setEnabledState(on);
        setState((current) => nextLockState(current, { type: "launch" }, on));
      })
      .catch(() => {})
      .finally(() => setLoaded(true));
  }, [supported]);

  const unlock = useCallback(async () => {
    if (asking.current) return;
    asking.current = true;
    const ok = await authenticate("Unlock Agentman");
    asking.current = false;
    if (ok) setState({ locked: false, awaySince: null });
  }, []);

  useEffect(() => {
    if (!supported) return;
    const subscription = AppState.addEventListener("change", (next) => {
      // The Face ID sheet itself makes the app inactive: not time away.
      if (asking.current) return;
      setAway(next !== "active");
      if (next === "background") {
        setState((current) => nextLockState(current, { type: "background", at: Date.now() }, enabledRef.current));
      } else if (next === "active") {
        setState((current) => nextLockState(current, { type: "active", at: Date.now() }, enabledRef.current));
      }
    });
    return () => subscription.remove();
  }, [supported]);

  // Asks as soon as it locks, while the app is in front; not in a simulator
  // started for screenshots, where nothing can answer.
  useEffect(() => {
    if (state.locked && !away && loaded && !simulatorRoute()) void unlock();
  }, [state.locked, away, loaded, unlock]);

  const setEnabled = useCallback(async (next: boolean): Promise<string | null> => {
    if (!supported) return "Not available here.";
    if (next) {
      // No passcode, no lock: Face ID itself needs one.
      const level = await LocalAuthentication.getEnrolledLevelAsync().catch(() => LocalAuthentication.SecurityLevel.NONE);
      if (level === LocalAuthentication.SecurityLevel.NONE) {
        return "Set a passcode for this phone first, in the Settings app.";
      }
      asking.current = true;
      const ok = await authenticate(`Use ${method} for Agentman`);
      asking.current = false;
      if (!ok) return "Authentication failed. App Lock remains off.";
    }
    enabledRef.current = next;
    setEnabledState(next);
    if (!next) setState({ locked: false, awaySince: null });
    await AsyncStorage.setItem(STORAGE_KEY, next ? "on" : "off").catch(() => {});
    return null;
  }, [supported, method]);

  // Until the choice is read, nothing shows: a phone with the lock on must
  // not flash the app before the cover. With the lock on, the cover also
  // hides the app while it is away, from the app switcher.
  const covered = !loaded || state.locked || (away && enabled);
  return (
    <AppLockContext.Provider value={{ enabled, setEnabled, method, hidden: loaded && (state.locked || (away && enabled)) }}>
      {children}
      {covered ? <LockCover locked={loaded && state.locked} method={method} onUnlock={() => void unlock()} /> : null}
    </AppLockContext.Provider>
  );
}

function LockCover({ locked, method, onUnlock }: { locked: boolean; method: string; onUnlock(): void }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  return (
    <View style={styles.cover} accessibilityViewIsModal>
      <BrandMark size={40} />
      {locked ? (
        <>
          <Text style={styles.title}>Agentman is locked</Text>
          <MotionPressable onPress={onUnlock} style={styles.button} accessibilityRole="button"
            accessibilityLabel={`Unlock with ${method}`}>
            <Feather name="unlock" size={16} color={color.onInverse} />
            <Text style={styles.buttonText}>Unlock with {method}</Text>
          </MotionPressable>
        </>
      ) : null}
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    cover: {
      ...StyleSheet.absoluteFill,
      backgroundColor: c.paper,
      alignItems: "center",
      justifyContent: "center",
      gap: space.lg,
      zIndex: 1000,
    },
    title: { ...font.sansMedium, fontSize: size.title, color: c.text },
    button: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      paddingHorizontal: space.lg,
      paddingVertical: scaled(12),
      borderRadius: radius.pill,
      backgroundColor: c.inverse,
    },
    buttonText: { ...font.sansMedium, fontSize: size.body, color: c.onInverse },
  });
