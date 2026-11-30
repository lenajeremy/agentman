import Feather from "@expo/vector-icons/Feather";
import { requireOptionalNativeModule } from "expo";
import { BlurView } from "expo-blur";
import { GlassView, isLiquidGlassAvailable } from "expo-glass-effect";
import type { ComponentProps, ReactNode } from "react";
import { Platform, StyleSheet, View, type StyleProp, type ViewStyle } from "react-native";

import { useTheme } from "../../lib/appearance";
import { MotionPressable } from "../MotionPressable";

/** Liquid Glass, where iOS 26 has it. */
const liquid = Platform.OS === "ios" && isLiquidGlassAvailable();

/** SwiftUI's own glass buttons, through Expo UI, where the app was built
 *  with it (Expo Go may not have it): loaded only then. */
const native = liquid && requireOptionalNativeModule("ExpoUI") != null;
/* eslint-disable @typescript-eslint/no-require-imports */
const SwiftUI: typeof import("@expo/ui/swift-ui") | null = native ? require("@expo/ui/swift-ui") : null;
const Modifiers: typeof import("@expo/ui/swift-ui/modifiers") | null = native ? require("@expo/ui/swift-ui/modifiers") : null;
/* eslint-enable @typescript-eslint/no-require-imports */

/** What a regular glass button adds around its label, each way. */
const GLASS_PADDING = 14;

/** The SF Symbol for each icon a glass button shows. */
const SYMBOLS: Record<string, string> = {
  search: "magnifyingglass",
  settings: "gearshape",
  "chevron-left": "chevron.left",
  "more-horizontal": "ellipsis",
  edit: "square.and.pencil",
  x: "xmark",
  filter: "line.3.horizontal.decrease",
  clock: "clock",
  "file-text": "doc.text",
  sidebar: "sidebar.right",
};

/**
 * What floats over a screen — the tab bar, the round buttons in a header —
 * in Liquid Glass on iOS 26, and a frosted fill before it. Cards on the page
 * are never glass: glass is for what moves over content.
 */
export function Glass({
  style,
  children,
  interactive = false,
}: {
  style?: StyleProp<ViewStyle>;
  children?: ReactNode;
  /** It reacts to a touch (a button), as iOS's own glass buttons do. */
  interactive?: boolean;
}) {
  const { scheme, color } = useTheme();
  if (liquid) {
    return (
      <GlassView style={style} glassEffectStyle="regular" isInteractive={interactive} colorScheme={scheme}>
        {children}
      </GlassView>
    );
  }
  return (
    <View style={[style, styles.frost, { borderColor: color.glassEdge }]}>
      {Platform.OS === "ios" ? (
        <BlurView
          tint={scheme === "dark" ? "systemChromeMaterialDark" : "systemChromeMaterialLight"}
          intensity={70}
          style={StyleSheet.absoluteFill}
        />
      ) : null}
      <View style={[StyleSheet.absoluteFill, { backgroundColor: color.glass }]} />
      {children}
    </View>
  );
}

/** A round glass button with an icon: a header's search, settings, back. */
export function GlassButton({
  icon,
  label,
  onPress,
  size = 44,
  iconSize = 18,
  disabled,
}: {
  icon: ComponentProps<typeof Feather>["name"];
  label: string;
  onPress(): void;
  size?: number;
  iconSize?: number;
  disabled?: boolean;
}) {
  const { color, scheme } = useTheme();
  const symbol = SYMBOLS[icon];
  if (SwiftUI && Modifiers && symbol) {
    // iOS's own: it squishes, shimmers and reads as glass the way the
    // system's buttons do.
    return (
      <SwiftUI.Host matchContents colorScheme={scheme}>
        <SwiftUI.Button
          onPress={onPress}
          modifiers={[
            Modifiers.buttonStyle("glass"),
            Modifiers.buttonBorderShape("circle"),
            Modifiers.controlSize("regular"),
            Modifiers.disabled(Boolean(disabled)),
            Modifiers.accessibilityLabel(label),
          ]}
        >
          {/* Every symbol in the same frame, so every circle is one size
              whatever the symbol's own shape. */}
          <SwiftUI.Image
            systemName={symbol as never}
            size={iconSize}
            color={disabled ? color.faint : color.text}
            modifiers={[Modifiers.frame({ width: size - GLASS_PADDING, height: size - GLASS_PADDING })]}
          />
        </SwiftUI.Button>
      </SwiftUI.Host>
    );
  }
  return (
    <MotionPressable
      onPress={onPress}
      disabled={disabled}
      hitSlop={6}
      pressedScale={0.92}
      accessibilityRole="button"
      accessibilityLabel={label}
    >
      <Glass interactive style={{ width: size, height: size, borderRadius: size / 2, alignItems: "center", justifyContent: "center" }}>
        <Feather name={icon} size={iconSize} color={disabled ? color.faint : color.text} />
      </Glass>
    </MotionPressable>
  );
}

const styles = StyleSheet.create({
  frost: { overflow: "hidden", borderWidth: StyleSheet.hairlineWidth },
});
