import Feather from "@expo/vector-icons/Feather";
import { Redirect, useFocusEffect, useLocalSearchParams, useRouter } from "expo-router";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Alert,
  FlatList,
  Image,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AgentIcon } from "../../components/AgentIcon";
import { AttachmentStrip } from "../../components/AttachmentStrip";
import { BrandMark } from "../../components/BrandMark";
import { HarnessPickerSheet } from "../../components/HarnessPickerSheet";
import { ManagerCardView } from "../../components/ManagerCards";
import { Markdown } from "../../components/Markdown";
import { MotionPressable } from "../../components/MotionPressable";
import { SwipeToDismiss } from "../../components/SwipeToDismiss";
import { KEEP_READING, ScrollToLatest, SCROLL_AWAY } from "../../components/ScrollToLatest";
import { SeenImage } from "../../components/SeenImage";
import { Thinking } from "../../components/Thinking";
import { VoiceButton } from "../../components/VoiceButton";
import { useStyles, useTheme } from "../../lib/appearance";
import { hostName, useFleet } from "../../lib/fleet";
import { useManager } from "../../lib/manager";
import { chatItems, type ChatItem } from "../../lib/manager-feed";
import { modelName } from "../../lib/manager-models";
import { harnessIconKind, harnessLabel } from "../../lib/review-guide";
import type { ManagerEntry, ManagerSchedule } from "../../lib/protocol";
import { useStore } from "../../lib/store";
import { font, Palette, radius, size, space, scaled } from "../../lib/theme";
import { useAttachments } from "../../lib/use-attachments";
import { chooseImageSource } from "../../lib/image-source-sheet";
import { addSpoken } from "../../lib/voice";
import { ScreenHeader } from "../../components/home/Rows";
import { projectFolder, projectTitle } from "../../lib/today";
import { useKeyboardShown, useTabBarSpace } from "../../components/home/tabSpace";
import { addPastedImagesListener, pasteTakesImages } from "../../modules/image-paste";
import { StickerOnDots, edged, heading } from "../../components/Brand";

/**
 * The conversation with Agentman: the one place to ask what every agent is
 * doing, read what happened, and answer what needs you. The same
 * conversation the Mac shows.
 */
export default function AgentmanRoute() {
  const { device } = useLocalSearchParams<{ device?: string }>();
  const { active, hosts, select } = useFleet();
  const paired = !!device && hosts.some((host) => host.id === device);
  useFocusEffect(useCallback(() => {
    if (device && paired && device !== active) select(device);
  }, [device, paired, active, select]));
  if (device && !paired) return <Redirect href="/" />;
  if (device && device !== active) return null;
  return <AgentmanScreen key={active} />;
}

