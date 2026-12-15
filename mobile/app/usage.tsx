import { useLocalSearchParams, useRouter } from "expo-router";
import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { RefreshControl, ScrollView, StyleSheet, Text, View, type LayoutChangeEvent } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import Svg, { Circle, G, Line, Path, Text as SvgText } from "react-native-svg";

import { ALL_DEVICES, DevicePicker } from "../components/DevicePicker";
import { LimitsPage, MultiDeviceLimitsPage } from "../components/LimitsPage";
import { Loader } from "../components/Loader";
import { MotionPressable } from "../components/MotionPressable";
import { GlassButton, GlassMenuPill } from "../components/home/Glass";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { hostName, useFleet } from "../lib/fleet";
import type { DeviceLimits } from "../lib/limits";
import type { Limits, Usage, UsageAgent } from "../lib/protocol";
import { useStore } from "../lib/store";
import { agentLabel, font, type Palette, scaled } from "../lib/theme";
import {
  agentColor, axisLabel, axisMoney, bucketValue, credits, creditsOnly, CREDITS_NOTE, dayMark, fraction, hasUsageData, kindColors,
  mergeUsage, modelNote, momentLabel, money, monotonePath,
  niceAxis, percent, RANGES, rangeName, rowLabel, sessions, tokens, unitAdjective, unitNoun, unitOf,
  type Metric,
} from "../lib/usage";

/**
 * What the agents on your computers spent, as the Mac's usage page shows it:
 * the total, each agent's share, a chart of each day (each hour, week or
 * month), the tokens by kind, and each model's or day's part. Costs are what
 * the API would charge: an estimate, as a subscription doesn't bill per token.
 * The Limits tab shows what is left of each agent's plan instead.
 */

type Tab = Metric | "limits";

// The range, tab, computer scope, and last-seen summaries/limits, kept while
// the app runs so reopening Usage shows data immediately while refreshing.
let lastDays = 30;
let lastMetric: Tab = "cost";
let lastDevice: string = ALL_DEVICES;
let lastUsageByHost: Record<string, Record<number, Usage>> = {};
let lastLimitsByHost: Record<string, Limits> = {};

