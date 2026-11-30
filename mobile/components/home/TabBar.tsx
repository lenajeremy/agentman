import Feather from "@expo/vector-icons/Feather";
import { useRouter, type Tabs } from "expo-router";
import { useEffect, useState, type ComponentProps } from "react";
import { Keyboard, Platform, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useStyles, useTheme } from "../../lib/appearance";
import { useFleet } from "../../lib/fleet";
import { font, type Palette, scaled } from "../../lib/theme";
import { needsAnswer } from "../../lib/today";
import { BrandMark } from "../BrandMark";
import { MotionPressable } from "../MotionPressable";
import { Glass } from "./Glass";

type TabBarProps = Parameters<NonNullable<ComponentProps<typeof Tabs>["tabBar"]>>[0];

/** How tall the bar is, and the room a screen leaves under its content. */
export const TAB_BAR_HEIGHT = 62;
/** Whether the keyboard is up, as the tab bar hides for it. */
export function useKeyboardShown(): boolean {
  const [shown, setShown] = useState(false);
  useEffect(() => {
    const show = Keyboard.addListener(Platform.OS === "ios" ? "keyboardWillShow" : "keyboardDidShow", () => setShown(true));
    const hide = Keyboard.addListener(Platform.OS === "ios" ? "keyboardWillHide" : "keyboardDidHide", () => setShown(false));
    return () => {
      show.remove();
      hide.remove();
    };
  }, []);
  return shown;
}

export function useTabBarSpace(): number {
  const insets = useSafeAreaInsets();
  return tabBarBottom(insets.bottom) + TAB_BAR_HEIGHT + 16;
}
function tabBarBottom(inset: number): number {
  return Math.max(inset - 4, 14);
}

const TABS: Record<string, { label: string; icon?: ComponentProps<typeof Feather>["name"] }> = {
  index: { label: "Today", icon: "inbox" },
  projects: { label: "Projects", icon: "folder" },
  agentman: { label: "Agentman" },
};

/**
 * The tabs, floating in glass over the page — Today (with how many agents
 * need you), Projects, Agentman — and beside them the round + for a new
 * task. It steps aside while the keyboard is up.
 */
export function TabBar({ state, navigateToTab }: TabBarProps) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const keyboard = useKeyboardShown();

  const asking = fleet.hosts.reduce(
    (sum, host) => sum + host.store.liveSessions.filter((session) => needsAnswer(session)).length,
    0,
  );
  const online = fleet.hosts.filter((host) => host.store.daemonOnline);

  if (keyboard) return null;

  const newTask = () => {
    const target = online.find((host) => host.id === fleet.active) ?? online[0];
    if (target) fleet.select(target.id);
    router.push("/new-session");
  };

  return (
    <View style={[styles.bar, { bottom: tabBarBottom(insets.bottom) }]} pointerEvents="box-none">
      <Glass style={styles.tabs}>
        {state.routes.map((route, index) => {
          const tab = TABS[route.name];
          if (!tab) return null;
          const focused = state.index === index;
          const press = () => {
            if (!focused) navigateToTab(route.key);
          };
          const badge = route.name === "index" && asking > 0 ? asking : 0;
          return (
            <MotionPressable
              key={route.key}
              onPress={press}
              pressedScale={0.94}
              style={[styles.tab, focused && styles.tabFocused]}
              accessibilityRole="tab"
              accessibilityState={{ selected: focused }}
              accessibilityLabel={badge ? `${tab.label}, ${badge} need you` : tab.label}
            >
              <View style={styles.icon}>
                {tab.icon ? (
                  <Feather name={tab.icon} size={21} color={focused ? color.text : color.quiet} />
                ) : (
                  <BrandMark size={21} />
                )}
                {badge ? (
                  <View style={styles.badge}>
                    <Text style={styles.badgeText}>{badge > 99 ? "99+" : badge}</Text>
                  </View>
                ) : null}
              </View>
              <Text style={[styles.label, focused && styles.labelFocused]} numberOfLines={1}>
                {tab.label}
              </Text>
            </MotionPressable>
          );
        })}
      </Glass>
      <MotionPressable
        onPress={newTask}
        disabled={online.length === 0}
        pressedScale={0.92}
        style={[styles.plus, online.length === 0 && styles.plusOff]}
        accessibilityRole="button"
        accessibilityLabel="New task"
      >
        <Feather name="plus" size={25} color={color.onPrimary} />
      </MotionPressable>
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    bar: {
      position: "absolute",
      left: 18,
      right: 18,
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
    },
    tabs: {
      flex: 1,
      height: TAB_BAR_HEIGHT,
      borderRadius: TAB_BAR_HEIGHT / 2,
      flexDirection: "row",
      alignItems: "center",
      paddingHorizontal: 6,
      gap: 2,
      shadowColor: "#000",
      shadowOpacity: 0.25,
      shadowRadius: 18,
      shadowOffset: { width: 0, height: 8 },
    },
    tab: {
      flex: 1,
      height: 50,
      borderRadius: 25,
      alignItems: "center",
      justifyContent: "center",
      gap: 3,
    },
    tabFocused: { backgroundColor: c.glassSelected },
    icon: { width: 22, height: 22, alignItems: "center", justifyContent: "center" },
    badge: {
      position: "absolute",
      top: -6,
      right: -12,
      minWidth: 17,
      height: 17,
      paddingHorizontal: 4,
      borderRadius: 9,
      backgroundColor: c.needsYou,
      alignItems: "center",
      justifyContent: "center",
    },
    badgeText: { ...font.sansBold, fontSize: scaled(10), color: "#FFFFFF" },
    label: { ...font.sansMedium, fontSize: scaled(11), color: c.quiet },
    labelFocused: { ...font.sansBold, color: c.text },
    plus: {
      width: TAB_BAR_HEIGHT,
      height: TAB_BAR_HEIGHT,
      borderRadius: TAB_BAR_HEIGHT / 2,
      backgroundColor: c.primary,
      alignItems: "center",
      justifyContent: "center",
      shadowColor: "#000",
      shadowOpacity: 0.3,
      shadowRadius: 18,
      shadowOffset: { width: 0, height: 8 },
    },
    plusOff: { opacity: 0.5 },
  });
