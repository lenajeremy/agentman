import Feather from "@expo/vector-icons/Feather";
import { Modal, Pressable, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { useStyles, useTheme } from "../lib/appearance";
import { MANAGER_MODELS } from "../lib/manager-models";
import type { ManagerSettings, SubscriptionOption } from "../lib/protocol";
import { harnessIconKind, harnessLabel } from "../lib/review-guide";
import { font, type Palette, scaled } from "../lib/theme";
import { AgentIcon } from "./AgentIcon";
import { MotionPressable } from "./MotionPressable";

const DEFAULT_SUBSCRIPTIONS: SubscriptionOption[] = [
  { id: "claude", name: "Claude Code", available: false },
  { id: "codex", name: "Codex", available: false },
  { id: "agy", name: "Antigravity", available: false },
  { id: "opencode", name: "OpenCode", available: false },
  { id: "kiro", name: "Kiro", available: false },
  { id: "cursor-cli", name: "Cursor", available: false },
  { id: "gemini", name: "Gemini CLI", available: false },
];

/** Bottom sheet letting the user pick which installed harness (or API key + model) powers Agentman. */
export function HarnessPickerSheet({
  visible,
  settings,
  onSelectSubscription,
  onSelectModel,
  onClose,
}: {
  visible: boolean;
  settings: ManagerSettings;
  onSelectSubscription(id: string): void;
  onSelectModel(model: string): void;
  onClose(): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const options = settings.subscriptions && settings.subscriptions.length > 0
    ? settings.subscriptions
    : DEFAULT_SUBSCRIPTIONS;
  const selected = settings.subscription ?? "";
  const usingApiKey = selected === "api_key" || (!selected && !settings.activeSubscription);

  return (
    <Modal visible={visible} transparent animationType="slide" onRequestClose={onClose}>
      <View style={styles.backdrop}>
        <Pressable style={StyleSheet.absoluteFill} onPress={onClose} />
        <View style={[styles.sheet, { paddingBottom: Math.max(insets.bottom, 16) + 8 }]}>
          <View style={styles.handle} />
          <View style={styles.head}>
            <View style={styles.headText}>
              <Text style={styles.title}>Run Agentman with</Text>
              <Text style={styles.subtitle}>
                Uses an agent already signed in on your Mac, so you don&apos;t need an API key.
              </Text>
            </View>
            <MotionPressable
              onPress={onClose}
              style={styles.closeBtn}
              hitSlop={8}
              pressedScale={0.92}
              accessibilityRole="button"
              accessibilityLabel="Close"
            >
              <Feather name="x" size={16} color={color.muted} />
            </MotionPressable>
          </View>

          <ScrollView style={styles.scroll} contentContainerStyle={styles.scrollBody} showsVerticalScrollIndicator={false}>
            <View style={styles.card}>
              <MotionPressable
                onPress={() => {
                  onSelectSubscription("");
                  onClose();
                }}
                style={styles.row}
                pressedScale={0.99}
              >
                <View style={styles.iconTile}>
                  <Feather name="zap" size={15} color={color.text} />
                </View>
                <View style={styles.rowBody}>
                  <Text style={styles.rowTitle}>Automatic</Text>
                  <Text style={styles.rowMeta}>
                    {settings.activeSubscription
                      ? `Currently ${harnessLabel(undefined, settings.activeSubscription, options)}`
                      : "Picks the first available agent, or an API key"}
                  </Text>
                </View>
                {selected === "" ? <Feather name="check" size={17} color={color.ok} /> : null}
              </MotionPressable>

              {options.map((opt) => {
                const isSelected = selected === opt.id;
                const isActive = settings.activeSubscription === opt.id;
                return (
                  <MotionPressable
                    key={opt.id}
                    onPress={() => {
                      if (!opt.available && !isSelected) return;
                      onSelectSubscription(opt.id);
                      onClose();
                    }}
                    disabled={!opt.available && !isSelected}
                    style={[styles.row, styles.rowDivided, !opt.available && !isSelected && styles.dimRow]}
                    pressedScale={0.99}
                  >
                    <View style={styles.iconTile}>
                      <AgentIcon kind={harnessIconKind(opt.id)} size={16} />
                    </View>
                    <View style={styles.rowBody}>
                      <Text style={styles.rowTitle}>{opt.name}</Text>
                      <Text style={styles.rowMeta}>
                        {!opt.available
                          ? "Not installed on your Mac"
                          : isActive
                            ? "Active"
                            : "Installed"}
                      </Text>
                    </View>
                    {isSelected ? <Feather name="check" size={17} color={color.ok} /> : null}
                  </MotionPressable>
                );
              })}

              <MotionPressable
                onPress={() => {
                  onSelectSubscription("api_key");
                  onClose();
                }}
                style={[styles.row, styles.rowDivided]}
                pressedScale={0.99}
              >
                <View style={styles.iconTile}>
                  <Feather name="key" size={15} color={color.textSecondary} />
                </View>
                <View style={styles.rowBody}>
                  <Text style={styles.rowTitle}>API key</Text>
                  <Text style={styles.rowMeta}>
                    {settings.anthropicKeySet || settings.geminiKeySet
                      ? "Uses your configured Anthropic or Gemini key"
                      : "No API key configured on your Mac"}
                  </Text>
                </View>
                {selected === "api_key" ? <Feather name="check" size={17} color={color.ok} /> : null}
              </MotionPressable>
            </View>

            {usingApiKey ? (
              <>
                <Text style={styles.sectionLabel}>API KEY MODEL</Text>
                <View style={styles.card}>
                  {MANAGER_MODELS.map((model, index) => {
                    const keyed =
                      model.provider === "gemini"
                        ? settings.geminiKeySet
                        : (settings.anthropicKeySet ?? settings.keySet);
                    const checked = settings.chatModel === model.id;
                    return (
                      <MotionPressable
                        key={model.id}
                        onPress={() => {
                          if (keyed === false) return;
                          onSelectModel(model.id);
                          onClose();
                        }}
                        disabled={keyed === false}
                        style={[styles.row, index > 0 && styles.rowDivided, keyed === false && styles.dimRow]}
                        pressedScale={0.99}
                      >
                        <View style={styles.rowBody}>
                          <Text style={styles.rowTitle}>{model.name}</Text>
                          {keyed === false ? <Text style={styles.rowMeta}>No key</Text> : null}
                        </View>
                        {checked ? <Feather name="check" size={17} color={color.ok} /> : null}
                      </MotionPressable>
                    );
                  })}
                </View>
              </>
            ) : null}
          </ScrollView>
        </View>
      </View>
    </Modal>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    backdrop: {
      flex: 1,
      justifyContent: "flex-end",
      backgroundColor: "rgba(0, 0, 0, 0.52)",
    },
    sheet: {
      backgroundColor: c.surface,
      borderTopLeftRadius: 28,
      borderTopRightRadius: 28,
      borderTopWidth: 1,
      borderColor: c.cardEdge,
      paddingHorizontal: 20,
      paddingTop: 10,
      maxHeight: "88%",
      gap: 12,
    },
    handle: {
      width: 38,
      height: 4,
      borderRadius: 2,
      backgroundColor: c.fillStrong,
      alignSelf: "center",
      marginBottom: 4,
    },
    head: { flexDirection: "row", alignItems: "flex-start", gap: 12 },
    headText: { flex: 1, gap: 4 },
    title: { ...font.sansBold, fontSize: scaled(19), letterSpacing: -0.3, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(13), lineHeight: scaled(18), color: c.muted },
    closeBtn: {
      width: 30,
      height: 30,
      borderRadius: 15,
      backgroundColor: c.fill,
      alignItems: "center",
      justifyContent: "center",
    },
    scroll: { flexGrow: 0 },
    scrollBody: { gap: 14, paddingBottom: 8 },
    sectionLabel: {
      ...font.monoMedium,
      fontSize: scaled(11),
      letterSpacing: 0.6,
      color: c.faint,
      paddingHorizontal: 4,
    },
    card: {
      backgroundColor: c.card,
      borderRadius: 18,
      borderWidth: 1,
      borderColor: c.cardEdge,
      overflow: "hidden",
    },
    row: {
      flexDirection: "row",
      alignItems: "center",
      gap: 12,
      paddingHorizontal: 14,
      paddingVertical: 10,
    },
    rowDivided: {
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.divider,
    },
    dimRow: { opacity: 0.45 },
    iconTile: {
      width: 32,
      height: 32,
      borderRadius: 9,
      backgroundColor: c.fill,
      alignItems: "center",
      justifyContent: "center",
    },
    rowBody: { flex: 1, minWidth: 0, gap: 2 },
    rowTitle: { ...font.sansMedium, fontSize: scaled(15), color: c.text },
    rowMeta: { ...font.sans, fontSize: scaled(12.5), color: c.muted },
  });