function AgentmanScreen() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  // A tab now: its box sits over the tab bar, which steps aside for the keyboard.
  const tabBarSpace = useTabBarSpace();
  const keyboardShown = useKeyboardShown();
  const router = useRouter();
  const fleet = useFleet();
  const store = useStore();
  const manager = useManager();
  const activeIndex = Math.max(0, fleet.hosts.findIndex((host) => host.id === fleet.active));
  const activeHost = fleet.hosts[activeIndex];
  const deviceLabel = fleet.hosts.length > 1 && activeHost ? hostName(activeHost, activeIndex) : null;
  const images = useAttachments(store.credentials, store.sealed);
  const [draft, setDraft] = useState("");
  const [sending, setSending] = useState(false);
  const [schedulesOpen, setSchedulesOpen] = useState(false);
  const [modelMenu, setModelMenu] = useState(false);
  const listRef = useRef<FlatList<ChatItem>>(null);
  const [scrolledAway, setScrolledAway] = useState(false);
  const [composerHeight, setComposerHeight] = useState(0);
  // Paste in the box takes an image while it is focused, as in an agent's
  // thread: a paste goes to whichever box has focus.
  const [inputFocused, setInputFocused] = useState(false);
  const { addPasted } = images;
  useEffect(() => {
    if (!inputFocused) return;
    const subscription = addPastedImagesListener((pasted) => void addPasted(pasted));
    return () => subscription?.remove();
  }, [inputFocused, addPasted]);
  const settings = manager.settings;
  const activeHarnessId = settings?.activeSubscription || (settings?.subscription && settings.subscription !== "api_key" ? settings.subscription : "");
  const harnessTitle = settings
    ? activeHarnessId
      ? harnessLabel(settings.subscription, settings.activeSubscription, settings.subscriptions)
      : settings.subscription === "api_key" || settings.keySet
        ? modelName(settings.chatModel)
        : "Choose harness"
    : "";

  // Newest first, for a list that opens on the latest and stays there.
  const rows = useMemo(() => chatItems(manager.entries).reverse(), [manager.entries]);

  // Whatever arrives while the conversation is open has been seen.
  const [focused, setFocused] = useState(false);
  useFocusEffect(useCallback(() => {
    setFocused(true);
    return () => setFocused(false);
  }, []));
  const { markRead, entries } = manager;
  useEffect(() => {
    if (focused) markRead();
  }, [focused, entries, markRead]);

  const reachable = store.connection === "online" && store.daemonOnline;
  const confirmNewChat = () => {
    Alert.alert(
      "Start a new chat?",
      "Starts a new conversation. Agentman saves key context to private notes, and open cards stay.",
      [
        { text: "Cancel", style: "cancel" },
        {
          text: "New chat",
          onPress: () => {
            void manager.reset().then((problem) => problem && images.setError(problem));
          },
        },
      ],
    );
  };
  const canSend = reachable && !manager.needsKey && !sending &&
    (draft.trim().length > 0 || images.attachments.length > 0);

  const send = async () => {
    if (!canSend) return;
    setSending(true);
    // Sending always comes back to the latest, wherever the reader was.
    listRef.current?.scrollToOffset({ offset: 0, animated: true });
    try {
      const uploadIds = await images.upload();
      if (await manager.send(draft.trim(), uploadIds)) {
        setDraft("");
        images.clear();
      }
    } catch (reason) {
      images.setError(reason instanceof Error ? reason.message : String(reason));
    } finally {
      setSending(false);
    }
  };

  return (
    <KeyboardAvoidingView
      style={[styles.page, { paddingTop: insets.top }]}
      behavior={Platform.OS === "ios" ? "padding" : undefined}
    >
      <ScreenHeader
        title="Agentman"
        subtitle={!reachable
          ? deviceLabel ? `Waiting for ${deviceLabel}` : "Waiting for your Mac"
          : manager.thinking
            ? deviceLabel ? `${deviceLabel} · Thinking…` : "Thinking…"
            : manager.schedules.length > 0
              ? `Monitors your agents · ${manager.schedules.length} scheduled`
              : deviceLabel ? `Monitors your agents on ${deviceLabel}` : "Monitors your agents"}
        actions={[
          ...(manager.schedules.length > 0
            ? [{ icon: "clock" as const, label: `${manager.schedules.length} scheduled`, onPress: () => setSchedulesOpen((open) => !open) }]
            : []),
          ...(manager.entries.length > 0 ? [{ icon: "edit" as const, label: "New chat", onPress: confirmNewChat }] : []),
        ]}
      />

      {schedulesOpen ? <Schedules onClose={() => setSchedulesOpen(false)} /> : null}

      <View style={styles.feed}>
      <FlatList
        ref={listRef}
        style={styles.feed}
        data={rows}
        inverted
        maintainVisibleContentPosition={KEEP_READING}
        onScroll={(event) => {
          const away = event.nativeEvent.contentOffset.y > SCROLL_AWAY;
          if (away !== scrolledAway) setScrolledAway(away);
        }}
        scrollEventThrottle={64}
        keyExtractor={(item) => item.key}
        renderItem={({ item }) => <Row item={item} />}
        contentContainerStyle={styles.list}
        keyboardDismissMode="interactive"
        keyboardShouldPersistTaps="handled"
        onEndReached={() => void manager.loadOlder()}
        onEndReachedThreshold={0.4}
        ListHeaderComponent={
          manager.thinking && manager.entries.at(-1)?.streaming !== true ? (
            <View style={styles.thinking}><Thinking label="Thinking" /></View>
          ) : undefined
        }
        ListEmptyComponent={
          <View style={styles.empty}>
            {manager.loaded || !reachable ? (
              <>
                {color.look === "site" ? (
                  <StickerOnDots name="mascot" size={scaled(150)} />
                ) : (
                  <BrandMark size={44} ring={color.paper} />
                )}
                <Text style={styles.emptyTitle}>Ask Agentman about your agents</Text>
                <Text style={styles.emptyText}>
                  Track what your agents are doing, what changed, and what needs your input.
                </Text>
              </>
            ) : (
              <ActivityIndicator color={color.faint} />
            )}
          </View>
        }
      />
      <ScrollToLatest
        visible={scrolledAway}
        onPress={() => listRef.current?.scrollToOffset({ offset: 0, animated: true })}
      />
      </View>

      <View
        style={[styles.composer, { paddingBottom: keyboardShown ? space.sm : tabBarSpace - 6 }]}
        onLayout={(event) => setComposerHeight(event.nativeEvent.layout.height)}
      >
        {manager.problem ? <Text style={styles.problem}>{manager.problem}</Text> : null}
        {images.error ? <Text style={styles.problem}>{images.error}</Text> : null}
        {manager.needsKey ? (
          <View style={styles.notice}>
            <Feather name="zap" size={14} color={color.muted} />
            <View style={styles.noticeBody}>
              <Text style={styles.noticeText}>
                Pick an installed CLI harness on your Mac, or configure an API key.
              </Text>
              {settings ? (
                <MotionPressable onPress={() => setModelMenu(true)} pressedScale={0.96} hitSlop={6} style={styles.noticeButton} accessibilityRole="button">
                  <Text style={styles.noticeAction}>Choose harness</Text>
                </MotionPressable>
              ) : null}
            </View>
          </View>
        ) : (
          <View style={[styles.field, images.attachments.length > 0 && styles.fieldWithImages]}>
            <AttachmentStrip attachments={images.attachments} onRemove={images.remove} />
            {/* Where the box's own Paste can take an image (iOS and the web),
              that is how a copied screenshot goes in; elsewhere a long press
              pastes it. */}
            <Pressable
              onLongPress={
                pasteTakesImages
                  ? undefined
                  : () => {
                      if (images.clipboardReady && images.canAdd) void images.paste();
                    }
              }
              delayLongPress={400}
              accessibilityLabel={images.clipboardReady && !pasteTakesImages ? "Hold to paste the image on the clipboard" : undefined}
            >
              <TextInput
                selectionColor={color.needsYou}
                style={styles.input}
                value={draft}
                onChangeText={setDraft}
                onFocus={() => setInputFocused(true)}
                onBlur={() => setInputFocused(false)}
                placeholder={reachable ? "Ask Agentman about your agents" : "Waiting for your Mac…"}
                placeholderTextColor={color.faint}
                multiline
                editable={reachable}
              />
            </Pressable>
            <View style={styles.toolbar}>
              <MotionPressable
                onPress={() =>
                  chooseImageSource(images.clipboardReady, (source) =>
                    void (source === "paste" ? images.paste() : images.pick()),
                  )
                }
                style={styles.attach}
                disabled={!reachable || !images.canAdd || images.busy}
                accessibilityRole="button"
                accessibilityLabel="Add an image"
              >
                {images.busy ? (
                  <ActivityIndicator size="small" color={color.faint} />
                ) : (
                  <Feather name="plus" size={20} color={reachable ? color.textSecondary : color.faint} />
                )}
              </MotionPressable>
              <View style={[styles.modelSlot, Boolean(settings) && styles.modelSlotFilled]}>
                {settings ? (
                  <MotionPressable onPress={() => setModelMenu(true)} style={styles.modelButton} hitSlop={6}
                    accessibilityRole="button" accessibilityLabel={`Harness ${harnessTitle}. Switch harness`}>
                    {activeHarnessId ? <AgentIcon kind={harnessIconKind(activeHarnessId)} size={14} /> : null}
                    <Text style={styles.modelText} numberOfLines={1} ellipsizeMode="tail">{harnessTitle}</Text>
                    <Feather name="chevron-down" size={13} color={color.muted} style={styles.modelChevron} />
                  </MotionPressable>
                ) : null}
              </View>
              <VoiceButton
                disabled={!reachable}
                onText={(spoken) => setDraft((current) => addSpoken(current, spoken))}
                onProblem={(message) => Alert.alert("Voice", message)}
              />
              {manager.thinking ? (
                <MotionPressable onPress={manager.stop} style={styles.send}
                  accessibilityRole="button" accessibilityLabel="Stop Agentman">
                  <Feather name="square" size={13} color={color.onAccent} />
                </MotionPressable>
              ) : (
                <MotionPressable onPress={() => void send()} disabled={!canSend}
                  style={[styles.send, !canSend && styles.sendDisabled]}
                  accessibilityRole="button" accessibilityLabel="Send to Agentman">
                  {sending ? (
                    <ActivityIndicator size="small" color={color.onAccent} />
                  ) : (
                    <Feather name="arrow-up" size={18} color={canSend ? color.onAccent : color.faint} />
                  )}
                </MotionPressable>
              )}
            </View>
          </View>
        )}
      </View>
      {settings ? (
        <HarnessPickerSheet
          visible={modelMenu}
          settings={settings}
          onSelectSubscription={(id) => {
            void manager.setSubscription(id).then((problem) => problem && images.setError(problem));
          }}
          onSelectModel={(model) => {
            void manager.setChatModel(model).then((problem) => problem && images.setError(problem));
          }}
          onClose={() => setModelMenu(false)}
        />
      ) : null}
    </KeyboardAvoidingView>
  );
}

