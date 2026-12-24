import Feather from "@expo/vector-icons/Feather";
import { useFocusEffect, useLocalSearchParams, useRouter } from "expo-router";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import Animated, { useAnimatedKeyboard, useAnimatedStyle } from "react-native-reanimated";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { CommitList } from "../../components/CommitList";
import { ContentColumn } from "../../components/ContentColumn";
import { FileBadge } from "../../components/FileBadge";
import { MotionPressable } from "../../components/MotionPressable";
import { Popover, PopoverItem } from "../../components/Popover";
import { GlassButton } from "../../components/home/Glass";
import { useGitState } from "../../components/home/gitState";
import { CommitSheet } from "../../components/review/CommitSheet";
import { FilterSheet } from "../../components/review/FilterSheet";
import {
  GuidedReviewBody,
  GuidedReviewFooter,
  type ReviewMode,
} from "../../components/review/GuidedReviewBody";
import { TopFade } from "../../components/home/TopFade";
import { useStyles, useTheme } from "../../lib/appearance";
import { appendPage, commitMatches } from "../../lib/commits";
import { askToCompose } from "../../lib/compose";
import { useFleet } from "../../lib/fleet";
import { markSeen } from "../../lib/seen";
import { useManager } from "../../lib/manager";
import {
  changeListSignature,
  composeReviewNotesPrompt,
  computeReviewBreakdown,
  headerDisplayCounts,
  localFallbackGuide,
} from "../../lib/review-guide";
import {
  clearReviewNotes,
  removeReviewNote,
  setCachedReviewGuide,
  setReviewFilters,
  useSessionReview,
} from "../../lib/review-store";
import { projectFolder, projectTitle } from "../../lib/today";
import {
  ReviewChapter,
  ReviewGuide,
  ReviewLink,
  WorkspaceBranch,
  WorkspaceChange,
  WorkspaceCommit,
  WorkspaceResult,
} from "../../lib/protocol";
import { useStore } from "../../lib/store";
import { ago, font, Palette, radius, size, space, scaled } from "../../lib/theme";
import { edged, heading } from "../../components/Brand";

/** A directory listing is worth filtering long before it is worth paging. */
const FILTER_FROM_ENTRIES = 8;

// Review first, as the board has it: what the agent changed, to look over
// and commit; then the folder's files; then its history.
type Tab = "review" | "files" | "history";
const TABS: { value: Tab; label: string }[] = [
  { value: "review", label: "Review" },
  { value: "files", label: "Files" },
  { value: "history", label: "History" },
];
/** The tab a link names, by its old names too ("changes", "commits"). */
function tabNamed(name: string | undefined): Tab {
  if (name === "files") return "files";
  if (name === "commits" || name === "history") return "history";
  return "review";
}

