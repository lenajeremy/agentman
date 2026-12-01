import AsyncStorage from "@react-native-async-storage/async-storage";
import Constants from "expo-constants";
import { Platform } from "react-native";

import type { DeviceInfo } from "./protocol";

/**
 * What this phone says about itself, for the Mac's list of devices: its name
 * where the system gives it (iOS gives "iPhone" unless the app may read the
 * name the user chose), the kind of device, and the system's version.
 */
/** The name the user gave this phone, for the Mac's list: iOS gives every
 *  app the same "iPhone". Kept on the phone; read once as the app starts. */
const PHONE_NAME_KEY = "agentman.phoneName.v1";
let chosenName: string | null = null;
void AsyncStorage.getItem(PHONE_NAME_KEY)
  .then((value) => {
    if (value?.trim() && chosenName === null) chosenName = value.trim();
  })
  .catch(() => {});

/** The name this phone goes by on the Mac. */
export function phoneName(): string {
  return chosenName ?? Constants.deviceName?.trim() ?? (Platform.OS === "ios" ? "iPhone" : "Phone");
}

/** Name this phone; empty goes back to the system's name. Said to each Mac
 *  as it next connects. */
export function setPhoneName(name: string): void {
  const kept = name.trim().slice(0, 64);
  chosenName = kept || null;
  void (kept ? AsyncStorage.setItem(PHONE_NAME_KEY, kept) : AsyncStorage.removeItem(PHONE_NAME_KEY)).catch(() => {});
}

export function deviceInfo(): DeviceInfo {
  // The web build has no platform constants at all.
  const constants = (Platform.constants ?? {}) as { interfaceIdiom?: string; Model?: string; Brand?: string };
  let model: string | undefined;
  if (Platform.OS === "ios") {
    model = constants.interfaceIdiom === "pad" ? "iPad" : "iPhone";
  } else if (constants.Model) {
    model = constants.Brand && !constants.Model.toLowerCase().startsWith(constants.Brand.toLowerCase())
      ? `${capitalised(constants.Brand)} ${constants.Model}`
      : constants.Model;
  }
  const name = chosenName ?? Constants.deviceName?.trim();
  return {
    ...(name ? { name: name.slice(0, 128) } : {}),
    ...(model ? { model: model.slice(0, 128) } : {}),
    platform: Platform.OS,
    os: String(Platform.Version).slice(0, 32),
  };
}

function capitalised(word: string): string {
  return word.charAt(0).toUpperCase() + word.slice(1);
}