function Row({ item }: { item: ChatItem }) {
  if (item.kind === "time") return <TimeLine at={item.at} />;
  if (item.kind === "activities") return <ActivityRun entries={item.entries} />;
  if (item.kind === "image") return <ImageActivity entry={item.entry} />;
  return <EntryRow entry={item.entry} />;
}

function EntryRow({ entry }: { entry: ManagerEntry }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  switch (entry.role) {
    case "user":
      return (
        <View style={styles.userRow}>
          {entry.images && entry.images.length > 0 ? <KeptImages names={entry.images} /> : null}
          {entry.text ? (
            <View style={styles.bubble}>
              <Text style={styles.bubbleText} selectable>{entry.text}</Text>
            </View>
          ) : null}
        </View>
      );
    case "assistant":
      // Agentman's mark beside what it says, as the board has it.
      return (
        <View style={styles.reply}>
          <View style={styles.replyMark}>
            <BrandMark size={22} />
          </View>
          <View style={styles.replyBody}>
            {entry.text ? <Markdown>{entry.text}</Markdown> : <Thinking label="Writing" />}
          </View>
        </View>
      );
    case "brief":
    case "agent":
      return <BriefCard entry={entry} />;
    case "card":
      return entry.card ? <ManagerCardView card={entry.card} /> : null;
    case "scheduled":
      return (
        <View style={styles.quietLine}>
          <Feather name="clock" size={12} color={color.faint} />
          <Text style={styles.quietText}>{entry.text}</Text>
        </View>
      );
    case "compacted":
      return (
        <View style={styles.divider} accessibilityLabel={entry.text}>
          <View style={styles.dividerLine} />
          <Text style={styles.dividerText}>{entry.text}</Text>
          <View style={styles.dividerLine} />
        </View>
      );
    case "error":
      return (
        <View style={styles.quietLine}>
          <Feather name="alert-circle" size={12} color={color.errorText} />
          <Text style={[styles.quietText, { color: color.errorText }]}>{entry.text}</Text>
        </View>
      );
    default:
      return <Text style={styles.quietText}>{entry.text}</Text>;
  }
}