export default function UsageScreen() {
  const fleet = useFleet();
  const activeStore = useStore();
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  // A link can name the range, tab and computer: /usage?days=90&metric=tokens,
  // or /usage?metric=limits&device=<id>.
  const params = useLocalSearchParams<{ days?: string; metric?: string; device?: string }>();
  const linked = Number(params.days);
  const multiDevice = fleet.hosts.length > 1;
  const [days, setDays] = useState((RANGES as readonly number[]).includes(linked) && params.days !== undefined ? linked : lastDays);
  const [metric, setMetric] = useState<Tab>(
    params.metric === "tokens" || params.metric === "cost" || params.metric === "limits" ? params.metric : lastMetric);
  const [device, setDevice] = useState<string>(() => {
    if (params.device && fleet.hosts.some((host) => host.id === params.device)) return params.device;
    if (multiDevice) {
      if (lastDevice === ALL_DEVICES || fleet.hosts.some((host) => host.id === lastDevice)) return lastDevice;
      return ALL_DEVICES;
    }
    return fleet.hosts[0]?.id ?? fleet.active;
  });

  // Keep the chosen computer valid if devices are added or unpaired while open.
  const effectiveDevice = useMemo(() => {
    if (!multiDevice) return fleet.hosts[0]?.id ?? fleet.active;
    if (device === ALL_DEVICES || fleet.hosts.some((host) => host.id === device)) return device;
    return ALL_DEVICES;
  }, [multiDevice, device, fleet.hosts, fleet.active]);

  const namedHosts = useMemo(
    () => fleet.hosts.map((host, index) => ({ host, name: hostName(host, index) })),
    [fleet.hosts],
  );
  const showingAll = multiDevice && effectiveDevice === ALL_DEVICES;
  const targetHosts = useMemo(
    () => (showingAll
      ? namedHosts
      : namedHosts.filter(({ host }) => host.id === effectiveDevice)),
    [showingAll, namedHosts, effectiveDevice],
  );

  // Latest host snapshots in a ref so session_update churn on StoreProvider
  // never re-fires usage or limits requests.
  const targetsRef = useRef(targetHosts);
  targetsRef.current = targetHosts;
  const activeStoreRef = useRef(activeStore);
  activeStoreRef.current = activeStore;

  const targetKey = targetHosts.map(({ host }) => host.id).join("\0");
  const onlineKey = targetHosts.map(({ host }) => `${host.id}:${host.store.daemonOnline ? 1 : 0}`).join("\0");

  // Cached per host id so switching between All and one computer (or reopening
  // the Usage screen) is instant while fresh data loads in the background.
  const [usageByHost, setUsageByHost] = useState<Record<string, Record<number, Usage>>>(() => lastUsageByHost);
  const [usageErrors, setUsageErrors] = useState<Record<string, string>>({});
  const [loading, setLoading] = useState(false);
  const asked = useRef(0);

  const [limitsByHost, setLimitsByHost] = useState<Record<string, Limits>>(() => lastLimitsByHost);
  const [limitsErrors, setLimitsErrors] = useState<Record<string, string>>({});
  const [readingLimits, setReadingLimits] = useState(false);
  const limitsAsked = useRef(0);

  useEffect(() => { lastUsageByHost = usageByHost; }, [usageByHost]);
  useEffect(() => { lastLimitsByHost = limitsByHost; }, [limitsByHost]);

  const loadLimits = useCallback(async (force: boolean) => {
    const ask = ++limitsAsked.current;
    const targets = targetsRef.current;
    setReadingLimits(true);
    try {
      if (targets.length === 0) {
        const result = await activeStoreRef.current.limits(force);
        if (ask !== limitsAsked.current) return;
        setLimitsByHost((current) => ({ ...current, "": result }));
        setLimitsErrors((current) => {
          const next = { ...current };
          delete next[""];
          return next;
        });
        return;
      }
      const settled = await Promise.allSettled(
        targets.map(async ({ host }) => ({
          id: host.id,
          limits: await host.store.limits(force),
        })),
      );
      if (ask !== limitsAsked.current) return;
      const nextLimits: Record<string, Limits> = {};
      const nextErrors: Record<string, string> = {};
      const cleared: string[] = [];
      for (let i = 0; i < settled.length; i += 1) {
        const target = targets[i];
        const outcome = settled[i];
        if (outcome.status === "fulfilled") {
          nextLimits[outcome.value.id] = outcome.value.limits;
          cleared.push(outcome.value.id);
        } else {
          const raw = outcome.reason instanceof Error ? outcome.reason.message : String(outcome.reason);
          nextErrors[target.host.id] = target.host.store.daemonOnline
            ? raw
            : `${target.name} is offline.`;
        }
      }
      if (Object.keys(nextLimits).length > 0) {
        setLimitsByHost((current) => ({ ...current, ...nextLimits }));
      }
      setLimitsErrors((current) => {
        const next = { ...current };
        for (const id of cleared) delete next[id];
        return { ...next, ...nextErrors };
      });
    } catch (error) {
      if (ask === limitsAsked.current) {
        setLimitsErrors((current) => ({
          ...current,
          "": error instanceof Error ? error.message : String(error),
        }));
      }
    } finally {
      if (ask === limitsAsked.current) setReadingLimits(false);
    }
  }, []);

  // Read when the Limits tab is opened, and only then (or on refresh / device
  // change / reconnect): reading Claude's or Antigravity's starts the CLI,
  // which nobody should pay for while looking at something else.
  useEffect(() => {
    if (metric === "limits") void loadLimits(false);
  }, [metric, targetKey, onlineKey, loadLimits]);

  const load = useCallback(async (range: number) => {
    const ask = ++asked.current;
    const targets = targetsRef.current;
    setLoading(true);
    try {
      if (targets.length === 0) {
        const summary = await activeStoreRef.current.usage(range);
        if (ask !== asked.current) return;
        setUsageByHost((current) => ({
          ...current,
          "": { ...(current[""] ?? {}), [range]: summary },
        }));
        setUsageErrors((current) => {
          const next = { ...current };
          delete next[""];
          return next;
        });
        return;
      }
      const settled = await Promise.allSettled(
        targets.map(async ({ host }) => ({
          id: host.id,
          usage: await host.store.usage(range),
        })),
      );
      if (ask !== asked.current) return;
      const updates: Record<string, Usage> = {};
      const nextErrors: Record<string, string> = {};
      const cleared: string[] = [];
      for (let i = 0; i < settled.length; i += 1) {
        const target = targets[i];
        const outcome = settled[i];
        if (outcome.status === "fulfilled") {
          updates[outcome.value.id] = outcome.value.usage;
          cleared.push(outcome.value.id);
        } else {
          const raw = outcome.reason instanceof Error ? outcome.reason.message : String(outcome.reason);
          nextErrors[target.host.id] = target.host.store.daemonOnline
            ? raw
            : `${target.name} is offline.`;
        }
      }
      if (Object.keys(updates).length > 0) {
        setUsageByHost((current) => {
          const next = { ...current };
          for (const [id, summary] of Object.entries(updates)) {
            next[id] = { ...(next[id] ?? {}), [range]: summary };
          }
          return next;
        });
      }
      setUsageErrors((current) => {
        const next = { ...current };
        for (const id of cleared) delete next[id];
        return { ...next, ...nextErrors };
      });
    } catch (error) {
      if (ask === asked.current) {
        setUsageErrors((current) => ({
          ...current,
          "": error instanceof Error ? error.message : String(error),
        }));
      }
    } finally {
      if (ask === asked.current) setLoading(false);
    }
  }, []);

  useEffect(() => {
    lastDays = days;
    void load(days);
  }, [days, targetKey, onlineKey, load]);
  useEffect(() => { lastMetric = metric; }, [metric]);
  useEffect(() => {
    if (multiDevice) lastDevice = effectiveDevice;
  }, [multiDevice, effectiveDevice]);

  const singleHost = !showingAll ? targetHosts[0] : undefined;
  const usage = useMemo(() => {
    if (targetHosts.length === 0) return usageByHost[""]?.[days];
    const items = targetHosts
      .map(({ host }) => usageByHost[host.id]?.[days])
      .filter((item): item is Usage => Boolean(item));
    if (items.length === 0) return undefined;
    return items.length === 1 ? items[0] : mergeUsage(items);
  }, [targetHosts, usageByHost, days]);

  const missingUsageNotes = useMemo(() => {
    if (!showingAll) return [];
    return targetHosts.flatMap(({ host, name }) => {
      if (usageByHost[host.id]?.[days]) return [];
      const err = usageErrors[host.id];
      if (!host.store.daemonOnline) return [`${name} is offline`];
      if (err) return [`${name} couldn't be read`];
      return [];
    });
  }, [showingAll, targetHosts, usageByHost, usageErrors, days]);

  const usageProblem = useMemo(() => {
    if (usage) return null;
    if (targetHosts.length === 0) return usageErrors[""] ?? null;
    const errors = targetHosts
      .map(({ host }) => usageErrors[host.id])
      .filter((item): item is string => Boolean(item));
    if (errors.length === 0) return null;
    return showingAll && errors.length > 1
      ? "None of your paired computers could be reached right now."
      : errors[0];
  }, [usage, targetHosts, usageErrors, showingAll]);

  const deviceLimits = useMemo<DeviceLimits[]>(() => {
    if (targetHosts.length === 0) {
      const only = limitsByHost[""];
      return only ? [{ hostId: "", deviceName: "Your Mac", limits: only }] : [];
    }
    return targetHosts.flatMap(({ host, name }) => {
      const value = limitsByHost[host.id];
      return value ? [{ hostId: host.id, deviceName: name, limits: value }] : [];
    });
  }, [targetHosts, limitsByHost]);

  const missingLimitsNotes = useMemo(() => {
    if (!showingAll) return [];
    return targetHosts.flatMap(({ host, name }) => {
      if (limitsByHost[host.id]) return [];
      const err = limitsErrors[host.id];
      if (!host.store.daemonOnline) return [`${name} is offline`];
      if (err) return [`${name} couldn't be read`];
      return [];
    });
  }, [showingAll, targetHosts, limitsByHost, limitsErrors]);

  const limitsProblem = useMemo(() => {
    if (deviceLimits.length > 0) return null;
    if (targetHosts.length === 0) return limitsErrors[""] ?? null;
    const errors = targetHosts
      .map(({ host }) => limitsErrors[host.id])
      .filter((item): item is string => Boolean(item));
    if (errors.length === 0) return null;
    return showingAll && errors.length > 1
      ? "None of your paired computers could be reached right now."
      : errors[0];
  }, [deviceLimits.length, targetHosts, limitsErrors, showingAll]);

  const singleLimits = singleHost ? limitsByHost[singleHost.host.id] : deviceLimits[0]?.limits;
  const onLimits = metric === "limits";
  const hasLoadedContent = onLimits ? deviceLimits.length > 0 : Boolean(usage);
  const busy = onLimits ? readingLimits : loading;

  const insets = useSafeAreaInsets();
  const router = useRouter();
  const [refreshing, setRefreshing] = useState(false);
  useEffect(() => {
    if (!busy) setRefreshing(false);
  }, [busy]);
  const ranges = RANGES.map((range) => ({
    key: String(range),
    label: rangeName(range),
    checked: range === days,
    onPress: () => setDays(range),
  }));

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
        {/* The range is the usage's: limits are as they are now. */}
        {onLimits ? null : <GlassMenuPill text={rangeName(days)} label="Range" title="Time range" groups={[ranges]} top={insets.top + BAR} />}
      </View>
      <ScrollView
        contentContainerStyle={{ paddingBottom: insets.bottom + 40 }}
        refreshControl={
          <RefreshControl
            refreshing={refreshing}
            tintColor={color.faint}
            onRefresh={() => {
              setRefreshing(true);
              void (onLimits ? loadLimits(true) : load(days));
            }}
          />
        }
      >
        <Text style={styles.title} accessibilityRole="header">Usage</Text>
        <View style={styles.feed}>
          <Tabs
            options={[{ value: "cost", label: "Cost" }, { value: "tokens", label: "Tokens" }, { value: "limits", label: "Limits" }]}
            value={metric}
            onChange={(value) => setMetric(value as Tab)}
          />
          {multiDevice ? (
            <View style={styles.devices}>
              <DevicePicker hosts={fleet.hosts} value={effectiveDevice} onChange={setDevice} includeAll />
            </View>
          ) : null}
          {onLimits ? (
            deviceLimits.length > 0 ? (
              <View style={styles.limits}>
                {missingLimitsNotes.length > 0 ? <Text style={styles.note}>{missingLimitsNotes.join(" · ")}.</Text> : null}
                {showingAll ? (
                  <MultiDeviceLimitsPage entries={deviceLimits} />
                ) : singleLimits ? (
                  <LimitsPage limits={singleLimits} multiDevice={multiDevice} />
                ) : null}
              </View>
            ) : limitsProblem ? (
              <Problem text={limitsProblem} onRetry={() => void loadLimits(true)} />
            ) : (
              <Reading text="Loading plan limits…" />
            )
          ) : usage ? (
            <>
              {missingUsageNotes.length > 0 ? <Text style={[styles.note, styles.partial]}>{missingUsageNotes.join(" · ")}.</Text> : null}
              {!hasUsageData(usage) ? (
                <Text style={[styles.note, styles.empty]}>
                  {days === 0 ? "No usage recorded yet." : `No usage in the ${rangeName(days).toLowerCase()}.`}
                </Text>
              ) : (
                <UsagePage usage={usage} metric={metric === "tokens" ? "tokens" : "cost"} />
              )}
            </>
          ) : usageProblem ? (
            <Problem text={usageProblem} onRetry={() => void load(days)} />
          ) : (
            <Reading text="Loading usage…" />
          )}
        </View>
      </ScrollView>
      <TopFade top={insets.top + BAR} />
    </View>
  );
}

