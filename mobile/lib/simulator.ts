import Constants from "expo-constants";
import { Platform, Settings } from "react-native";

/**
 * The route a simulator was started on with `-AGENTMAN_OPEN <route>`, for
 * screenshots and tests, where nothing can be tapped from outside; null on a
 * phone, or a simulator started as usual. Started this way the app asks for
 * nothing either: a permission prompt would cover the screen, and nothing
 * outside can answer it.
 */
export function simulatorRoute(): string | null {
  if (Platform.OS !== "ios" || Constants.isDevice) return null;
  const route = Settings.get("AGENTMAN_OPEN");
  return typeof route === "string" && route.startsWith("/") ? route : null;
}

/**
 * A second route, `-AGENTMAN_THEN <route>`, opened over the first once it has
 * loaded: a sheet over a screen, such as a run of steps over its task.
 */
export function simulatorThen(): string | null {
  if (simulatorRoute() === null) return null;
  const route = Settings.get("AGENTMAN_THEN");
  return typeof route === "string" && route.startsWith("/") ? route : null;
}

/**
 * The appearance a simulator was started in with `-AGENTMAN_APPEARANCE
 * light|dark`, for screenshots of both themes; null otherwise. The app keeps
 * its own setting, so the simulator's appearance alone does not change it.
 */
/** The theme a simulator started with `-AGENTMAN_LOOK site|classic` shows,
 *  for screenshots; null otherwise. */
export function simulatorLook(): "site" | "classic" | null {
  if (Platform.OS !== "ios" || Constants.isDevice) return null;
  const value = Settings.get("AGENTMAN_LOOK");
  return value === "site" || value === "classic" ? value : null;
}

export function simulatorAppearance(): "light" | "dark" | null {
  if (Platform.OS !== "ios" || Constants.isDevice) return null;
  const value = Settings.get("AGENTMAN_APPEARANCE");
  return value === "light" || value === "dark" ? value : null;
}

/**
 * How far down a settings page a simulator started with `-AGENTMAN_SCROLL
 * <points>` opens it, for screenshots of what lies below the fold; 0
 * otherwise.
 */
export function simulatorScroll(): number {
  if (Platform.OS !== "ios" || Constants.isDevice) return 0;
  const value = Number(Settings.get("AGENTMAN_SCROLL"));
  return Number.isFinite(value) && value > 0 ? value : 0;
}

/**
 * Whether a simulator started on a route was also started with
 * `-AGENTMAN_MENU session`, to show a session's "…" menu open: a menu is
 * opened by a tap, which nothing outside can make. Never on a phone.
 */
export function simulatorOpensSessionMenu(): boolean {
  return simulatorRoute() !== null && Settings.get("AGENTMAN_MENU") === "session";
}

/**
 * Whether a simulator was started with `-AGENTMAN_LOCK on`, to show the
 * Face ID lock as if it were turned on; never on a phone.
 */
export function simulatorLocked(): boolean {
  if (Platform.OS !== "ios" || Constants.isDevice) return false;
  return Settings.get("AGENTMAN_LOCK") === "on";
}

/**
 * Whether a simulator started on a pairing link with `-AGENTMAN_PAIR auto`
 * pairs at once, as if Pair device were tapped: for testing pairing end to
 * end, where nothing outside can tap. Never on a phone.
 */
export function simulatorPairs(): boolean {
  return simulatorRoute() !== null && Settings.get("AGENTMAN_PAIR") === "auto";
}