/** An icon for what Agentman did. */
function activityIcon(tool?: string): keyof typeof Feather.glyphMap {
  switch (tool) {
    case "send_to_agent": return "send";
    case "answer_question": return "message-square";
    case "approve": return "shield";
    case "interrupt": return "stop-circle";
    case "dismiss_card": return "x-circle";
    case "give_key": return "key";
    case "search_knowledge":
    case "read_knowledge":
    case "save_knowledge": return "book-open";
    case "update_instructions": return "file-text";
    case "view_image": return "image";
    default: return "eye";
  }
}

/** Agentman's tool calls, in the same soft card as an agent's: one line for
 *  one thing it did, a line that opens for several. */
function ActivityRun({ entries }: { entries: ManagerEntry[] }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const [open, setOpen] = useState(false);
  const last = entries[entries.length - 1];
  const step = (entry: ManagerEntry) => (
    <View key={entry.id} style={styles.activityRow}>
      <Feather name={activityIcon(entry.tool)} size={12} color={color.faint} />
      <Text style={styles.activityText} numberOfLines={2}>{entry.text}</Text>
    </View>
  );
  if (entries.length === 1) return <View style={styles.toolCard}>{step(last)}</View>;
  return (
    <View style={styles.toolCard}>
      <MotionPressable onPress={() => setOpen((value) => !value)} style={styles.activityRow} pressedScale={0.995}
        accessibilityRole="button" accessibilityState={{ expanded: open }}>
        <Feather name={activityIcon(last.tool)} size={12} color={color.muted} />
        <Text style={[styles.activityText, styles.activityHead]} numberOfLines={1}>{last.text}</Text>
        <Text style={styles.activityMore}>and {entries.length - 1} more</Text>
        <Feather name={open ? "chevron-down" : "chevron-right"} size={14} color={color.faint} />
      </MotionPressable>
      {open ? <View style={styles.activitySteps}>{entries.map(step)}</View> : null}
    </View>
  );
}

/** An image Agentman looked at: the step in its card, the picture under it. */
function ImageActivity({ entry }: { entry: ManagerEntry }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  if (!entry.sessionId || !entry.path) return null;
  return (
    <View style={styles.imageActivity}>
      <View style={styles.toolCard}>
        <View style={styles.activityRow}>
          <Feather name="image" size={12} color={color.faint} />
          <Text style={styles.activityText} numberOfLines={1}>{entry.text}</Text>
        </View>
      </View>
      <SeenImage sessionId={entry.sessionId} target={{ path: entry.path, request: "read_seen_file" }} />
    </View>
  );
}

/** When the conversation picked up again: "Today, 9:12". */
function TimeLine({ at }: { at: number }) {
  const styles = useStyles(makeStyles);
  const date = new Date(at);
  const today = new Date();
  today.setHours(0, 0, 0, 0);
  const days = Math.round((today.getTime() - new Date(date).setHours(0, 0, 0, 0)) / 86_400_000);
  const day = days <= 0 ? "Today" : days === 1 ? "Yesterday"
    : date.toLocaleDateString(undefined, { weekday: "short", day: "numeric", month: "short" });
  const time = date.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
  return <Text style={styles.timeLine}>{`${day}, ${time}`}</Text>;
}

/** News from one agent, as Agentman put it and the board draws it: the
 *  agent and its project, what happened in a line, the rest under it, and
 *  the way on (Review, or the agent) beside Later, which puts it away. */
function BriefCard({ entry }: { entry: ManagerEntry }) {
  const styles = useStyles(makeStyles);
  const { active } = useFleet();
  const store = useStore();
  const manager = useManager();
  const router = useRouter();
  const session = entry.sessionId ? store.findSession(entry.sessionId) : undefined;
  const brief = entry.sessionId ? manager.briefs[entry.sessionId] : undefined;
  const name = session?.name ?? brief?.name ?? "An agent";
  const text = entry.text.trim();
  const end = text.search(/[.!?](\s|$)/);
  const headline = end > 0 ? text.slice(0, end) : text;
  const rest = end > 0 ? text.slice(end + 1).trim() : "";
  const asks = Boolean(session && (session.question || session.state === "waiting_input"));
  const finished = session?.state === "idle";
  const open = () => {
    if (!session) return;
    if (finished && !asks) {
      router.push(`/workspace/${encodeURIComponent(session.id)}?tab=review`);
      return;
    }
    router.push({ pathname: "/session/[id]", params: { id: session.id, ...(active ? { device: active } : {}) } });
  };
  return (
    <SwipeToDismiss onDismiss={() => void manager.close(entry)} accessibilityLabel={`News about ${name}`}>
      <View style={styles.brief}>
        <View style={styles.briefHead}>
          <View style={styles.briefTile}>
            <AgentIcon kind={session?.kind ?? ""} size={13} />
          </View>
          <Text style={styles.briefName} numberOfLines={1}>{name}</Text>
          {session ? <Text style={styles.briefProject} numberOfLines={1}>{projectTitle(store.prefs, projectFolder(session))}</Text> : null}
        </View>
        {headline ? <Text style={styles.briefHeadline} selectable>{headline}</Text> : null}
        {rest ? <Text style={styles.briefText} selectable>{rest}</Text> : null}
        {brief?.needsYou ? <Text style={styles.briefNeeds}>{brief.needsYou}</Text> : null}
        <View style={styles.briefActions}>
          {session ? (
            <MotionPressable onPress={open} pressedScale={0.96} style={styles.briefPrimary} accessibilityRole="button">
              <Text style={styles.briefPrimaryText}>{asks ? "Answer" : finished ? "Review" : "Open"}</Text>
            </MotionPressable>
          ) : null}
          {/* Puts it away here and on the Mac; so does a swipe. */}
          <MotionPressable onPress={() => void manager.close(entry)} pressedScale={0.96} style={styles.briefLater}
            accessibilityRole="button" accessibilityLabel={`Later: put the news about ${name} away`}>
            <Text style={styles.briefLaterText}>Later</Text>
          </MotionPressable>
        </View>
      </View>
    </SwipeToDismiss>
  );
}