export default function WorkspaceScreen() {
  const {
    id,
    path: pathParam,
    tab: tabParam,
  } = useLocalSearchParams<{
    id: string;
    path?: string;
    tab?: string;
  }>();
  const sessionId = decodeURIComponent(String(id));
  // Folders are local state rather than routes. Pushing a screen per level
  // rebuilt the header and tabs on every tap and made "back" walk out one
  // directory at a time; this keeps one page whose listing changes.
  const [folder, setFolder] = useState(
    typeof pathParam === "string" ? pathParam : "",
  );
  const store = useStore();
  const session = store.findSession(sessionId);
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  // Openable on any tab. Arriving from "3 files changed" and landing on a
  // directory listing means tapping again to reach the thing that was named on
  // the button you pressed.
  const [tab, setTab] = useState<Tab>(() => tabNamed(tabParam));
  const [result, setResult] = useState<WorkspaceResult | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  const [refresh, setRefresh] = useState(0);
  const [filter, setFilter] = useState("");
  // History arrives a page at a time. The first page is the screen's ordinary
  // load; older pages are added below it on request.
  const [commits, setCommits] = useState<WorkspaceCommit[]>([]);
  const [olderCommits, setOlderCommits] = useState(false);
  const [loadingOlder, setLoadingOlder] = useState(false);
  const [olderError, setOlderError] = useState("");
  // Bumped on every fresh load, so an older page that lands after a refresh
  // or a change of tab is dropped rather than added to a list it is not from.
  const generation = useRef(0);
  // The branch whose history is shown; null for whatever is checked out.
  // Showing a branch reads its history and checks nothing out, so an agent
  // working here keeps its branch, its index and its files.
  const [shownBranch, setShownBranch] = useState<WorkspaceBranch | null>(null);
  const [branches, setBranches] = useState<WorkspaceBranch[]>([]);
  const [branchMenu, setBranchMenu] = useState(false);
  const [loadingBranches, setLoadingBranches] = useState(false);
  const [branchError, setBranchError] = useState("");
  const [headerHeight, setHeaderHeight] = useState(0);

  // Reviewing what it did is seeing it: Today stops offering it to review.
  const { active } = useFleet();
  const seenAt = session?.lastActivityAt;
  useFocusEffect(useCallback(() => {
    if (session && active) markSeen(active, session, store);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [active, session?.id, seenAt, Boolean(store.prefs)]));

  // Review: what Agentman made of the work, the branch, and committing it.
  const brief = useManager().briefs[sessionId];
  const sessionReview = useSessionReview(sessionId);
  // The changes themselves at once; the guide first only when one is
  // already written, rather than "Preparing" while it is.
  const [reviewMode, setReviewMode] = useState<ReviewMode>(() => (sessionReview.guide ? "guide" : "diff"));
  const [filterOpen, setFilterOpen] = useState(false);
  const [commitSheetOpen, setCommitSheetOpen] = useState(false);
  const [guide, setGuide] = useState<ReviewGuide | null>(null);
  const [guideLoading, setGuideLoading] = useState(false);
  const sessionCwd = session?.cwd;
  const { git, setGit, read: readGit } = useGitState(
    store,
    sessionId,
    `${session?.state ?? ""}\0${sessionCwd ?? ""}`,
  );
  const [diffScope, setDiffScope] = useState<"uncommitted" | "branch">("uncommitted");
  const canShowBranch = Boolean(
    git?.branch && ((git.defaultBranch && git.branch !== git.defaultBranch) || git.ahead > 0),
  );
  const lastCwd = useRef(sessionCwd);
  useEffect(() => {
    if (lastCwd.current === sessionCwd) return;
    lastCwd.current = sessionCwd;
    setFolder("");
    setShownBranch(null);
  }, [sessionCwd]);
  const [acting, setActing] = useState<string | null>(null);
  const [problem, setProblem] = useState("");
  // Written here when Agentman can't write the commit message (no API key).
  const [message, setMessage] = useState<string | null>(null);
  const [footHeight, setFootHeight] = useState(0);
  // The foot rides the keyboard while a commit message is written in it.
  const keyboard = useAnimatedKeyboard();
  const footStyle = useAnimatedStyle(() => ({
    bottom: keyboard.height.value,
    paddingBottom: keyboard.height.value > 0 ? 12 : Math.max(insets.bottom, 12),
  }));
  const [refreshing, setRefreshing] = useState(false);
  const reviewed = tab === "review" ? (result?.changes ?? []) : [];
  // One git action at a time, its outcome said under the buttons; the list
  // and the branch are read again after.
  const act = (label: string, request: Parameters<typeof store.ask>[0]) => {
    if (acting) return;
    setActing(label);
    setProblem("");
    store
      .ask(request, 120_000)
      .then((reply) => {
        if (reply.git) setGit(reply.git);
        setMessage(null);
        setCommitSheetOpen(false);
      })
      .catch((reason: Error) => {
        // Agentman couldn't write the message: say why, and take one here.
        const why = /^write a commit message: (.+)$/i.exec(reason.message)?.[1];
        if (why && request.type === "git_commit") {
          setMessage((written) => written ?? "");
          setCommitSheetOpen(true);
          setProblem(`${why.charAt(0).toUpperCase()}${why.slice(1).replace(/; write the message yourself$/, "")}. Write it here.`);
          return;
        }
        setProblem(reason.message.charAt(0).toUpperCase() + reason.message.slice(1));
      })
      .finally(() => {
        setActing(null);
        setRefresh((value) => value + 1);
      });
  };
  const commitWithMessage = (customMessage: string) =>
    act("Committing…", {
      type: "git_commit",
      sessionId,
      text: customMessage,
      paths: reviewed.map((change) => change.path),
    });
  const push = () => act("Pushing…", { type: "git_push", sessionId });
  // Its title and description written on the Mac, from the branch's work.
  const createPR = () => act("Opening PR…", { type: "git_create_pr", sessionId });
  // Back to the conversation, its message box ready: the task's own screen
  // if it is under this one, else in this one's place.
  const askForChanges = () => {
    askToCompose(sessionId);
    router.dismissTo({ pathname: "/session/[id]", params: { id: sessionId } });
  };
  const sendQueuedNotes = () => {
    const prompt = composeReviewNotesPrompt(sessionReview.notes);
    if (!prompt) return;
    clearReviewNotes(sessionId);
    store.sendMessage(sessionId, prompt, []);
    router.dismissTo({ pathname: "/session/[id]", params: { id: sessionId } });
  };

  useEffect(() => {
    let current = true;
    generation.current += 1;
    setLoading(true);
    setError("");
    setResult(null);
    setCommits([]);
    setOlderCommits(false);
    setLoadingOlder(false);
    setOlderError("");
    void store
      .workspace(
        sessionId,
        tab === "files" ? "list_files" : tab === "review" ? "list_changes" : "list_commits",
        tab === "files" ? folder : "",
        undefined,
        tab === "history" && shownBranch
          ? { ref: shownBranch.ref }
          : tab === "review" && diffScope === "branch"
            ? { scope: "branch" }
            : undefined,
      )
      .then((value) => {
        if (!current) return;
        setResult(value);
        if (tab === "history") {
          setCommits(value.commits ?? []);
          setOlderCommits(value.truncated === true);
        }
      })
      .catch((reason) => {
        if (current)
          setError(reason instanceof Error ? reason.message : String(reason));
      })
      .finally(() => {
        if (current) setLoading(false);
      });
    return () => {
      current = false;
    };
    // The request is keyed to route, cwd, scope and refresh, not to store's changing snapshot.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionId, sessionCwd, folder, tab, diffScope, refresh, shownBranch?.ref]);

  // Guided Review walkthrough: only requested once the agent is idle and settled.
  const reviewList = tab === "review" ? (result?.changes ?? []) : [];
  const guideSig = useMemo(
    () => changeListSignature(sessionCwd, diffScope, reviewList),
    [sessionCwd, diffScope, reviewList],
  );
  const sessionBusy = session?.state === "busy";
  useEffect(() => {
    if (tab !== "review" || sessionBusy || reviewList.length === 0) {
      setGuideLoading(false);
      if (reviewList.length === 0) setGuide(null);
      return;
    }
    if (sessionReview.guide?.signature === guideSig) {
      setGuide(sessionReview.guide.guide);
      setGuideLoading(false);
      return;
    }
    let cancelled = false;
    // Brief settle delay after a turn completes so momentary state flickers never start a guide write.
    const timer = setTimeout(() => {
      if (cancelled) return;
      setGuideLoading(true);
      store
        .ask(
          {
            type: "review_guide",
            sessionId,
            ...(diffScope === "branch" ? { scope: "branch" as const } : {}),
          },
          60_000,
        )
        .then((reply) => {
          if (cancelled) return;
          if (reply.reviewGuide) {
            setGuide(reply.reviewGuide);
            setCachedReviewGuide(sessionId, guideSig, reply.reviewGuide);
          } else {
            const fallback = localFallbackGuide(
              reviewList,
              diffScope,
              result?.baseBranch ?? git?.defaultBranch,
            );
            setGuide(fallback);
            setCachedReviewGuide(sessionId, guideSig, fallback);
          }
        })
        .catch(() => {
          if (cancelled) return;
          const fallback = localFallbackGuide(
            reviewList,
            diffScope,
            result?.baseBranch ?? git?.defaultBranch,
          );
          setGuide(fallback);
          setCachedReviewGuide(sessionId, guideSig, fallback);
        })
        .finally(() => {
          if (!cancelled) setGuideLoading(false);
        });
    }, 450);
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [tab, sessionId, sessionBusy, guideSig, diffScope, store.daemonOnline]);

  // A filter typed in one folder means nothing in the next one.
  useEffect(() => setFilter(""), [folder, tab]);

  const openFolder = (name: string) =>
    setFolder(folder ? `${folder}/${name}` : name);
  const loadOlder = () => {
    if (loadingOlder) return;
    const asked = generation.current;
    setLoadingOlder(true);
    setOlderError("");
    void store
      .workspace(
        sessionId,
        "list_commits",
        "",
        commits.length,
        shownBranch ? { ref: shownBranch.ref } : undefined,
      )
      .then((page) => {
        if (generation.current !== asked) return;
        setCommits((shown) => appendPage(shown, page.commits ?? []));
        setOlderCommits(page.truncated === true);
      })
      .catch((reason) => {
        if (generation.current === asked)
          setOlderError(reason instanceof Error ? reason.message : String(reason));
      })
      .finally(() => {
        if (generation.current === asked) setLoadingOlder(false);
      });
  };
  // Branches come and go while agents work, so the list is read each time
  // the menu opens rather than once.
  const openBranches = () => {
    if (loadingBranches) return;
    setLoadingBranches(true);
    setBranchError("");
    void store
      .workspace(sessionId, "list_branches")
      .then((value) => {
        setBranches(value.branches ?? []);
        setBranchMenu(true);
      })
      .catch((reason) =>
        setBranchError(reason instanceof Error ? reason.message : String(reason)),
      )
      .finally(() => setLoadingBranches(false));
  };
  const openCommit = (commit: WorkspaceCommit) =>
    router.push(
      `/commit/${encodeURIComponent(sessionId)}?sha=${encodeURIComponent(commit.hash)}`,
    );
  const openFile = (name: string, initial: "code" | "diff" = "code") => {
    const next = tab === "files" && folder ? `${folder}/${name}` : name;
    router.push(
      `/file/${encodeURIComponent(sessionId)}?path=${encodeURIComponent(next)}&tab=${initial}`,
    );
  };
  /** Jump straight to an ancestor instead of stepping up one level at a time. */
  const openCrumb = (depth: number) =>
    setFolder(folder.split("/").slice(0, depth).join("/"));
  // Back leaves the workspace only from the root; inside, it goes up a level,
  // which is what the breadcrumb implies.
  const goBack = () => {
    if (folder) openCrumb(folder.split("/").length - 1);
    else router.back();
  };

  const needle = filter.trim().toLowerCase();
  const entries = useMemo(() => {
    const all = result?.entries ?? [];
    if (!needle) return all;
    return all.filter((entry) => entry.name.toLowerCase().includes(needle));
  }, [result, needle]);
  const changes = useMemo(() => {
    const all = result?.changes ?? [];
    if (!needle) return all;
    return all.filter((change) => change.path.toLowerCase().includes(needle));
  }, [result, needle]);
  const shownCommits = useMemo(
    () => commits.filter((commit) => commitMatches(commit, needle)),
    [commits, needle],
  );

  const crumbs = folder ? folder.split("/") : [];
  const total =
    tab === "files"
      ? (result?.entries?.length ?? 0)
      : tab === "review"
        ? (result?.changes?.length ?? 0)
        : commits.length;
  const more = tab === "history" ? olderCommits : result?.truncated === true;
  const noun = tab === "history" ? "commit" : "item";
  // The checked-out branch, which the Mac reports with every page of history.
  const checkedOut = result?.kind === "commits" ? result.branch : undefined;
  // Offered once there is history to choose from, and kept through a failed
  // load, so a branch deleted since it was chosen can be swapped for another.
  const branch =
    tab === "history" && (result?.kind === "commits" || shownBranch)
      ? (shownBranch?.name ?? checkedOut ?? "HEAD")
      : undefined;
  const branchItems: PopoverItem[] = useMemo(() => {
    // The checked-out branch first, then local branches, then remote ones,
    // each newest first as the Mac sent them.
    const order = (item: WorkspaceBranch) => (item.current ? 0 : item.remote ? 2 : 1);
    const sorted = [...branches].sort((a, b) => order(a) - order(b));
    const items: PopoverItem[] = sorted.map((item) => ({
      key: item.ref,
      label: item.name,
      mono: true,
      icon: item.remote ? "cloud" : "git-branch",
      detail: item.current ? "checked out" : ago(item.updatedAt),
      checked: shownBranch ? shownBranch.ref === item.ref : item.current === true,
      onPress: () => setShownBranch(item.current ? null : item),
    }));
    // A detached HEAD is on no branch, so it has its own way back.
    if (!branches.some((item) => item.current)) {
      items.unshift({
        key: "HEAD",
        label: "HEAD",
        mono: true,
        icon: "git-commit",
        detail: "checked out",
        checked: shownBranch === null,
        onPress: () => setShownBranch(null),
      });
    }
    return items;
  }, [branches, shownBranch]);
  const hidden = result?.hidden ?? 0;
  const hiddenLabel = `${hidden} ${hidden === 1 ? "file" : "files"}`;
  // Raw Diff mode has its own inline filter bar; Guide mode uses chapters + FilterSheet.
  const showFilter = tab !== "review" && !loading && !error && total >= FILTER_FROM_ENTRIES;
  const breakdown = useMemo(() => computeReviewBreakdown(reviewed), [reviewed]);
  const pillCounts = useMemo(
    () => headerDisplayCounts(reviewed, sessionReview.showTotalCounts),
    [reviewed, sessionReview.showTotalCounts],
  );
  const pillAdded = pillCounts.added;
  const pillRemoved = pillCounts.removed;
  const pillApprox = pillCounts.approximate;
  const testsPassed = Boolean(
    brief?.done?.some((line) => /\b(test|tests|pass|passed|green|check)\b/i.test(line)),
  );

  const openChange = (change: WorkspaceChange, chapter?: ReviewChapter, link?: ReviewLink) => {
    const totalChapters = guide?.chapters.length ?? 0;
    router.push({
      pathname: "/change",
      params: {
        session: sessionId,
        path: change.path,
        ...(diffScope === "branch" ? { scope: "branch" } : {}),
        ...(chapter ? { chapterIndex: String(chapter.index), chapterTotal: String(totalChapters), chapterTitle: chapter.title } : {}),
        ...(link?.text ? { linkText: link.text } : {}),
        ...(link?.startLine ? { startLine: String(link.startLine) } : {}),
        ...(link?.endLine ? { endLine: String(link.endLine) } : {}),
        ...(link?.highlight ? { highlight: link.highlight } : {}),
      },
    });
  };

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      {/* Measured so the branch menu opens just under the header. */}
      <View
        onLayout={(event) => setHeaderHeight(event.nativeEvent.layout.height)}
      >
        <ContentColumn style={styles.header}>
          <View style={styles.topBar}>
            <GlassButton icon="chevron-left" iconSize={22} label={folder ? "Up one folder" : "Back"} onPress={goBack} />
            <View style={styles.heading}>
              <Text style={styles.title} numberOfLines={1} accessibilityRole="header">
                {tab === "files" && crumbs.length > 0 ? crumbs[crumbs.length - 1] : (session?.name ?? "Review")}
              </Text>
              <Text style={styles.subtitle} numberOfLines={1}>
                {tab === "review" && reviewMode === "diff" && reviewed.length > 0 ? (
                  <>
                    {`${reviewed.length} ${reviewed.length === 1 ? "file" : "files"} · `}
                    {breakdown.total.added > 0 ? <Text style={{ color: color.added }}>{`+${breakdown.total.added} `}</Text> : null}
                    {breakdown.total.removed > 0 ? <Text style={{ color: color.removed }}>{`−${breakdown.total.removed}`}</Text> : null}
                  </>
                ) : session ? (
                  [projectTitle(store.prefs, projectFolder(session)), git?.branch].filter(Boolean).join(" · ")
                ) : (
                  sessionId
                )}
              </Text>
            </View>
            {tab === "review" && reviewMode === "guide" && reviewed.length > 0 && !sessionBusy ? (
              <MotionPressable
                onPress={() => setFilterOpen(true)}
                pressedScale={0.95}
                style={[styles.filterPill, filterOpen && styles.filterPillActive]}
                accessibilityRole="button"
                accessibilityLabel="Filter review file groups"
              >
                <Feather name="sliders" size={11} color={filterOpen ? color.needsYou : color.muted} />
                {pillApprox ? <Text style={[styles.filterPillNum, { color: color.muted }]}>≈</Text> : null}
                {pillAdded > 0 ? <Text style={[styles.filterPillNum, { color: color.added }]}>+{pillAdded}</Text> : null}
                {pillRemoved > 0 ? <Text style={[styles.filterPillNum, { color: color.removed }]}>−{pillRemoved}</Text> : null}
              </MotionPressable>
            ) : null}
          </View>

          {/* The board's segmented control: one outlined track, the chosen
              part filled. */}
          <View style={styles.tabs} accessibilityRole="tablist">
            {TABS.map(({ value, label }) => {
              const reviewNotesCount = sessionReview.notes.length;
              const showGreenDot = value === "review" && reviewNotesCount === 0 && reviewed.length > 0 && !sessionBusy;
              const showNotesBadge = value === "review" && reviewNotesCount > 0;
              return (
                <MotionPressable
                  key={value}
                  onPress={() => setTab(value)}
                  pressedScale={0.97}
                  style={[styles.tab, tab === value && styles.tabActive]}
                  accessibilityRole="tab"
                  accessibilityState={{ selected: tab === value }}
                >
                  <View style={styles.tabInner}>
                    <Text style={[styles.tabText, tab === value && styles.tabTextActive]}>{label}</Text>
                    {showNotesBadge ? (
                      <View style={styles.tabBadge}>
                        <Text style={styles.tabBadgeText}>{reviewNotesCount}</Text>
                      </View>
                    ) : showGreenDot ? (
                      <View style={styles.tabDot} />
                    ) : null}
                  </View>
                </MotionPressable>
              );
            })}
          </View>

          {tab === "files" && crumbs.length > 0 ? (
            // Breadcrumbs scroll rather than wrap: a deep path must not push the
            // listing down the screen.
            <ScrollView
              horizontal
              showsHorizontalScrollIndicator={false}
              style={styles.crumbBar}
              contentContainerStyle={styles.crumbs}
            >
              <MotionPressable
                onPress={() => openCrumb(0)}
                disabled={crumbs.length === 0}
                accessibilityRole="button"
                accessibilityLabel="Workspace root"
              >
                <Feather
                  name="home"
                  size={13}
                  color={crumbs.length === 0 ? color.text : color.workingText}
                />
              </MotionPressable>
              {crumbs.map((crumb, index) => (
                <View key={`${crumb}:${index}`} style={styles.crumbItem}>
                  <Feather name="chevron-right" size={12} color={color.faint} />
                  <MotionPressable
                    onPress={() => openCrumb(index + 1)}
                    disabled={index === crumbs.length - 1}
                    accessibilityRole="button"
                  >
                    <Text
                      style={[
                        styles.crumb,
                        index === crumbs.length - 1 && styles.crumbCurrent,
                      ]}
                      numberOfLines={1}
                    >
                      {crumb}
                    </Text>
                  </MotionPressable>
                </View>
              ))}
            </ScrollView>
          ) : null}

          {/* On the Commits tab the branch sits beside the filter: it says
              whose history this is, and a subtitle already holding a folder
              and a count cut it off. */}
          {showFilter || branch ? (
            <View style={styles.toolRow}>
              {branch ? (
                <MotionPressable
                  onPress={openBranches}
                  style={styles.branch}
                  pressedScale={0.97}
                  accessibilityRole="button"
                  accessibilityState={{ busy: loadingBranches, expanded: branchMenu }}
                  accessibilityLabel={`Showing ${branch}. Choose a branch`}
                >
                  <Feather name="git-branch" size={13} color={color.muted} />
                  <Text
                    style={styles.branchName}
                    numberOfLines={1}
                    ellipsizeMode="middle"
                  >
                    {branch}
                  </Text>
                  {loadingBranches ? (
                    <ActivityIndicator size="small" color={color.faint} style={styles.branchSpinner} />
                  ) : (
                    <Feather name="chevron-down" size={13} color={color.faint} />
                  )}
                </MotionPressable>
              ) : null}
              {showFilter ? (
                <View style={styles.search}>
                  <Feather name="search" size={14} color={color.faint} />
                  <View style={styles.searchField}>
                    {/* The native placeholder rendered in the wrong face — tracked
                        out, as though it had fallen back to the mono font — while
                        every other Text in the app resolved the app font correctly. Drawing
                        it as a Text makes it match the rest by construction. */}
                    {filter.length === 0 ? (
                      <Text
                        style={styles.searchPlaceholder}
                        pointerEvents="none"
                        numberOfLines={1}
                      >
                        {/* Beside the branch there is room for one word, and
                          the tab already says what is being filtered. */}
                      {tab === "history" ? "Filter…" : `Filter ${tab}…`}
                      </Text>
                    ) : null}
                    <TextInput
                      selectionColor={color.needsYou}
                      value={filter}
                      onChangeText={setFilter}
                      style={styles.searchInput}
                      autoCapitalize="none"
                      autoCorrect={false}
                      accessibilityLabel={`Filter ${tab}`}
                    />
                  </View>
                  {filter.length > 0 ? (
                    <MotionPressable
                      onPress={() => setFilter("")}
                      hitSlop={8}
                      accessibilityRole="button"
                      accessibilityLabel="Clear filter"
                    >
                      <Feather name="x-circle" size={15} color={color.faint} />
                    </MotionPressable>
                  ) : null}
                </View>
              ) : null}
            </View>
          ) : null}
        </ContentColumn>
      </View>

      {branchMenu ? (
        <Popover
          visible
          onDismiss={() => setBranchMenu(false)}
          top={headerHeight}
          align="left"
          title={
            checkedOut
              ? `Your Mac stays on ${checkedOut}. Choosing a branch only shows its history.`
              : "Choosing a branch only shows its history. Nothing is checked out."
          }
          items={branchItems}
        />
      ) : null}

      <ScrollView
        contentContainerStyle={{ paddingBottom: (tab === "review" ? footHeight : insets.bottom) + space.xl }}
        keyboardShouldPersistTaps="handled"
        refreshControl={
          <RefreshControl
            refreshing={refreshing}
            tintColor={color.faint}
            onRefresh={() => {
              setRefreshing(true);
              setRefresh((value) => value + 1);
              void readGit();
              setTimeout(() => setRefreshing(false), 600);
            }}
          />
        }
      >
        <ContentColumn style={styles.content}>
          {loading && tab !== "review" && (
            <ActivityIndicator style={styles.center} color={color.muted} />
          )}
          {!!error && <Text style={styles.error}>{error}</Text>}
          {tab === "history" && branchError ? (
            <Text style={styles.error}>{branchError}</Text>
          ) : null}

          {!loading &&
            !error &&
            needle.length > 0 &&
            (tab === "files"
              ? entries.length === 0
              : tab === "review"
                ? changes.length === 0
                : shownCommits.length === 0) && (
              <View style={styles.emptyWrap}>
                <Feather name="search" size={22} color={color.faint} />
                <Text style={styles.empty}>
                  Nothing matches “{filter.trim()}”.
                </Text>
              </View>
            )}
          {!loading && !error && !needle && tab === "files" && total === 0 && (
            <View style={styles.emptyWrap}>
              <Feather name="folder" size={22} color={color.faint} />
              <Text style={styles.empty}>
                {hidden > 0
                  ? `Nothing to show here. ${hiddenLabel} kept private.`
                  : "This folder is empty."}
              </Text>
            </View>
          )}
          {!loading &&
            !error &&
            !needle &&
            tab === "history" &&
            total === 0 && (
              <View style={styles.emptyWrap}>
                <Feather name="git-commit" size={22} color={color.faint} />
                <Text style={styles.empty}>
                  {shownBranch
                    ? `No commits on ${shownBranch.name} touch this folder.`
                    : "Nothing has been committed here yet."}
                </Text>
              </View>
            )}

          {/* One bordered surface with hairline dividers, rather than a card
              per row: a directory is a list, and the per-row chrome was
              costing about half the rows that fit on screen. */}
          {tab === "files" && entries.length > 0 ? (
            <View style={styles.list}>
              {entries.map((entry, index) => (
                <MotionPressable
                  key={entry.name}
                  onPress={() =>
                    entry.directory
                      ? openFolder(entry.name)
                      : openFile(entry.name)
                  }
                  style={[styles.row, index > 0 && styles.rowDivided]}
                  pressedScale={0.995}
                  accessibilityRole="button"
                  accessibilityLabel={`${entry.name}, ${entry.directory ? "folder" : "file"}`}
                >
                  <FileBadge name={entry.name} directory={entry.directory} />
                  <Text
                    style={[
                      styles.rowName,
                      entry.directory && styles.rowFolder,
                    ]}
                    numberOfLines={1}
                  >
                    {entry.name}
                  </Text>
                  {!entry.directory && entry.size !== undefined ? (
                    <Text style={styles.rowMeta}>{formatSize(entry.size)}</Text>
                  ) : null}
                  <Feather name="chevron-right" size={14} color={color.faint} />
                </MotionPressable>
              ))}
            </View>
          ) : null}

          {tab === "review" && !error && (canShowBranch || diffScope === "branch") ? (
            <View style={[styles.tabs, { marginTop: 0, marginBottom: space.md }]} accessibilityRole="tablist">
              <MotionPressable
                onPress={() => setDiffScope("uncommitted")}
                pressedScale={0.97}
                style={[styles.tab, diffScope === "uncommitted" && styles.tabActive]}
                accessibilityRole="tab"
                accessibilityState={{ selected: diffScope === "uncommitted" }}
              >
                <Text style={[styles.tabText, diffScope === "uncommitted" && styles.tabTextActive]}>
                  Uncommitted
                </Text>
              </MotionPressable>
              <MotionPressable
                onPress={() => setDiffScope("branch")}
                pressedScale={0.97}
                style={[styles.tab, diffScope === "branch" && styles.tabActive]}
                accessibilityRole="tab"
                accessibilityState={{ selected: diffScope === "branch" }}
              >
                <Text style={[styles.tabText, diffScope === "branch" && styles.tabTextActive]} numberOfLines={1}>
                  {result?.baseBranch || git?.defaultBranch
                    ? `Branch vs ${result?.baseBranch ?? git?.defaultBranch}`
                    : "Branch"}
                </Text>
              </MotionPressable>
            </View>
          ) : null}

          {tab === "review" && !error ? (
            <GuidedReviewBody
              session={session}
              changes={reviewed}
              loading={loading}
              guide={guide}
              guideLoading={guideLoading}
              brief={diffScope === "uncommitted" ? brief : undefined}
              git={git}
              mode={reviewMode}
              showTests={sessionReview.showTests}
              showGenerated={sessionReview.showGenerated}
              hideFormatting={sessionReview.hideFormatting}
              diffCommentsOnly={sessionReview.diffCommentsOnly}
              notes={sessionReview.notes}
              onModeChange={setReviewMode}
              onToggleCommentsOnly={(next) =>
                setReviewFilters(sessionId, { diffCommentsOnly: next })
              }
              onToggleFormatting={() =>
                setReviewFilters(sessionId, { hideFormatting: !sessionReview.hideFormatting })
              }
              onOpenFilter={() => setFilterOpen(true)}
              onOpenFile={(change, chapter) => openChange(change, chapter)}
              onOpenLink={(chapter, link) => {
                const target = reviewed.find((c) => c.path === link.path) ?? {
                  path: link.path,
                  status: "M",
                };
                openChange(target, chapter, link);
              }}
              onOpenWatchOut={(chapter, watchOut) => {
                const target = reviewed.find((c) => c.path === watchOut.path) ?? {
                  path: watchOut.path,
                  status: "M",
                };
                openChange(target, chapter, {
                  text: watchOut.code ?? "Worth checking",
                  path: watchOut.path,
                  startLine: watchOut.startLine,
                  endLine: watchOut.endLine,
                  highlight: watchOut.code,
                });
              }}
              onRemoveNote={(noteId) => removeReviewNote(sessionId, noteId)}
              onClearNotes={() => clearReviewNotes(sessionId)}
            />
          ) : null}

          {tab === "history" && !loading && shownBranch && checkedOut &&
          shownBranch.name !== checkedOut ? (
            <View style={styles.viewing}>
              <Feather name="eye" size={12} color={color.faint} />
              <Text style={styles.viewingText} numberOfLines={1}>
                Viewing only. Your Mac is still on {checkedOut}.
              </Text>
            </View>
          ) : null}
          {tab === "history" && shownCommits.length > 0 ? (
            <CommitList commits={shownCommits} onOpen={openCommit} />
          ) : null}
          {tab === "history" && !loading && !error && olderCommits ? (
            <MotionPressable
              onPress={loadOlder}
              disabled={loadingOlder}
              style={styles.older}
              accessibilityRole="button"
              accessibilityState={{ busy: loadingOlder }}
              accessibilityLabel="Show older commits"
            >
              {loadingOlder ? (
                <ActivityIndicator size="small" color={color.muted} />
              ) : (
                <Feather name="chevron-down" size={15} color={color.text} />
              )}
              <Text style={styles.olderText}>Show older commits</Text>
            </MotionPressable>
          ) : null}
          {olderError ? <Text style={styles.error}>{olderError}</Text> : null}

          {tab !== "history" && result?.truncated && (
            <Text style={styles.note}>Some entries are omitted.</Text>
          )}
          {/* Say what was withheld. This screen once reported "no changes"
              while twenty files sat behind a filter, and nothing on it could
              have told you otherwise. */}
          {hidden > 0 && total > 0 && (
            <Text style={styles.note}>
              {hiddenLabel} kept private and not shown.
            </Text>
          )}
          {/* A filter can only search what has arrived, and older pages
              have not; say so rather than imply the history has no match. */}
          {tab === "history" && needle.length > 0 && olderCommits && (
            <Text style={styles.note}>
              Filtering the commits loaded so far. Older ones may match too.
            </Text>
          )}
          {!loading && !error && tab === "files" && (
            <Text style={styles.note}>Private files and symlinks are hidden. Files are read only.</Text>
          )}
        </ContentColumn>
      </ScrollView>
      {headerHeight > 0 ? <TopFade top={insets.top + headerHeight} /> : null}
      {tab === "review" && !loading && !error ? (
        <Animated.View
          style={[styles.foot, { paddingBottom: Math.max(insets.bottom, 12) }, footStyle]}
          onLayout={(event) => setFootHeight(event.nativeEvent.layout.height)}
        >
          <GuidedReviewFooter
            session={session}
            git={git}
            changes={diffScope === "uncommitted" ? reviewed : []}
            notesCount={sessionReview.notes.length}
            busy={acting}
            problem={problem}
            onAsk={askForChanges}
            onOpenCommit={() => {
              setProblem("");
              setCommitSheetOpen(true);
            }}
            onSendNotes={sendQueuedNotes}
            onPush={push}
            onCreatePR={createPR}
          />
        </Animated.View>
      ) : null}
      <FilterSheet
        visible={filterOpen}
        breakdown={breakdown}
        showTests={sessionReview.showTests}
        showGenerated={sessionReview.showGenerated}
        hideFormatting={sessionReview.hideFormatting}
        showTotalCounts={sessionReview.showTotalCounts}
        testsPassed={testsPassed}
        scopeLabel={diffScope === "branch" ? "branch" : undefined}
        onToggleTests={() =>
          setReviewFilters(sessionId, { showTests: !sessionReview.showTests })
        }
        onToggleGenerated={() =>
          setReviewFilters(sessionId, { showGenerated: !sessionReview.showGenerated })
        }
        onToggleFormatting={() =>
          setReviewFilters(sessionId, { hideFormatting: !sessionReview.hideFormatting })
        }
        onToggleTotalCounts={() =>
          setReviewFilters(sessionId, { showTotalCounts: !sessionReview.showTotalCounts })
        }
        onClose={() => setFilterOpen(false)}
      />
      <CommitSheet
        visible={commitSheetOpen}
        branch={git?.branch}
        breakdown={breakdown}
        testsPassed={testsPassed}
        initialMessage={message ?? ""}
        busy={acting === "Committing…"}
        problem={problem}
        onCommit={(text) => commitWithMessage(text)}
        onClose={() => setCommitSheetOpen(false)}
      />
    </View>
  );
}

/** Short enough to sit in a row without pushing the filename out. */
function formatSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

const makeSiteStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    header: {
      paddingHorizontal: space.lg,
      paddingTop: space.sm,
      paddingBottom: space.sm,
    },
    topBar: { flexDirection: "row", alignItems: "center", gap: space.sm },
    heading: { flex: 1, minWidth: 0 },
    // The old display-size title cost a fifth of the screen on a browser whose
    // whole job is showing as many rows as possible.
    title: {
      ...heading(c),
      fontSize: size.title,
      letterSpacing: -0.3,
    },
    subtitle: {
      color: c.muted,
      ...font.mono,
      fontSize: scaled(11),
      marginTop: 1,
    },
    iconButton: {
      width: 36,
      height: 36,
      alignItems: "center",
      justifyContent: "center",
      borderRadius: radius.pill,
      backgroundColor: c.surface,
      ...edged(c, 2),
    },

    tabs: { flexDirection: "row", gap: space.xs, marginTop: space.md },
    tab: {
      paddingHorizontal: space.lg,
      paddingVertical: 7,
      borderRadius: radius.pill,
      backgroundColor: c.surface,
      ...edged(c),
    },
    tabActive: { backgroundColor: c.inverse, borderColor: c.inverse },
    tabText: {
      color: c.muted,
      ...font.sansMedium,
      fontSize: size.caption,
    },
    tabTextActive: { color: c.onInverse },

    crumbBar: { marginTop: space.md, flexGrow: 0 },
    crumbs: {
      flexDirection: "row",
      alignItems: "center",
      gap: 3,
      paddingRight: space.lg,
    },
    crumbItem: { flexDirection: "row", alignItems: "center", gap: 3 },
    crumb: { color: c.workingText, ...font.mono, fontSize: scaled(12) },
    crumbCurrent: { color: c.text, ...font.monoMedium },

    toolRow: { flexDirection: "row", gap: space.sm, marginTop: space.md },
    branch: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      flexShrink: 1,
      maxWidth: "62%",
      height: 40,
      paddingHorizontal: space.md,
      borderRadius: radius.md,
      borderWidth: 1,
      borderColor: c.line,
      backgroundColor: c.surface,
    },
    branchSpinner: { transform: [{ scale: 0.7 }], width: 13, height: 13 },
    branchName: {
      flexShrink: 1,
      color: c.textSecondary,
      ...font.monoMedium,
      fontSize: scaled(12),
    },
    search: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      height: 40,
      paddingHorizontal: space.md,
      borderRadius: radius.md,
      backgroundColor: c.fill,
    },
    // The field fills the row and centres its own text. `padding: 0` alone left
    // the placeholder sitting off the row's centre line, and without an explicit
    // lineHeight the two platforms disagreed about where the baseline sits.
    searchField: { flex: 1, height: "100%", justifyContent: "center" },
    searchPlaceholder: {
      position: "absolute",
      left: 0,
      right: 0,
      color: c.faint,
      ...font.sans,
      fontSize: size.caption,
    },
    searchInput: {
      height: "100%",
      color: c.text,
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      paddingVertical: 0,
      paddingHorizontal: 0,
      includeFontPadding: false,
      textAlignVertical: "center",
    },

    content: { paddingHorizontal: space.lg, paddingTop: space.sm },
    list: {
      borderWidth: 1,
      borderColor: c.line,
      borderRadius: radius.lg,
      backgroundColor: c.surface,
      overflow: "hidden",
    },
    row: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      minHeight: 44,
      paddingHorizontal: space.md,
    },
    rowDivided: {
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.line,
    },
    rowName: { flex: 1, color: c.text, ...font.mono, fontSize: scaled(13) },
    rowFolder: { ...font.monoMedium },
    rowMeta: { color: c.faint, ...font.mono, fontSize: scaled(11) },

    viewing: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      paddingHorizontal: space.xxs,
      marginBottom: space.xs,
    },
    viewingText: {
      flexShrink: 1,
      color: c.faint,
      ...font.sans,
      fontSize: scaled(11.5),
    },
    older: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: space.sm,
      minHeight: 44,
      marginTop: space.md,
      borderRadius: radius.pill,
      backgroundColor: c.fill,
    },
    olderText: {
      color: c.text,
      ...font.sansMedium,
      fontSize: size.caption,
    },

    emptyWrap: {
      alignItems: "center",
      gap: space.sm,
      paddingVertical: space.xxl,
    },
    empty: {
      color: c.muted,
      ...font.sans,
      fontSize: size.caption,
      textAlign: "center",
    },
    error: {
      color: c.errorText,
      ...font.sans,
      fontSize: size.body,
      paddingVertical: space.md,
    },
    center: { marginTop: space.xl },
    note: {
      color: c.faint,
      ...font.sans,
      fontSize: scaled(11.5),
      marginTop: space.md,
      lineHeight: scaled(16),
    },
  });

const makeClassicStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.paper },
    header: {
      paddingHorizontal: space.lg,
      paddingTop: space.sm,
      paddingBottom: space.sm,
    },
    topBar: { flexDirection: "row", alignItems: "center", gap: space.sm },
    heading: { flex: 1, minWidth: 0 },
    // The old display-size title cost a fifth of the screen on a browser whose
    // whole job is showing as many rows as possible.
    title: {
      color: c.text,
      ...font.sansBold,
      fontSize: size.title,
      letterSpacing: -0.3,
    },
    subtitle: {
      color: c.muted,
      ...font.mono,
      fontSize: scaled(11),
      marginTop: 1,
    },
    iconButton: {
      width: 36,
      height: 36,
      alignItems: "center",
      justifyContent: "center",
      borderRadius: radius.pill,
      backgroundColor: c.surface,
      borderWidth: 1,
      borderColor: c.line,
    },

    tabs: { flexDirection: "row", gap: space.xs, marginTop: space.md },
    tab: {
      paddingHorizontal: space.lg,
      paddingVertical: 7,
      borderRadius: radius.pill,
      backgroundColor: c.fill,
    },
    tabActive: { backgroundColor: c.inverse },
    tabText: {
      color: c.muted,
      ...font.sansMedium,
      fontSize: size.caption,
    },
    tabTextActive: { color: c.onInverse },

    crumbBar: { marginTop: space.md, flexGrow: 0 },
    crumbs: {
      flexDirection: "row",
      alignItems: "center",
      gap: 3,
      paddingRight: space.lg,
    },
    crumbItem: { flexDirection: "row", alignItems: "center", gap: 3 },
    crumb: { color: c.workingText, ...font.mono, fontSize: scaled(12) },
    crumbCurrent: { color: c.text, ...font.monoMedium },

    toolRow: { flexDirection: "row", gap: space.sm, marginTop: space.md },
    branch: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      flexShrink: 1,
      maxWidth: "62%",
      height: 40,
      paddingHorizontal: space.md,
      borderRadius: radius.md,
      borderWidth: 1,
      borderColor: c.line,
      backgroundColor: c.surface,
    },
    branchSpinner: { transform: [{ scale: 0.7 }], width: 13, height: 13 },
    branchName: {
      flexShrink: 1,
      color: c.textSecondary,
      ...font.monoMedium,
      fontSize: scaled(12),
    },
    search: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: space.sm,
      height: 40,
      paddingHorizontal: space.md,
      borderRadius: radius.md,
      backgroundColor: c.fill,
    },
    // The field fills the row and centres its own text. `padding: 0` alone left
    // the placeholder sitting off the row's centre line, and without an explicit
    // lineHeight the two platforms disagreed about where the baseline sits.
    searchField: { flex: 1, height: "100%", justifyContent: "center" },
    searchPlaceholder: {
      position: "absolute",
      left: 0,
      right: 0,
      color: c.faint,
      ...font.sans,
      fontSize: size.caption,
    },
    searchInput: {
      height: "100%",
      color: c.text,
      ...font.sans,
      fontSize: size.caption,
      lineHeight: scaled(18),
      paddingVertical: 0,
      paddingHorizontal: 0,
      includeFontPadding: false,
      textAlignVertical: "center",
    },

    content: { paddingHorizontal: space.lg, paddingTop: space.sm },
    list: {
      borderWidth: 1,
      borderColor: c.line,
      borderRadius: radius.lg,
      backgroundColor: c.surface,
      overflow: "hidden",
    },
    row: {
      flexDirection: "row",
      alignItems: "center",
      gap: space.md,
      minHeight: 44,
      paddingHorizontal: space.md,
    },
    rowDivided: {
      borderTopWidth: StyleSheet.hairlineWidth,
      borderTopColor: c.line,
    },
    rowName: { flex: 1, color: c.text, ...font.mono, fontSize: scaled(13) },
    rowFolder: { ...font.monoMedium },
    rowMeta: { color: c.faint, ...font.mono, fontSize: scaled(11) },

    viewing: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      paddingHorizontal: space.xxs,
      marginBottom: space.xs,
    },
    viewingText: {
      flexShrink: 1,
      color: c.faint,
      ...font.sans,
      fontSize: scaled(11.5),
    },
    older: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "center",
      gap: space.sm,
      minHeight: 44,
      marginTop: space.md,
      borderRadius: radius.pill,
      backgroundColor: c.fill,
    },
    olderText: {
      color: c.text,
      ...font.sansMedium,
      fontSize: size.caption,
    },

    emptyWrap: {
      alignItems: "center",
      gap: space.sm,
      paddingVertical: space.xxl,
    },
    empty: {
      color: c.muted,
      ...font.sans,
      fontSize: size.caption,
      textAlign: "center",
    },
    error: {
      color: c.errorText,
      ...font.sans,
      fontSize: size.body,
      paddingVertical: space.md,
    },
    center: { marginTop: space.xl },
    note: {
      color: c.faint,
      ...font.sans,
      fontSize: scaled(11.5),
      marginTop: space.md,
      lineHeight: scaled(16),
    },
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

