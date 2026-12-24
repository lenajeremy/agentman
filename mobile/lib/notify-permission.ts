/**
 * Asking for notifications the way people say yes: never at launch, before
 * anything explains them, but once the phone is paired, on a screen that
 * shows what they look like and says what they're for
 * (app/allow-notifications). iOS puts no words of ours on its own question,
 * so that screen is the only place to say why.
 */

import AsyncStorage from "@react-native-async-storage/async-storage";
import * as Notifications from "expo-notifications";
import { Platform } from "react-native";

import { notifyState, type NotifyPermission } from "./notify-state";

export type { NotifyPermission };

const OFFERED = "agentman.notifications.offered";

export async function notifyPermission(): Promise<NotifyPermission> {
  if (Platform.OS === "web") return "denied";
  const permission = await Notifications.getPermissionsAsync();
  return notifyState(permission, permission.ios?.status === Notifications.IosAuthorizationStatus.PROVISIONAL);
}

/** iOS's own question, now: only after the user has said they want them. */
export async function askForNotifications(): Promise<boolean> {
  if (Platform.OS === "web") return false;
  const answer = await Notifications.requestPermissionsAsync({
    ios: { allowAlert: true, allowSound: true, allowBadge: true },
  });
  return answer.granted;
}

/** Whether the screen that offers notifications has been shown on this
 *  phone: once is enough, whichever way it went. Settings keeps the offer. */
export async function wasOffered(): Promise<boolean> {
  return (await AsyncStorage.getItem(OFFERED).catch(() => null)) === "1";
}

export async function markOffered(): Promise<void> {
  await AsyncStorage.setItem(OFFERED, "1").catch(() => {});
}