/** The back button's bar: its padding and the button. */
const BAR = 6 + 44 + 4;

function Problem({ text, onRetry }: { text: string; onRetry(): void }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.problem}>
      <Text style={styles.note}>{text}</Text>
      <MotionPressable onPress={onRetry} accessibilityRole="button" hitSlop={8}>
        <Text style={styles.link}>Try again</Text>
      </MotionPressable>
    </View>
  );
}

function Reading({ text }: { text: string }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.reading}>
      <Loader size={14} />
      <Text style={styles.note}>{text}</Text>
    </View>
  );
}

/** One outlined track, the chosen part filled: the board's segmented
 *  control. Small, beside a heading. */
function Tabs<T extends string>({ options, value, onChange, small }: {
  options: { value: T; label: string }[];
  value: T;
  onChange(value: T): void;
  small?: boolean;
}) {
  const styles = useStyles(makeStyles);
  return (
    <View style={[styles.tabs, small && styles.tabsSmall]} accessibilityRole="tablist">
      {options.map((option) => {
        const on = option.value === value;
        return (
          <MotionPressable
            key={option.value}
            onPress={() => onChange(option.value)}
            pressedScale={0.97}
            style={[styles.tab, small && styles.tabSmall, on && styles.tabOn]}
            accessibilityRole="tab"
            accessibilityState={{ selected: on }}
          >
            <Text style={[styles.tabText, small && styles.tabTextSmall, on && styles.tabTextOn]}>{option.label}</Text>
          </MotionPressable>
        );
      })}
    </View>
  );
}

