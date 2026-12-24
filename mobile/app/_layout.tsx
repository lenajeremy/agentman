import { useFonts } from "expo-font";
import { AppLockProvider } from "../components/AppLock";
import * as Notifications from "expo-notifications";
import { Stack, useRouter } from "expo-router";
import { StatusBar } from "expo-status-bar";
import { useEffect, useRef } from "react";
import { LogBox, Platform, View } from "react-native";
import { GestureHandlerRootView } from "react-native-gesture-handler";
import { SafeAreaProvider } from "react-native-safe-area-context";

import { ThemeProvider, useTheme } from "../lib/appearance";
import { FleetProvider, useFleet } from "../lib/fleet";
import { UpdatesProvider } from "../lib/updates-context";
import { simulatorRoute, simulatorThen } from "../lib/simulator";
import { palettes } from "../lib/theme";

// Notifications are the product, not a nicety: an alert that arrives silently
// while the app is open would defeat the point of walking away from the desk.
// iOS asks this only while the app is open, and the answer is always no.
// You are already looking: a banner over the screen you are reading, or a
// chime for a turn you watched finish, is the noise this app is meant to cut.
// Alerts that arrive while it is closed are untouched by this.
Notifications.setNotificationHandler({
  handleNotification: async () => ({
    shouldShowBanner: false,
    shouldShowList: false,
    shouldPlaySound: false,
    shouldSetBadge: false,
  }),
});

function NotificationNavigation() {
  const router = useRouter();

  const fleet = useFleet();
  const latest = useRef(fleet);
  latest.current = fleet;
  useEffect(() => {
    if (Platform.OS === "web") return;
    const handled = new Set<string>();
    const openSession = (response: Notifications.NotificationResponse | null) => {
      if (!response) return;
      const identifier = response.notification.request.identifier;
      if (handled.has(identifier)) return;
      handled.add(identifier);
      const data = response.notification.request.content.data;
      const sessionId = data?.sessionId;
      // Agentman's word, cards included, is in its conversation.
      const { hosts, select, setFilter } = latest.current;
      const owner = hosts.find(host => host.id === data?.deviceId);
      if (owner) {
        if (router.canDismiss()) router.dismissAll();
        select(owner.id);
        setFilter(null);
      }
      if ((data?.deviceId && !owner) || (!owner && hosts.length !== 1)) {
        setFilter(null);
        if (router.canDismiss()) router.dismissAll();
        router.replace("/");
      } else if (data?.agentman === true) {
        router.push({ pathname: "/agentman", params: { device: (owner ?? hosts[0]).id } });
      } else if (typeof sessionId === "string" && sessionId) {
        router.push({ pathname: "/session/[id]", params: { id: sessionId, device: (owner ?? hosts[0]).id } });
      }
      void Notifications.clearLastNotificationResponseAsync().catch(() => {});
    };

    const subscription = Notifications.addNotificationResponseReceivedListener(openSession);
    void Notifications.getLastNotificationResponseAsync().then(openSession).catch(() => {});
    return () => subscription.remove();
  }, [router]);

  return null;
}

/**
 * For screenshots and tests in the simulator, where nothing can be tapped
 * from outside: started with `-AGENTMAN_OPEN <route>`, the app opens that
 * route, such as a pairing link or a session. Never on a real phone.
 */
function SimulatorLaunch() {
  const router = useRouter();
  useEffect(() => {
    const route = simulatorRoute();
    if (!route) return;
    const then = simulatorThen();
    const timer = setTimeout(() => router.push(route as never), 600);
    const next = then ? setTimeout(() => router.push(then as never), 4000) : undefined;
    return () => {
      clearTimeout(timer);
      if (next) clearTimeout(next);
    };
  }, [router]);
  return null;
}

// A simulator started on a route is taking pictures: the development
// warnings' toast would sit over the bottom of every one.
if (simulatorRoute()) LogBox.ignoreAllLogs();

