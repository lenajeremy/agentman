import Feather from "@expo/vector-icons/Feather";
import { requireOptionalNativeModule } from "expo";
import { BlurView } from "expo-blur";
import { GlassView, isLiquidGlassAvailable } from "expo-glass-effect";
import { useState, type ComponentProps, type ReactNode } from "react";
import { Platform, StyleSheet, Text, View, type StyleProp, type ViewStyle } from "react-native";

import { useTheme } from "../../lib/appearance";
import { MotionPressable } from "../MotionPressable";
import { Popover } from "../Popover";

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

/** Room around a glass button for its shadow, which its host would cut
 *  off square; the layout takes it back. */
const SHADOW_ROOM = 10;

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
      <SwiftUI.Host matchContents colorScheme={scheme} style={{ margin: -SHADOW_ROOM }}>
        <SwiftUI.Button
          onPress={onPress}
          modifiers={[
            Modifiers.buttonStyle("glass"),
            Modifiers.buttonBorderShape("circle"),
            Modifiers.controlSize("regular"),
            Modifiers.disabled(Boolean(disabled)),
            Modifiers.accessibilityLabel(label),
            Modifiers.padding({ all: SHADOW_ROOM }),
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

/** A choice in a glass button's menu. */
export type MenuChoice = {
  key: string;
  label: string;
  /** Said after it, quieter: "2 active". */
  detail?: string;
  /** The one in effect now, ticked. */
  checked?: boolean;
  /** Its SF Symbol, when it isn't ticked. */
  symbol?: string;
  /** Its Feather mark in the menu drawn without SwiftUI. */
  icon?: ComponentProps<typeof Feather>["name"];
  onPress(): void;
};

/** Choices that are one among them, as a space is: iOS draws them as a
 *  pick-one list, the tick in a column of its own, so every name starts in
 *  line whichever is ticked. */
export function pickOne(choices: MenuChoice[]): MenuChoice[] {
  return Object.assign(choices, { pickOne: true });
}
const isPickOne = (group: MenuChoice[]) => (group as MenuChoice[] & { pickOne?: boolean }).pickOne === true;

/** A pick-one group in iOS's own menu. */
function PickOne({ group }: { group: MenuChoice[] }) {
  if (!SwiftUI || !Modifiers) return null;
  return (
    <SwiftUI.Picker
      selection={group.find((item) => item.checked)?.key ?? null}
      onSelectionChange={(key) => group.find((item) => item.key === key)?.onPress()}
      modifiers={[Modifiers.pickerStyle("inline")]}
    >
      {group.map((item) => (
        <SwiftUI.Text key={item.key} modifiers={[Modifiers.tag(item.key)]}>
          {item.label}
        </SwiftUI.Text>
      ))}
    </SwiftUI.Picker>
  );
}

/**
 * A round glass button that opens a menu: iOS's own menu where the app has
 * SwiftUI through Expo UI, the app's popover otherwise. Choices come in
 * groups, divided, the first under a title saying what choosing does.
 */
export function GlassMenu({
  icon,
  label,
  title,
  groups,
  top = 0,
}: {
  icon: ComponentProps<typeof Feather>["name"];
  label: string;
  title?: string;
  groups: MenuChoice[][];
  /** Where the popover opens without SwiftUI, from the top of the screen. */
  top?: number;
}) {
  const { color, scheme } = useTheme();
  const [open, setOpen] = useState(false);
  const symbol = SYMBOLS[icon];
  const shown = groups.filter((group) => group.length > 0);
  if (SwiftUI && Modifiers && symbol) {
    const choice = (item: MenuChoice) => (
      <SwiftUI.Button
        key={item.key}
        onPress={item.onPress}
        systemImage={(item.checked ? "checkmark" : item.symbol) as never}
        label={item.detail ? undefined : item.label}
      >
        {item.detail ? [<SwiftUI.Text key="label">{item.label}</SwiftUI.Text>, <SwiftUI.Text key="detail">{item.detail}</SwiftUI.Text>] : undefined}
      </SwiftUI.Button>
    );
    // The menu doesn't pass a label to VoiceOver, so the view around it
    // carries one; activating it taps the menu, which opens it.
    return (
      <View accessible accessibilityRole="button" accessibilityLabel={label}>
        <SwiftUI.Host matchContents colorScheme={scheme} style={{ margin: -SHADOW_ROOM }}>
          <SwiftUI.Menu
            label={
              <SwiftUI.Image
                systemName={symbol as never}
                size={18}
                color={color.text}
                modifiers={[
                  Modifiers.frame({ width: 44 - GLASS_PADDING, height: 44 - GLASS_PADDING }),
                ]}
              />
            }
            modifiers={[
              Modifiers.buttonStyle("glass"),
              Modifiers.buttonBorderShape("circle"),
              Modifiers.controlSize("regular"),
              Modifiers.padding({ all: SHADOW_ROOM }),
            ]}
          >
            {shown.map((group, index) => (
              <SwiftUI.Section key={index} title={index === 0 ? title : undefined}>
                {isPickOne(group) ? <PickOne group={group} /> : group.map(choice)}
              </SwiftUI.Section>
            ))}
          </SwiftUI.Menu>
        </SwiftUI.Host>
      </View>
    );
  }
  return (
    <>
      <GlassButton icon={icon} label={label} onPress={() => setOpen(true)} />
      <Popover
        visible={open}
        onDismiss={() => setOpen(false)}
        top={top}
        title={title}
        items={shown.flat().map((item) => ({
          key: item.key,
          label: item.label,
          detail: item.detail,
          checked: item.checked,
          icon: item.checked ? undefined : item.icon,
          onPress: item.onPress,
        }))}
      />
    </>
  );
}

/**
 * A glass capsule that says what is chosen and opens the choices: a range,
 * "Last 7 days". iOS's own menu where the app has SwiftUI, the app's
 * popover otherwise.
 */
export function GlassMenuPill({
  text,
  label,
  title,
  groups,
  top = 0,
}: {
  text: string;
  label: string;
  title?: string;
  groups: MenuChoice[][];
  top?: number;
}) {
  const { color, scheme } = useTheme();
  const [open, setOpen] = useState(false);
  const shown = groups.filter((group) => group.length > 0);
  if (SwiftUI && Modifiers) {
    return (
      <View accessible accessibilityRole="button" accessibilityLabel={`${label}: ${text}`}>
        <SwiftUI.Host matchContents colorScheme={scheme} style={{ margin: -SHADOW_ROOM }}>
          <SwiftUI.Menu
            label={
              <SwiftUI.HStack spacing={6}>
                <SwiftUI.Text modifiers={[Modifiers.font({ family: "GoogleSans-Medium", size: 14 }), Modifiers.foregroundColor(color.text)]}>
                  {text}
                </SwiftUI.Text>
                <SwiftUI.Image systemName={"chevron.down" as never} size={10} color={color.quiet} />
              </SwiftUI.HStack>
            }
            modifiers={[
              Modifiers.buttonStyle("glass"),
              Modifiers.buttonBorderShape("capsule"),
              Modifiers.controlSize("regular"),
              Modifiers.padding({ all: SHADOW_ROOM }),
            ]}
          >
            {shown.map((group, index) => (
              <SwiftUI.Section key={index} title={index === 0 ? title : undefined}>
                {isPickOne(group) ? (
                  <PickOne group={group} />
                ) : (
                  group.map((item) => (
                    <SwiftUI.Button
                      key={item.key}
                      onPress={item.onPress}
                      systemImage={(item.checked ? "checkmark" : item.symbol) as never}
                      label={item.label}
                    />
                  ))
                )}
              </SwiftUI.Section>
            ))}
          </SwiftUI.Menu>
        </SwiftUI.Host>
      </View>
    );
  }
  return (
    <>
      <MotionPressable onPress={() => setOpen(true)} pressedScale={0.95} accessibilityRole="button" accessibilityLabel={`${label}: ${text}`}>
        <Glass style={styles.pill}>
          <Text style={[styles.pillText, { color: color.text }]}>{text}</Text>
          <Feather name="chevron-down" size={13} color={color.quiet} />
        </Glass>
      </MotionPressable>
      <Popover
        visible={open}
        onDismiss={() => setOpen(false)}
        top={top}
        title={title}
        items={shown.flat().map((item) => ({
          key: item.key,
          label: item.label,
          detail: item.detail,
          checked: item.checked,
          icon: item.checked ? undefined : item.icon,
          onPress: item.onPress,
        }))}
      />
    </>
  );
}

const styles = StyleSheet.create({
  frost: { overflow: "hidden", borderWidth: StyleSheet.hairlineWidth },
  pill: { height: 40, borderRadius: 20, paddingHorizontal: 15, flexDirection: "row", alignItems: "center", gap: 6 },
  pillText: { fontFamily: "GoogleSans-Medium", fontSize: 14 },
});