function Heading({ title, trailing }: { title: string; trailing?: ReactNode }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.heading}>
      <Text style={styles.headingText} accessibilityRole="header">{title}</Text>
      {trailing}
    </View>
  );
}

const sum = (t: Usage["tokens"]) => t.input + t.cacheRead + t.cacheWrite + t.output;

/** The page for one range, also drawn on its own for pictures of it. */
export function UsagePage({ usage, metric, pointing }: { usage: Usage; metric: Metric; pointing?: number }) {
  const styles = useStyles(makeStyles);
  const { scheme } = useTheme();
  const dark = scheme === "dark";
  const cost = metric === "cost";
  const unit = unitOf(usage);
  const [breakdown, setBreakdown] = useState<"model" | "bucket">("model");
  const agents = [...(usage.agents ?? [])].sort((a, b) => (cost ? b.cost - a.cost : sum(b.tokens) - sum(a.tokens)));

  return (
    <View>
      {usage.skipped ? (
        <Text style={[styles.note, styles.partial]}>
          {usage.skipped === 1 ? "1 record couldn't be read" : `${usage.skipped.toLocaleString("en-US")} records couldn't be read`}; totals may be incomplete.
        </Text>
      ) : null}

      <View style={styles.total}>
        <Text style={styles.totalValue} numberOfLines={1} adjustsFontSizeToFit>
          {cost ? money(sum(usage.cost)) : tokens(sum(usage.tokens))}
        </Text>
        <Text style={styles.detail}>
          {sessions(usage.sessions)}{cost ? " · est. API cost" : " · processed"}
        </Text>
      </View>

      <View style={[styles.card, styles.agents]}>
        {agents.map((agent, index) => (
          <AgentRow key={agent.kind} agent={agent} usage={usage} metric={metric} dark={dark} last={index === agents.length - 1} />
        ))}
      </View>

      <Heading title={`${unitAdjective(unit)} ${cost ? "cost" : "tokens"}`} />
      <Chart usage={usage} metric={metric} kinds={agents.map((agent) => agent.kind)} dark={dark} pointing={pointing} />

      <Heading title="Totals" />
      <View style={styles.stats}>
        <Stat label="Processed tokens" value={tokens(sum(usage.tokens))} />
        <Stat label="Cached input" value={tokens(usage.tokens.cacheRead)} />
        <Stat label="Uncached input" value={tokens(usage.tokens.input)} />
        <Stat label="Output" value={tokens(usage.tokens.output)} />
        <View style={[styles.stat, styles.statWide]}>
          <View style={styles.statBody}>
            <Text style={styles.detail}>Saved by caching</Text>
            <Text style={styles.statValue}>{money(usage.cacheSavings)}</Text>
          </View>
          <Text style={[styles.detail, styles.statNote]}>vs. paying full price for every input token</Text>
        </View>
      </View>

      <Heading title={cost ? "Cost by type" : "Tokens by type"} />
      <ByKind usage={usage} metric={metric} dark={dark} />

      <Heading
        title="Breakdown"
        trailing={
          <Tabs
            small
            options={[{ value: "model", label: "Model" }, { value: "bucket", label: unitNoun(unit) }]}
            value={breakdown}
            onChange={(value) => setBreakdown(value as "model" | "bucket")}
          />
        }
      />
      <Breakdown usage={usage} metric={metric} by={breakdown} />
    </View>
  );
}

