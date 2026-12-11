import Feather from "@expo/vector-icons/Feather";
import { useState } from "react";
import { StyleSheet, Text, View } from "react-native";

import { AgentIcon } from "../../components/AgentIcon";
import { MotionPressable } from "../../components/MotionPressable";
import { Divider, Problem, Section, Segmented, SettingsPage, SwitchRow } from "../../components/SettingsKit";
import { useStyles, useTheme } from "../../lib/appearance";
import { useManager } from "../../lib/manager";
import { MANAGER_MODELS } from "../../lib/manager-models";
import type { ManagerSettings, SubscriptionOption } from "../../lib/protocol";
import { harnessIconKind, harnessLabel } from "../../lib/review-guide";
import { font, Palette, size, space } from "../../lib/theme";

const EFFORTS = [
  { value: "low", label: "Low" },
  { value: "medium", label: "Medium" },
  { value: "high", label: "High" },
  { value: "xhigh", label: "Higher" },
  { value: "max", label: "Max" },
];

const DEFAULT_SUBSCRIPTIONS: SubscriptionOption[] = [
  { id: "claude", name: "Claude Code", available: false },
  { id: "codex", name: "Codex", available: false },
  { id: "agy", name: "Antigravity", available: false },
  { id: "opencode", name: "OpenCode", available: false },
  { id: "kiro", name: "Kiro", available: false },
  { id: "cursor-cli", name: "Cursor", available: false },
  { id: "gemini", name: "Gemini CLI", available: false },
];

/** The harness and models Agentman runs on, how hard it thinks, and its briefs. Each
 *  choice is saved as it is made. */
export default function ModelsSettings() {
  const manager = useManager();
  const settings = manager.settings;
  const [problem, setProblem] = useState<string | null>(null);
  const save = (change: Partial<ManagerSettings>) => {
    if (!settings) return;
    void manager.saveSettings({ ...settings, ...change }).then(setProblem);
  };
  return (
    <SettingsPage title="Models" intro="Pick which coding agent runs Agentman on your Mac.">
      {settings ? (
        <>
          <HarnessList settings={settings} onSelect={(subscription) => save({ subscription })} />
          <ModelList label="Conversation" footer="Used for chatting with Agentman and managing your agents." value={settings.chatModel}
            onChange={(chatModel) => save({ chatModel })} />
          <ModelList label="Briefs" footer="Summarizes each agent's progress after a turn." value={settings.briefModel}
            onChange={(briefModel) => save({ briefModel })} />
          <Section label="Effort" footer="Controls reasoning depth for the conversation model.">
            <Segmented options={EFFORTS} value={settings.effort} onChange={(effort) => save({ effort })} />
          </Section>
          <Section label="Briefs">
            <SwitchRow label="Agent summaries" detail="Show a short summary after each turn."
              value={settings.briefs} onChange={(briefs) => save({ briefs })} />
          </Section>
          <Problem text={problem} />
        </>
      ) : (
        <Problem text="Waiting for Agentman settings from your Mac." />
      )}
    </SettingsPage>
  );
}

function HarnessList({ settings, onSelect }: {
  settings: ManagerSettings;
  onSelect(subscription: string): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const options = settings.subscriptions && settings.subscriptions.length > 0
    ? settings.subscriptions
    : DEFAULT_SUBSCRIPTIONS;
  const selected = settings.subscription ?? "";

  return (
    <Section
      label="Run with"
      footer="Uses an agent already signed in on your Mac, so you don't need an API key."
    >
      <MotionPressable
        onPress={() => onSelect("")}
        style={styles.choice}
        pressedScale={0.99}
        accessibilityRole="radio"
        accessibilityState={{ selected: selected === "" }}
      >
        <View style={styles.iconSlot}>
          <Feather name="zap" size={16} color={color.text} />
        </View>
        <View style={styles.words}>
          <Text style={styles.name}>Automatic</Text>
          <Text style={styles.noKey}>
            {settings.activeSubscription
              ? `Using ${harnessLabel(undefined, settings.activeSubscription, options)}`
              : "Picks the first available agent, or an API key"}
          </Text>
        </View>
        {selected === "" ? <Feather name="check" size={18} color={color.working} /> : null}
      </MotionPressable>

      {options.map((opt) => {
        const isSelected = selected === opt.id;
        const isActive = settings.activeSubscription === opt.id;
        const disabled = !opt.available && !isSelected;
        return (
          <View key={opt.id}>
            <Divider />
            <MotionPressable
              onPress={() => !disabled && onSelect(opt.id)}
              disabled={disabled}
              style={[styles.choice, disabled && styles.dim]}
              pressedScale={0.99}
              accessibilityRole="radio"
              accessibilityState={{ selected: isSelected, disabled }}
            >
              <View style={styles.iconSlot}>
                <AgentIcon kind={harnessIconKind(opt.id)} size={18} />
              </View>
              <View style={styles.words}>
                <Text style={styles.name}>{opt.name}</Text>
                <Text style={styles.noKey}>
                  {!opt.available ? "Not installed on your Mac" : isActive ? "Active" : "Installed"}
                </Text>
              </View>
              {isSelected ? <Feather name="check" size={18} color={color.working} /> : null}
            </MotionPressable>
          </View>
        );
      })}

      <Divider />
      <MotionPressable
        onPress={() => onSelect("api_key")}
        style={styles.choice}
        pressedScale={0.99}
        accessibilityRole="radio"
        accessibilityState={{ selected: selected === "api_key" }}
      >
        <View style={styles.iconSlot}>
          <Feather name="key" size={16} color={color.muted} />
        </View>
        <View style={styles.words}>
          <Text style={styles.name}>API key</Text>
          <Text style={styles.noKey}>
            {settings.anthropicKeySet || settings.geminiKeySet
              ? "Configured on your Mac"
              : "No API key on your Mac"}
          </Text>
        </View>
        {selected === "api_key" ? <Feather name="check" size={18} color={color.working} /> : null}
      </MotionPressable>
    </Section>
  );
}

function ModelList({ label, footer, value, onChange }: {
  label: string;
  footer: string;
  value: string;
  onChange(model: string): void;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const settings = useManager().settings;
  return (
    <Section label={label} footer={footer}>
      {MANAGER_MODELS.map((model, index) => {
        const keyed = model.provider === "gemini" ? settings?.geminiKeySet : (settings?.anthropicKeySet ?? settings?.keySet);
        return (
          <View key={model.id}>
            {index > 0 ? <Divider /> : null}
            <MotionPressable onPress={() => onChange(model.id)} style={styles.choice} pressedScale={0.99}
              accessibilityRole="radio" accessibilityState={{ selected: value === model.id }}>
              <View style={styles.words}>
                <Text style={styles.name}>{model.name}</Text>
                {keyed === false ? <Text style={styles.noKey}>No {model.provider === "gemini" ? "Gemini" : "Anthropic"} key on your Mac</Text> : null}
              </View>
              {value === model.id ? <Feather name="check" size={18} color={color.working} /> : null}
            </MotionPressable>
          </View>
        );
      })}
    </Section>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    choice: { minHeight: 52, flexDirection: "row", alignItems: "center", gap: space.md, paddingVertical: space.sm },
    iconSlot: { width: 24, alignItems: "center", justifyContent: "center" },
    dim: { opacity: 0.45 },
    words: { flex: 1, gap: 2 },
    name: { ...font.sansMedium, fontSize: size.body, color: c.text },
    noKey: { ...font.sans, fontSize: size.label, color: c.faint },
  });