/** Pictures the user sent Agentman, read back from the Mac. */
function KeptImages({ names }: { names: string[] }) {
  const styles = useStyles(makeStyles);
  return (
    <View style={styles.keptRow}>
      {names.map((name) => <KeptImage key={name} name={name} />)}
    </View>
  );
}

function KeptImage({ name }: { name: string }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const manager = useManager();
  const router = useRouter();
  const [uri, setUri] = useState<string | null>(null);
  const [gone, setGone] = useState(false);
  useEffect(() => {
    let current = true;
    void manager.keptImage(name).then((found) => {
      if (!current) return;
      if (found) setUri(found);
      else setGone(true);
    });
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [name]);
  if (gone) {
    return (
      <View style={[styles.kept, styles.keptGone]}>
        <Feather name="image" size={16} color={color.muted} />
        <Text style={styles.keptGoneText}>Sent image</Text>
      </View>
    );
  }
  return (
    <MotionPressable
      onPress={() => router.push(`/agentman-image?name=${encodeURIComponent(name)}`)}
      disabled={!uri}
      style={styles.kept}
      accessibilityRole="imagebutton"
      accessibilityLabel="Sent image. Open full screen"
    >
      {uri ? <Image source={{ uri }} style={styles.keptImage} resizeMode="cover" /> : null}
    </MotionPressable>
  );
}

/** What Agentman has scheduled for itself, each one cancellable. */
function Schedules({ onClose }: { onClose(): void }) {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const manager = useManager();
  const [problem, setProblem] = useState<string | null>(null);
  const describe = (schedule: ManagerSchedule) => {
    const when = new Date(schedule.due).toLocaleString(undefined, {
      weekday: "short", hour: "numeric", minute: "2-digit",
    });
    if (schedule.kind === "watch") return `Watching ${schedule.agentName ?? "an agent"} · until ${when}`;
    return schedule.every ? `Every ${Math.round(schedule.every / 60)} min · next ${when}` : when;
  };
  return (
    <View style={styles.schedules}>
      <View style={styles.schedulesHead}>
        <Text style={styles.schedulesTitle}>Scheduled</Text>
        <MotionPressable onPress={onClose} hitSlop={10} accessibilityRole="button" accessibilityLabel="Close">
          <Feather name="x" size={16} color={color.muted} />
        </MotionPressable>
      </View>
      {manager.schedules.map((schedule) => (
        <View key={schedule.id} style={styles.scheduleRow}>
          <Feather name={schedule.kind === "watch" ? "eye" : "clock"} size={13} color={color.muted} />
          <View style={{ flex: 1 }}>
            <Text style={styles.scheduleText} numberOfLines={2}>{schedule.text}</Text>
            <Text style={styles.scheduleWhen}>{describe(schedule)}</Text>
          </View>
          <MotionPressable
            onPress={() => void manager.cancelSchedule(schedule).then(setProblem)}
            hitSlop={8}
            accessibilityRole="button"
            accessibilityLabel="Cancel"
          >
            <Text style={styles.cancel}>Cancel</Text>
          </MotionPressable>
        </View>
      ))}
      {problem ? <Text style={styles.problem}>{problem}</Text> : null}
    </View>
  );
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    header: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      paddingHorizontal: space.md,
      paddingTop: space.xs,
      paddingBottom: space.sm,
    },
    back: { width: 30, height: 38, alignItems: "center", justifyContent: "center" },
    headerBody: { flex: 1, marginLeft: 2 },
    title: heading(c, scaled(17)),
    subtitle: { ...font.sans, fontSize: size.label, color: c.muted },
    headerButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: 5,
      height: 32,
      paddingHorizontal: 11,
      borderRadius: radius.pill,
      backgroundColor: c.surface,
      ...edged(c, 2),
    },
    headerButtonText: { ...font.sansMedium, fontSize: size.label, color: c.textSecondary },
    headerIcon: { width: 36, height: 36, borderRadius: radius.pill, alignItems: "center", justifyContent: "center", backgroundColor: c.surface, ...edged(c, 2) },
    divider: { flexDirection: "row", alignItems: "center", gap: space.sm },
    dividerLine: { flex: 1, height: StyleSheet.hairlineWidth, backgroundColor: c.line },
    dividerText: { ...font.sans, fontSize: size.label, color: c.faint },
    feed: { flex: 1 },
    list: { paddingHorizontal: space.lg, paddingVertical: space.lg, gap: space.lg },
    thinking: { paddingVertical: space.xs },
    empty: { alignItems: "center", gap: space.sm, paddingHorizontal: space.xl, paddingVertical: space.xxxl },
    emptyTitle: { ...heading(c, scaled(24)), textAlign: "center", marginTop: space.xs },
    emptyText: { ...font.sans, fontSize: size.caption, color: c.muted, textAlign: "center", lineHeight: scaled(19) },

    userRow: { alignItems: "flex-end", gap: space.sm, paddingLeft: space.xxl },
    bubble: {
      backgroundColor: c.bubble,
      borderRadius: radius.lg,
      paddingHorizontal: 14,
      paddingVertical: 10,
    },
    bubbleText: { ...font.sans, fontSize: size.reading, lineHeight: scaled(23), color: c.text },
    keptRow: { flexDirection: "row", flexWrap: "wrap", justifyContent: "flex-end", gap: space.sm },
    kept: {
      width: 110,
      height: 110,
      borderRadius: radius.lg,
      overflow: "hidden",
      backgroundColor: c.fill,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.line,
    },
    keptImage: { width: "100%", height: "100%" },
    keptGone: { alignItems: "center", justifyContent: "center", gap: space.xs },
    keptGoneText: { ...font.sans, fontSize: size.caption, color: c.muted },

    toolCard: {
      paddingHorizontal: 10,
      paddingVertical: 6,
      borderRadius: radius.md,
      borderWidth: 1,
      borderColor: c.toolCardEdge,
      backgroundColor: c.toolCard,
    },
    activityRow: { flexDirection: "row", alignItems: "center", gap: 8, minHeight: 22 },
    activityText: { flex: 1, ...font.sans, fontSize: size.caption, color: c.textSecondary },
    activityHead: { color: c.muted },
    activityMore: { ...font.sans, fontSize: size.caption, color: c.faint },
    activitySteps: { gap: 6, paddingTop: 6, paddingLeft: space.lg },
    imageActivity: { gap: space.sm },

    brief: {
      gap: 6,
      padding: 14,
      borderRadius: radius.lg,
      ...edged(c, 3),
      backgroundColor: c.surface,
    },
    briefHead: { flexDirection: "row", alignItems: "center", gap: space.sm },
    briefName: { flex: 1, ...font.sansMedium, fontSize: size.body, color: c.text },
    briefClose: { width: 24, height: 24, marginRight: -4, alignItems: "center", justifyContent: "center" },
    briefText: { ...font.sans, fontSize: size.reading, lineHeight: scaled(23), color: c.textSecondary },
    briefNeeds: { ...font.sans, fontSize: size.caption, color: c.needsYouText },

    quietLine: { flexDirection: "row", alignItems: "center", gap: 6 },
    quietText: { flex: 1, ...font.sans, fontSize: size.caption, color: c.faint },

    schedules: {
      marginHorizontal: space.lg,
      marginBottom: space.sm,
      padding: space.md,
      gap: space.sm,
      borderRadius: radius.lg,
      ...edged(c, 3),
      backgroundColor: c.surface,
    },
    schedulesHead: { flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
    schedulesTitle: { ...font.sansMedium, fontSize: size.caption, color: c.muted },
    scheduleRow: { flexDirection: "row", alignItems: "center", gap: space.sm },
    scheduleText: { ...font.sans, fontSize: size.caption, color: c.text },
    scheduleWhen: { ...font.sans, fontSize: size.label, color: c.faint },
    cancel: { ...font.sansMedium, fontSize: size.label, color: c.errorText },

    composer: { paddingHorizontal: space.lg, paddingTop: space.sm, gap: space.xs, backgroundColor: c.paper },
    problem: { ...font.sans, fontSize: size.label, color: c.errorText, paddingHorizontal: space.xs },
    notice: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.sm,
      padding: space.md,
      borderRadius: radius.lg,
      backgroundColor: c.cream,
      ...edged(c),
    },
    noticeBody: { flex: 1, gap: space.xs },
    noticeText: { ...font.sans, fontSize: size.caption, lineHeight: scaled(19), color: c.textSecondary },
    noticeAction: { ...font.sansMedium, fontSize: size.caption, color: c.working },
    field: {
      backgroundColor: c.surface,
      borderRadius: radius.xxl,
      ...edged(c, 3),
      paddingHorizontal: 6,
      paddingTop: 4,
      paddingBottom: 6,
    },
    fieldWithImages: { borderRadius: radius.lg, paddingTop: space.sm, paddingLeft: space.sm },
    input: {
      minHeight: 38,
      maxHeight: 120,
      paddingHorizontal: 10,
      paddingTop: space.sm,
      paddingBottom: space.xs,
      ...font.sans,
      fontSize: size.body,
      color: c.text,
    },
    toolbar: { flexDirection: "row", alignItems: "center", gap: space.xs, minWidth: 0 },
    modelSlot: {
      flex: 1,
      minWidth: 0,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "flex-end",
    },
    modelSlotFilled: { minWidth: 76 },
    modelButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: 3,
      height: 32,
      maxWidth: "100%",
      minWidth: 0,
      flexShrink: 1,
      paddingHorizontal: 7,
      borderRadius: radius.pill,
    },
    modelChevron: { flexShrink: 0 },
    modelText: { flexShrink: 1, minWidth: 0, ...font.sansMedium, fontSize: scaled(13), color: c.muted },
    attach: { width: 34, height: 34, borderRadius: radius.md, alignItems: "center", justifyContent: "center", flexShrink: 0 },
    send: {
      width: 36,
      height: 36,
      borderRadius: radius.pill,
      backgroundColor: c.flood,
      alignItems: "center",
      justifyContent: "center",
      flexShrink: 0,
    },
    sendDisabled: { backgroundColor: c.fill },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    header: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      paddingHorizontal: space.md,
      paddingTop: space.xs,
      paddingBottom: space.sm,
    },
    back: { width: 30, height: 38, alignItems: "center", justifyContent: "center" },
    headerBody: { flex: 1, marginLeft: 2 },
    title: { ...font.sansMedium, fontSize: size.body, color: c.text },
    subtitle: { ...font.sans, fontSize: size.label, color: c.muted },
    headerButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: 5,
      height: 32,
      paddingHorizontal: 11,
      borderRadius: radius.pill,
      backgroundColor: c.fill,
    },
    headerButtonText: { ...font.sansMedium, fontSize: size.label, color: c.textSecondary },
    headerIcon: { width: 36, height: 36, borderRadius: radius.pill, alignItems: "center", justifyContent: "center", backgroundColor: c.fill },
    divider: { flexDirection: "row", alignItems: "center", gap: space.sm },
    dividerLine: { flex: 1, height: StyleSheet.hairlineWidth, backgroundColor: c.line },
    dividerText: { ...font.sans, fontSize: size.label, color: c.faint },
    feed: { flex: 1 },
    list: { paddingHorizontal: space.lg, paddingVertical: space.lg, gap: space.lg },
    thinking: { paddingVertical: space.xs },
    empty: { alignItems: "center", gap: space.sm, paddingHorizontal: space.xl, paddingVertical: space.xxxl },
    emptyTitle: { ...font.sansMedium, fontSize: size.body, color: c.text, marginTop: space.sm },
    emptyText: { ...font.sans, fontSize: size.caption, color: c.muted, textAlign: "center", lineHeight: scaled(19) },

    userRow: { alignItems: "flex-end", gap: space.sm, paddingLeft: space.xxl },
    bubble: {
      backgroundColor: c.fill,
      borderRadius: radius.lg,
      paddingHorizontal: 14,
      paddingVertical: 10,
    },
    bubbleText: { ...font.sans, fontSize: size.reading, lineHeight: scaled(23), color: c.text },
    keptRow: { flexDirection: "row", flexWrap: "wrap", justifyContent: "flex-end", gap: space.sm },
    kept: {
      width: 110,
      height: 110,
      borderRadius: radius.lg,
      overflow: "hidden",
      backgroundColor: c.fill,
      borderWidth: StyleSheet.hairlineWidth,
      borderColor: c.line,
    },
    keptImage: { width: "100%", height: "100%" },
    keptGone: { alignItems: "center", justifyContent: "center", gap: space.xs },
    keptGoneText: { ...font.sans, fontSize: size.caption, color: c.muted },

    toolCard: {
      paddingHorizontal: 10,
      paddingVertical: 6,
      borderRadius: radius.md,
      borderWidth: 1,
      borderColor: c.toolCardEdge,
      backgroundColor: c.toolCard,
    },
    activityRow: { flexDirection: "row", alignItems: "center", gap: 8, minHeight: 22 },
    activityText: { flex: 1, ...font.sans, fontSize: size.caption, color: c.textSecondary },
    activityHead: { color: c.muted },
    activityMore: { ...font.sans, fontSize: size.caption, color: c.faint },
    activitySteps: { gap: 6, paddingTop: 6, paddingLeft: space.lg },
    imageActivity: { gap: space.sm },

    brief: {
      gap: 6,
      padding: 14,
      borderRadius: radius.lg,
      borderWidth: 1,
      borderColor: c.line,
      backgroundColor: c.surface,
    },
    briefHead: { flexDirection: "row", alignItems: "center", gap: space.sm },
    briefName: { flex: 1, ...font.sansMedium, fontSize: size.body, color: c.text },
    briefClose: { width: 24, height: 24, marginRight: -4, alignItems: "center", justifyContent: "center" },
    briefText: { ...font.sans, fontSize: size.reading, lineHeight: scaled(23), color: c.textSecondary },
    briefNeeds: { ...font.sans, fontSize: size.caption, color: c.needsYouText },

    quietLine: { flexDirection: "row", alignItems: "center", gap: 6 },
    quietText: { flex: 1, ...font.sans, fontSize: size.caption, color: c.faint },

    schedules: {
      marginHorizontal: space.lg,
      marginBottom: space.sm,
      padding: space.md,
      gap: space.sm,
      borderRadius: radius.lg,
      borderWidth: 1,
      borderColor: c.line,
      backgroundColor: c.surface,
    },
    schedulesHead: { flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
    schedulesTitle: { ...font.sansMedium, fontSize: size.caption, color: c.muted },
    scheduleRow: { flexDirection: "row", alignItems: "center", gap: space.sm },
    scheduleText: { ...font.sans, fontSize: size.caption, color: c.text },
    scheduleWhen: { ...font.sans, fontSize: size.label, color: c.faint },
    cancel: { ...font.sansMedium, fontSize: size.label, color: c.errorText },

    composer: { paddingHorizontal: space.lg, paddingTop: space.sm, gap: space.xs, backgroundColor: c.paper },
    problem: { ...font.sans, fontSize: size.label, color: c.errorText, paddingHorizontal: space.xs },
    notice: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: space.sm,
      padding: space.md,
      borderRadius: radius.lg,
      backgroundColor: c.fill,
    },
    noticeBody: { flex: 1, gap: space.xs },
    noticeText: { ...font.sans, fontSize: size.caption, lineHeight: scaled(19), color: c.textSecondary },
    noticeAction: { ...font.sansMedium, fontSize: size.caption, color: c.working },
    field: {
      backgroundColor: c.surface,
      borderRadius: radius.xxl,
      borderWidth: 1,
      borderColor: c.line,
      paddingHorizontal: 6,
      paddingTop: 4,
      paddingBottom: 6,
    },
    fieldWithImages: { borderRadius: radius.lg, paddingTop: space.sm, paddingLeft: space.sm },
    input: {
      minHeight: 38,
      maxHeight: 120,
      paddingHorizontal: 10,
      paddingTop: space.sm,
      paddingBottom: space.xs,
      ...font.sans,
      fontSize: size.body,
      color: c.text,
    },
    toolbar: { flexDirection: "row", alignItems: "center", gap: space.xs, minWidth: 0 },
    modelSlot: {
      flex: 1,
      minWidth: 0,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "flex-end",
    },
    modelSlotFilled: { minWidth: 76 },
    modelButton: {
      flexDirection: "row",
      alignItems: "center",
      gap: 3,
      height: 32,
      maxWidth: "100%",
      minWidth: 0,
      flexShrink: 1,
      paddingHorizontal: 7,
      borderRadius: radius.pill,
    },
    modelChevron: { flexShrink: 0 },
    modelText: { flexShrink: 1, minWidth: 0, ...font.sansMedium, fontSize: scaled(13), color: c.muted },
    attach: { width: 34, height: 34, borderRadius: radius.md, alignItems: "center", justifyContent: "center", flexShrink: 0 },
    send: {
      width: 36,
      height: 36,
      borderRadius: radius.pill,
      backgroundColor: c.working,
      alignItems: "center",
      justifyContent: "center",
      flexShrink: 0,
    },
    sendDisabled: { backgroundColor: c.fill },
  });