/** An agent's share: its name, sessions and spend, and a bar as long as its
 *  part. One that counts credits says so instead. */
function AgentRow({ agent, usage, metric, dark, last }: { agent: UsageAgent; usage: Usage; metric: Metric; dark: boolean; last: boolean }) {
  const styles = useStyles(makeStyles);
  const cost = metric === "cost";
  const share = cost ? fraction(agent.cost, sum(usage.cost)) : fraction(sum(agent.tokens), sum(usage.tokens));
  const spent = creditsOnly(agent);
  const tint = agentColor(agent.kind, dark);
  return (
    <View style={[styles.agent, !last && styles.divided]} accessible accessibilityLabel={`${agentLabel(agent.kind).name}, ${sessions(agent.sessions)}, ${percent(share)}`}>
      <View style={styles.agentLine}>
        <View style={[styles.dot, { backgroundColor: tint }]} />
        <Text style={styles.agentName} numberOfLines={1}>{agentLabel(agent.kind).name}</Text>
        <Text style={[styles.detail, styles.agentSessions]} numberOfLines={1}>{sessions(agent.sessions)}</Text>
        <Text style={styles.agentValue}>{spent !== undefined ? credits(spent) : cost ? money(agent.cost) : tokens(sum(agent.tokens))}</Text>
      </View>
      {spent !== undefined ? (
        <Text style={styles.detail}>{CREDITS_NOTE}</Text>
      ) : (
        <View style={styles.shareLine}>
          <View style={styles.shareTrack}>
            <View style={[styles.shareFill, { width: `${Math.max(share * 100, 1)}%`, backgroundColor: tint }]} />
          </View>
          <Text style={styles.sharePercent}>{share > 0 && share < 0.01 ? "<1%" : `${Math.round(share * 100)}%`}</Text>
        </View>
      )}
    </View>
  );
}

const CHART_HEIGHT = 172;
const CHART_TOP = 10;
const CHART_BOTTOM = 24;
const CHART_RIGHT = 6;

/** Each agent's line over its own soft area, not stacked; a finger on the
 *  chart reads out that day (hour, week, month), the latest until then. */