export default function RootLayout() {
  // Google Sans and Google Sans Code, bundled: the same faces as the Mac.
  const [fontsLoaded] = useFonts({
    "GoogleSans-Regular": require("../assets/fonts/GoogleSans-Regular.ttf"),
    "GoogleSans-Italic": require("../assets/fonts/GoogleSans-Italic.ttf"),
    "GoogleSans-Medium": require("../assets/fonts/GoogleSans-Medium.ttf"),
    "GoogleSans-SemiBold": require("../assets/fonts/GoogleSans-SemiBold.ttf"),
    "GoogleSans-SemiBoldItalic": require("../assets/fonts/GoogleSans-SemiBoldItalic.ttf"),
    "GoogleSansCode-Regular": require("../assets/fonts/GoogleSansCode-Regular.ttf"),
    "GoogleSansCode-Medium": require("../assets/fonts/GoogleSansCode-Medium.ttf"),
    "Rubik-SemiBold": require("../assets/fonts/Rubik-SemiBold.ttf"),
    "Rubik-Bold": require("../assets/fonts/Rubik-Bold.ttf"),
  });

  // Notifications are asked for once the phone is paired, on a screen that
  // says what they're for (app/allow-notifications), never here at launch
  // before anything has explained them.
  useEffect(() => {
    // Android 13 does not present the notification permission prompt until
    // the app has created a channel. Questions and completion alerts share
    // one high-priority local-alert channel.
    if (Platform.OS === "android" && !simulatorRoute()) {
      void Notifications.setNotificationChannelAsync("default", {
        name: "Agent alerts",
        importance: Notifications.AndroidImportance.HIGH,
        sound: "default",
        vibrationPattern: [0, 200, 100, 200],
      }).catch(() => {});
    }
  }, []);

  return (
    <ThemeProvider>
      <ThemedApp fontsLoaded={fontsLoaded} />
    </ThemeProvider>
  );
}

function ThemedApp({ fontsLoaded }: { fontsLoaded: boolean }) {
  const { color, scheme, ready } = useTheme();

  // Held until the stored appearance is known too, so someone who chose dark
  // never sees a light frame first.
  if (!fontsLoaded || !ready) {
    return <View style={{ flex: 1, backgroundColor: palettes.light.paper }} />;
  }

  return (
    // Gesture handling has to be rooted above everything that uses it, or the
    // swipe on the status board silently does nothing on Android.
    <GestureHandlerRootView style={{ flex: 1, backgroundColor: color.paper }}>
      <SafeAreaProvider>
        <AppLockProvider>
        <FleetProvider>
          <UpdatesProvider>
            <NotificationNavigation />
            <SimulatorLaunch />
            <StatusBar style={scheme === "dark" ? "light" : "dark"} />
            <Stack
              screenOptions={{
                headerShown: false,
                contentStyle: { backgroundColor: color.paper },
                animation: "slide_from_right",
              }}
            >
              {/* A sheet, not a page: it is news to read and put away, and
                  swiping it down is the natural "not now". */}
              <Stack.Screen name="update" options={{ presentation: "modal", animation: "default" }} />
              {/* Offered once after pairing: a sheet, so swiping it away is
                  "not now". */}
              <Stack.Screen name="allow-notifications" options={{ presentation: "modal", animation: "default" }} />
              {/* A run of steps: a sheet at half height that pulls up to
                  all of it, over a conversation that stays put. */}
              <Stack.Screen
                name="steps"
                options={{
                  presentation: "formSheet",
                  sheetAllowedDetents: [0.55, 1],
                  sheetGrabberVisible: true,
                  sheetCornerRadius: 30,
                  sheetExpandsWhenScrolledToEdge: true,
                  animation: "default",
                }}
              />
              {/* The board's New task: a sheet over what you were doing.
                  iOS's page sheet, not a form sheet: its box and the chips
                  pinned over the keyboard lay out as on any screen. */}
              <Stack.Screen name="new-session" options={{ presentation: "modal", animation: "default" }} />
              {/* One step, full height, over its run's sheet. */}
              <Stack.Screen
                name="step"
                options={{
                  presentation: "formSheet",
                  sheetAllowedDetents: [1],
                  sheetGrabberVisible: true,
                  sheetCornerRadius: 30,
                  // Full height already: its list scrolls in its own place,
                  // under the header, not as the sheet's own scroll.
                  sheetExpandsWhenScrolledToEdge: false,
                  animation: "default",
                }}
              />
            </Stack>
          </UpdatesProvider>
          </FleetProvider>
        </AppLockProvider>
      </SafeAreaProvider>
    </GestureHandlerRootView>
  );
}