/** The 2026-12 redesign over both looks, as the board draws Review: a
 *  glass back button and the task, a segmented control, outlined cards. */
const makeRedesignStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    header: { paddingHorizontal: 14, paddingTop: 6, paddingBottom: 6 },
    topBar: { flexDirection: "row", alignItems: "center", gap: 10 },
    heading: { flex: 1, minWidth: 0, gap: 2 },
    title: { ...font.sansBold, fontSize: scaled(15.5), letterSpacing: -0.2, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(12.5), color: c.quiet },
    tabs: {
      flexDirection: "row",
      marginTop: 12,
      padding: 4,
      borderRadius: 22,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    tab: { flex: 1, height: 36, borderRadius: 18, alignItems: "center", justifyContent: "center" },
    tabInner: { flexDirection: "row", alignItems: "center", gap: 6 },
    tabDot: { width: 6, height: 6, borderRadius: 3, backgroundColor: c.ok },
    tabBadge: {
      minWidth: 18,
      height: 18,
      borderRadius: 9,
      paddingHorizontal: 5,
      backgroundColor: c.flood,
      alignItems: "center",
      justifyContent: "center",
    },
    tabBadgeText: { ...font.sansBold, fontSize: scaled(11), color: "#FFFFFF" },
    filterPill: {
      flexDirection: "row",
      alignItems: "center",
      gap: 5,
      height: 32,
      paddingHorizontal: 11,
      borderRadius: 16,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    filterPillActive: {
      borderColor: c.needsYou,
      backgroundColor: c.needsYouWash,
    },
    filterPillNum: { ...font.monoMedium, fontSize: scaled(12) },
    tabActive: { backgroundColor: c.tile },
    tabText: { ...font.sansMedium, fontSize: scaled(14), color: c.quiet },
    tabTextActive: { ...font.sansBold, color: c.text },
    crumbBar: { marginTop: 12, flexGrow: 0 },
    crumb: { color: c.quiet, ...font.mono, fontSize: scaled(12.5) },
    crumbCurrent: { color: c.text, ...font.monoMedium },
    toolRow: { flexDirection: "row", gap: 8, marginTop: 12 },
    branch: {
      flexDirection: "row",
      alignItems: "center",
      gap: 6,
      flexShrink: 1,
      maxWidth: "62%",
      height: 40,
      paddingHorizontal: 12,
      borderRadius: 20,
      borderWidth: 1,
      borderColor: c.outline,
    },
    search: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      gap: 8,
      height: 40,
      paddingHorizontal: 12,
      borderRadius: 20,
      borderWidth: 1,
      borderColor: c.cardEdge,
      backgroundColor: c.card,
    },
    content: { paddingHorizontal: 16, paddingTop: 4 },
    list: { borderWidth: 1, borderColor: c.cardEdge, borderRadius: 20, backgroundColor: c.card, overflow: "hidden" },
    row: { flexDirection: "row", alignItems: "center", gap: 12, minHeight: 48, paddingHorizontal: 14 },
    rowDivided: { borderTopWidth: 1, borderTopColor: c.divider },
    rowName: { flex: 1, color: c.text, ...font.sans, fontSize: scaled(14.5) },
    rowFolder: { ...font.sansBold },
    rowMeta: { color: c.quiet, ...font.mono, fontSize: scaled(11.5) },
    note: { ...font.sans, fontSize: scaled(12.5), color: c.quiet, marginTop: 12, paddingHorizontal: 4 },
    error: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.errorText, paddingHorizontal: 4, paddingTop: 20 },
    foot: { position: "absolute", left: 0, right: 0, bottom: 0, paddingHorizontal: 16, paddingTop: 12, backgroundColor: c.page },
  });