function Chart({ usage, metric, kinds, dark, pointing }: {
  usage: Usage; metric: Metric; kinds: string[]; dark: boolean; pointing?: number;
}) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const [width, setWidth] = useState(0);
  const buckets = usage.buckets ?? [];
  const [selected, setSelected] = useState<number | null>(pointing ?? null);
  const shown = selected !== null && selected < buckets.length ? selected : buckets.length - 1;
  const unit = unitOf(usage);
  const cost = metric === "cost";
  const top = Math.max(0, ...buckets.flatMap((bucket) => kinds.map((kind) => bucketValue(bucket, kind, metric))));
  const axis = niceAxis(top, metric);
  const steps: number[] = [];
  for (let value = 0; value <= axis.top + axis.step / 2; value += axis.step) steps.push(value);
  const axisText = (value: number) => (cost ? axisMoney(value, axis.step) : tokens(value));
  // Room for the longest of the axis's labels, "$10" or "15.0M".
  const CHART_LEFT = Math.max(28, Math.max(...steps.map((value) => axisText(value).length)) * scaled(6) + 10);
  const plotWidth = Math.max(0, width - CHART_LEFT - CHART_RIGHT);
  const plotHeight = CHART_HEIGHT - CHART_TOP - CHART_BOTTOM;
  const x = (index: number) => CHART_LEFT + (buckets.length <= 1 ? plotWidth / 2 : (index * plotWidth) / (buckets.length - 1));
  const y = (value: number) => CHART_TOP + plotHeight - (value / axis.top) * plotHeight;
  const format = (value: number) => (cost ? money(value) : tokens(value));
  const span = buckets.length > 1 ? buckets[buckets.length - 1].start - buckets[0].start : 0;

  const pick = (locationX: number) => {
    if (buckets.length === 0 || plotWidth <= 0) return;
    const at = buckets.length === 1 ? 0 : Math.round(((locationX - CHART_LEFT) / plotWidth) * (buckets.length - 1));
    setSelected(Math.min(buckets.length - 1, Math.max(0, at)));
  };

  // A week of days is marked day by day, as the board does; longer ranges
  // at their ends and middle.
  const daily = unit === "day" && buckets.length <= 8;
  const marks = daily
    ? buckets.map((_, index) => index)
    : buckets.length > 0 ? [0, Math.floor((buckets.length - 1) / 2), buckets.length - 1] : [];
  const bucket = shown >= 0 ? buckets[shown] : undefined;

  return (
    <View style={[styles.card, styles.chartCard]}>
      <View
        onLayout={(event: LayoutChangeEvent) => setWidth(event.nativeEvent.layout.width)}
        onStartShouldSetResponder={() => true}
        onMoveShouldSetResponder={() => true}
        onResponderTerminationRequest={() => false}
        onResponderGrant={(event) => pick(event.nativeEvent.locationX)}
        onResponderMove={(event) => pick(event.nativeEvent.locationX)}
        accessibilityLabel={`${unitAdjective(unit)} ${cost ? "cost" : "tokens"} chart`}
      >
        {width > 0 ? (
          <Svg width={width} height={CHART_HEIGHT}>
            {steps.map((value, index) => (
              <Line key={`g${value}`} x1={CHART_LEFT} x2={width - CHART_RIGHT} y1={y(value)} y2={y(value)}
                stroke={index === 0 ? color.cardEdge : color.divider} strokeWidth={1} />
            ))}
            {steps.map((value) => (
              <SvgText key={`l${value}`} x={CHART_LEFT - 6} y={y(value) + 3.5} fontSize={scaled(10)} fill={color.hint}
                textAnchor="end" fontFamily={font.sans.fontFamily}>
                {axisText(value)}
              </SvgText>
            ))}
            {[...kinds].reverse().map((kind) => {
              const points = buckets.map((each, index) => ({ x: x(index), y: y(bucketValue(each, kind, metric)) }));
              const line = monotonePath(points);
              if (!line) return null;
              const area = `${line}L${x(buckets.length - 1)},${y(0)}L${x(0)},${y(0)}Z`;
              const tint = agentColor(kind, dark);
              return (
                <G key={kind}>
                  <Path d={area} fill={tint} fillOpacity={0.1} />
                  <Path d={line} stroke={tint} strokeWidth={1.8} fill="none" strokeLinejoin="round" strokeLinecap="round" />
                </G>
              );
            })}
            {bucket ? (
              <G>
                <Line x1={x(shown)} x2={x(shown)} y1={CHART_TOP} y2={CHART_TOP + plotHeight}
                  stroke={color.quiet} strokeWidth={1} strokeDasharray="3 3" />
                {kinds.map((kind) => (
                  <Circle key={kind} cx={x(shown)} cy={y(bucketValue(bucket, kind, metric))} r={4}
                    fill={color.card} stroke={agentColor(kind, dark)} strokeWidth={2} />
                ))}
              </G>
            ) : null}
            {marks.map((index, place) => {
              const on = daily && index === shown;
              const anchor = place === 0 ? "start" : index === buckets.length - 1 ? "end" : "middle";
              return (
                <SvgText key={`x${index}-${place}`} x={x(index)} y={CHART_HEIGHT - 6} fontSize={scaled(10)}
                  fill={on ? color.text : color.hint} fontWeight={on ? "600" : "400"}
                  textAnchor={anchor} fontFamily={on ? font.sansBold.fontFamily : font.sans.fontFamily}>
                  {daily ? dayMark(new Date(buckets[index].start)) : axisLabel(unit, new Date(buckets[index].start), span)}
                </SvgText>
              );
            })}
          </Svg>
        ) : (
          <View style={{ height: CHART_HEIGHT }} />
        )}
      </View>
      {bucket ? (
        <View style={styles.readout}>
          <Text style={styles.readoutTitle}>{momentLabel(unit, new Date(bucket.start))}</Text>
          {kinds.map((kind) => (
            <View key={kind} style={styles.readoutRow}>
              <View style={[styles.dot, { backgroundColor: agentColor(kind, dark) }]} />
              <Text style={styles.readoutName}>{agentLabel(kind).name}</Text>
              <Text style={styles.readoutValue}>{format(bucketValue(bucket, kind, metric))}</Text>
            </View>
          ))}
          <View style={styles.readoutRule} />
          <View style={styles.readoutRow}>
            <Text style={[styles.readoutName, styles.readoutTotal]}>Total</Text>
            <Text style={[styles.readoutValue, styles.readoutTotal]}>
              {format(kinds.reduce((total, kind) => total + bucketValue(bucket, kind, metric), 0))}
            </Text>
          </View>
        </View>
      ) : null}
      <Text style={styles.hint}>Tap the chart to inspect any {unitNoun(unit).toLowerCase()}.</Text>
    </View>
  );
}

