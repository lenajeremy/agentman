import Feather from "@expo/vector-icons/Feather";
import { BlurView } from "expo-blur";
import { GlassView, isLiquidGlassAvailable } from "expo-glass-effect";
import type { ComponentProps, ReactNode } from "react";
import { Platform, StyleSheet, View, type StyleProp, type ViewStyle } from "react-native";

import { useTheme } from "../../lib/appearance";
import { MotionPressable } from "../MotionPressable";

/** Liquid Glass, where iOS 26 has it. */
const liquid = Platform.OS === "ios" && isLiquidGlassAvailable();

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
  size = 40,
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
  const { color } = useTheme();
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