// Today's styles for the Classic theme, the website's look's above them
// (see lib/theme: a palette's look). Keys only the new look has keep its
// values, for what only the new look shows.
type Styles = ReturnType<typeof makeSiteStyles> & ReturnType<typeof makeClassicStyles> & ReturnType<typeof makeRedesignStyles>;
const makeStyles = (c: Palette): Styles =>
  ({
    ...(c.look === "site" ? makeSiteStyles(c) : { ...makeSiteStyles(c), ...makeClassicStyles(c) }),
    ...makeRedesignStyles(c),
  }) as Styles;

/** The board's Agentman over both looks: news as an outlined card with its
 *  way on, Agentman's mark beside what it says, and when it picked up. */
const makeRedesignStyles = (c: Palette) =>
  StyleSheet.create({
    // The no-key notice as the redesign's cards are: outlined, its action an
    // outlined button rather than a blue link.
    notice: {
      flexDirection: "row",
      alignItems: "flex-start",
      gap: 10,
      paddingHorizontal: 14,
      paddingVertical: 12,
      borderRadius: 18,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    noticeBody: { flex: 1, gap: 10 },
    noticeText: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.subtle },
    noticeButton: {
      alignSelf: "flex-start",
      height: 34,
      paddingHorizontal: 14,
      borderRadius: 17,
      borderWidth: 1,
      borderColor: c.outline,
      justifyContent: "center",
    },
    noticeAction: { ...font.sansMedium, fontSize: scaled(13.5), color: c.text },
    timeLine: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, textAlign: "center", paddingVertical: 4 },
    reply: { flexDirection: "row", gap: 10, alignItems: "flex-start" },
    replyMark: { paddingTop: 2 },
    replyBody: { flex: 1, minWidth: 0 },
    brief: {
      backgroundColor: c.card,
      borderWidth: 1,
      borderColor: c.cardEdge,
      borderRadius: 20,
      paddingHorizontal: 16,
      paddingTop: 14,
      paddingBottom: 14,
      gap: 8,
    },
    briefHead: { flexDirection: "row", alignItems: "center", gap: 8 },
    briefTile: { width: 24, height: 24, borderRadius: 7, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    briefName: { flex: 1, ...font.sansMedium, fontSize: scaled(13.5), color: c.subtle },
    briefProject: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, maxWidth: "35%" },
    briefHeadline: { ...font.sansBold, fontSize: scaled(15.5), lineHeight: scaled(21), color: c.text },
    briefText: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.subtle },
    briefNeeds: { ...font.sans, fontSize: scaled(13.5), color: c.needsYouText },
    briefActions: { flexDirection: "row", gap: 8, marginTop: 4 },
    briefPrimary: { height: 36, paddingHorizontal: 18, borderRadius: 18, backgroundColor: c.primary, justifyContent: "center" },
    briefPrimaryText: { ...font.sansBold, fontSize: scaled(14), color: c.onPrimary },
    briefLater: { height: 36, paddingHorizontal: 16, borderRadius: 18, borderWidth: 1, borderColor: c.outline, justifyContent: "center" },
    briefLaterText: { ...font.sansMedium, fontSize: scaled(14), color: c.text },
  });