function Stat({ label, value }: { label: string; value: string }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.stat}>
      <Text style={styles.detail}>{label}</Text>
      <Text style={styles.statValue}>{value}</Text>
    </View>
  );
}

/** What it went on: reading the cache and writing it, output, and input
 *  the cache didn't cover. */
function ByKind({ usage, metric, dark }: { usage: Usage; metric: Metric; dark: boolean }) {
  const styles = useStyles(makeStyles);
  const cost = metric === "cost";
  const source = cost ? usage.cost : usage.tokens;
  const colors = kindColors(dark);
  const kinds = [
    { name: "Cache read", value: source.cacheRead, color: colors.cacheRead },
    { name: "Cache write", value: source.cacheWrite, color: colors.cacheWrite },
    { name: "Output", value: source.output, color: colors.output },
    { name: "Uncached input", value: source.input, color: colors.input },
  ];
  const all = kinds.reduce((total, kind) => total + kind.value, 0);
  return (
    <View style={[styles.card, styles.kinds]}>
      <View style={styles.kindBar}>
        {kinds.filter((kind) => kind.value > 0).map((kind) => (
          <View key={kind.name} style={{ flexGrow: Math.max(kind.value / Math.max(all, 1e-9), 0.01), flexBasis: 0, backgroundColor: kind.color }} />
        ))}
      </View>
      <View style={styles.legend}>
        {kinds.map((kind) => (
          <View key={kind.name} style={styles.legendRow}>
            <View style={[styles.swatch, { backgroundColor: kind.color }]} />
            <Text style={styles.legendName}>{kind.name}</Text>
            <Text style={styles.legendValue}>{cost ? money(kind.value) : tokens(kind.value)}</Text>
          </View>
        ))}
      </View>
    </View>
  );
}

/** Each model's part, or each day's (hour's, week's, month's), latest first. */
function Breakdown({ usage, metric, by }: { usage: Usage; metric: Metric; by: "model" | "bucket" }) {
  const styles = useStyles(makeStyles);
  const cost = metric === "cost";
  const unit = unitOf(usage);
  const kinds = (usage.agents ?? []).map((agent) => agent.kind);
  const format = (value: number) => (cost ? money(value) : tokens(value));
  const rows = by === "model"
    ? [...(usage.models ?? [])]
        .sort((a, b) => (cost ? (b.cost - a.cost) || (sum(b.tokens) - sum(a.tokens)) : sum(b.tokens) - sum(a.tokens)))
        .map((model) => {
          const note = modelNote(model, metric);
          const other = cost ? `${tokens(sum(model.tokens))} tokens` : model.priced ? money(model.cost) : "";
          return {
            key: `${model.kind}/${model.model}`,
            name: model.model || "Unknown model",
            mono: true,
            value: cost ? (model.priced ? money(model.cost) : "—") : tokens(sum(model.tokens)),
            detail: [agentLabel(model.kind).name, other, note, cost && !model.priced ? "unpriced" : ""].filter(Boolean).join(" · "),
          };
        })
    : [...(usage.buckets ?? [])].reverse().flatMap((bucket) => {
        const total = kinds.reduce((all, kind) => all + bucketValue(bucket, kind, metric), 0);
        if (total <= 0) return [];
        return [{
          key: String(bucket.start),
          name: rowLabel(unit, new Date(bucket.start)),
          mono: false,
          value: format(total),
          detail: kinds
            .filter((kind) => bucketValue(bucket, kind, metric) > 0)
            .map((kind) => `${agentLabel(kind).name} ${format(bucketValue(bucket, kind, metric))}`)
            .join(" · "),
        }];
      });

  return (
    <View style={styles.card}>
      {rows.map((row, index) => (
        <View key={row.key} style={[styles.breakdownRow, index < rows.length - 1 && styles.divided]}>
          <View style={styles.breakdownBody}>
            <Text style={[styles.breakdownName, row.mono && styles.mono]} numberOfLines={1}>{row.name}</Text>
            {row.detail ? <Text style={styles.detail} numberOfLines={2}>{row.detail}</Text> : null}
          </View>
          <Text style={styles.breakdownValue}>{row.value}</Text>
        </View>
      ))}
      {rows.length === 0 ? <Text style={[styles.note, styles.nothing]}>No usage data for this period.</Text> : null}
    </View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { paddingHorizontal: 16, paddingTop: 6, paddingBottom: 4, flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
    title: {
      ...font.display,
      fontSize: scaled(30),
      lineHeight: scaled(36),
      letterSpacing: -0.6,
      color: c.text,
      paddingHorizontal: 20,
      paddingTop: 8,
    },
    feed: { paddingHorizontal: 16, paddingTop: 14 },
    devices: { marginTop: 12 },
    limits: { marginTop: 12 },
    tabs: { flexDirection: "row", padding: 3, borderRadius: 20, borderWidth: 1, borderColor: c.cardEdge, backgroundColor: c.card },
    tabsSmall: { padding: 2, borderRadius: 16 },
    tab: { flex: 1, height: 32, borderRadius: 16, alignItems: "center", justifyContent: "center" },
    tabSmall: { flex: 0, height: 26, borderRadius: 13, paddingHorizontal: 12 },
    tabOn: { backgroundColor: c.tile },
    tabText: { ...font.sansMedium, fontSize: scaled(13.5), color: c.quiet },
    tabTextSmall: { fontSize: scaled(12.5) },
    tabTextOn: { ...font.sansBold, color: c.text },
    heading: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", paddingHorizontal: 4, paddingTop: 24, paddingBottom: 10 },
    headingText: { ...font.sansBold, fontSize: scaled(17), letterSpacing: -0.2, color: c.text },
    card: { backgroundColor: c.card, borderWidth: 1, borderColor: c.cardEdge, borderRadius: 20, overflow: "hidden" },
    divided: { borderBottomWidth: StyleSheet.hairlineWidth * 2, borderBottomColor: c.divider },
    detail: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(17), color: c.quiet },
    mono: { ...font.monoMedium },
    dot: { width: 8, height: 8, borderRadius: 4 },
    total: { paddingHorizontal: 4, paddingTop: 22, gap: 4 },
    totalValue: { ...font.sansBold, fontSize: scaled(34), lineHeight: scaled(40), letterSpacing: -0.8, color: c.text, fontVariant: ["tabular-nums"] },
    agents: { marginTop: 18 },
    agent: { paddingHorizontal: 16, paddingVertical: 12, gap: 8 },
    agentLine: { flexDirection: "row", alignItems: "center", gap: 9 },
    agentName: { ...font.sansBold, fontSize: scaled(15), color: c.text, flexShrink: 1 },
    agentSessions: { flex: 1 },
    agentValue: { ...font.sansMedium, fontSize: scaled(15), color: c.text, fontVariant: ["tabular-nums"] },
    shareLine: { flexDirection: "row", alignItems: "center", gap: 10 },
    shareTrack: { flex: 1, height: 4, borderRadius: 2, backgroundColor: c.tile, overflow: "hidden" },
    shareFill: { height: 4, borderRadius: 2 },
    sharePercent: { ...font.sans, fontSize: scaled(12), color: c.quiet, minWidth: 34, textAlign: "right", fontVariant: ["tabular-nums"] },
    chartCard: { paddingHorizontal: 16, paddingVertical: 14, gap: 12 },
    readout: { backgroundColor: c.tile, borderRadius: 14, paddingHorizontal: 14, paddingVertical: 12, gap: 7 },
    readoutTitle: { ...font.sansBold, fontSize: scaled(13), color: c.text },
    readoutRow: { flexDirection: "row", alignItems: "center", gap: 8 },
    readoutName: { ...font.sans, fontSize: scaled(13.5), color: c.subtle, flex: 1 },
    readoutValue: { ...font.sansMedium, fontSize: scaled(13.5), color: c.text, fontVariant: ["tabular-nums"] },
    readoutTotal: { ...font.sansBold, color: c.text },
    readoutRule: { height: 1, backgroundColor: c.cardEdge },
    hint: { ...font.sans, fontSize: scaled(12), color: c.hint },
    stats: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
    stat: {
      flexBasis: "47%",
      flexGrow: 1,
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
      borderRadius: 16,
      paddingHorizontal: 14,
      paddingVertical: 12,
      gap: 4,
    },
    statWide: { flexBasis: "100%", flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: 12 },
    statBody: { gap: 4 },
    statValue: { ...font.sansBold, fontSize: scaled(17), color: c.text, fontVariant: ["tabular-nums"] },
    statNote: { maxWidth: 160, textAlign: "right" },
    kinds: { paddingHorizontal: 16, paddingVertical: 14, gap: 12 },
    kindBar: { flexDirection: "row", height: 10, borderRadius: 5, overflow: "hidden", gap: 2 },
    legend: { gap: 9 },
    legendRow: { flexDirection: "row", alignItems: "center", gap: 9 },
    swatch: { width: 9, height: 9, borderRadius: 3 },
    legendName: { ...font.sans, fontSize: scaled(14), color: c.subtle, flex: 1 },
    legendValue: { ...font.sansMedium, fontSize: scaled(14), color: c.text, fontVariant: ["tabular-nums"] },
    breakdownRow: { flexDirection: "row", alignItems: "center", gap: 10, paddingHorizontal: 16, paddingVertical: 12 },
    breakdownBody: { flex: 1, minWidth: 0, gap: 2 },
    breakdownName: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
    breakdownValue: { ...font.sansMedium, fontSize: scaled(14.5), color: c.text, fontVariant: ["tabular-nums"] },
    nothing: { padding: 16 },
    note: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.quiet },
    partial: { marginTop: 14, paddingHorizontal: 4 },
    empty: { marginTop: 22, paddingHorizontal: 4 },
    link: { ...font.sansMedium, fontSize: scaled(13.5), color: c.workingText, marginTop: 8 },
    problem: { marginTop: 22, paddingHorizontal: 4 },
    reading: { marginTop: 40, alignItems: "center", gap: 12 },
  });
