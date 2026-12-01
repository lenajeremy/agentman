import Feather from "@expo/vector-icons/Feather";
import { useLocalSearchParams, useRouter } from "expo-router";
import { useEffect, useRef, useState } from "react";
import { Image, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { Loader } from "../components/Loader";
import { GlassButton } from "../components/home/Glass";
import { keepProjectPicture } from "../components/home/ProjectTile";
import { CardList, Row, SectionHeading } from "../components/home/Rows";
import { TopFade } from "../components/home/TopFade";
import { useStyles, useTheme } from "../lib/appearance";
import { draftNamespace } from "../lib/draft-policy";
import { hostName, useFleet } from "../lib/fleet";
import { fitProjectPicture } from "../lib/imagesource";
import { font, type Palette, scaled } from "../lib/theme";

/** Previews already had, by Mac and path, for coming back to a folder. */
const previews = new Map<string, string>();

/** A folder under the Mac user's home as the Mac's browsing takes it:
 *  relative to home. Null for one elsewhere. */
function underHome(folder: string): string | null {
  const match = /^\/Users\/[^/]+(?:\/(.*))?$/.exec(folder.replace(/\/+$/, ""));
  return match ? (match[1] ?? "") : null;
}

const join = (folder: string, name: string) => (folder ? `${folder}/${name}` : name);

/**
 * Choosing a project's picture from the Mac's own files, as the Mac's
 * Choose Picture… does: the project's folder first, its pictures previewed
 * and its folders to go into, and up to home. The one tapped becomes the
 * project's picture on the Mac and every phone.
 */
export default function ProjectPicture() {
  const styles = useStyles(makeStyles);
  const { color } = useTheme();
  const insets = useSafeAreaInsets();
  const router = useRouter();
  const fleet = useFleet();
  const { device, project, name } = useLocalSearchParams<{ device?: string; project?: string; name?: string }>();
  const index = Math.max(0, fleet.hosts.findIndex((host) => host.id === (device || fleet.active)));
  const host = fleet.hosts[index];
  const store = host?.store;
  const storeRef = useRef(store);
  storeRef.current = store;
  const online = store?.daemonOnline === true;

  const start = project ? underHome(project) : null;
  const [path, setPath] = useState(start ?? "");
  const [listing, setListing] = useState<{ path: string; folders: string[]; pictures: string[] } | null>(null);
  const [loading, setLoading] = useState(false);
  const [problem, setProblem] = useState("");
  const [outdated, setOutdated] = useState(false);
  const [choosing, setChoosing] = useState<string | null>(null);
  const [shown, setShown] = useState<Record<string, string>>({});

  // The folder, with its pictures.
  useEffect(() => {
    if (!online) return;
    let live = true;
    setLoading(true);
    setProblem("");
    storeRef.current
      ?.ask({ type: "list_directories", path, withPictures: true })
      .then((event) => {
        if (!live) return;
        // A Mac too old to list pictures leaves them out altogether.
        if (event.pictures === undefined) setOutdated(true);
        setListing({ path, folders: event.directories ?? [], pictures: event.pictures ?? [] });
      })
      .catch((error: Error) => {
        if (!live) return;
        // The project's own folder may be one the phone can't browse (a
        // hidden one): home instead.
        if (path !== "" && path === start && listing === null) {
          setPath("");
          return;
        }
        setProblem(error.message);
      })
      .finally(() => {
        if (live) setLoading(false);
      });
    return () => {
      live = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [path, online]);

  // Each picture's preview, a few at a time, as the folder opens.
  const deviceKey = store?.credentials ? draftNamespace(store.credentials) : "";
  useEffect(() => {
    if (!listing || !online) return;
    let live = true;
    const queue = listing.pictures.slice(0, 80).map((file) => join(listing.path, file));
    const work = async () => {
      while (live && queue.length > 0) {
        const full = queue.shift()!;
        const key = `${deviceKey}\u0000${full}`;
        let uri = previews.get(key);
        if (!uri) {
          try {
            const event = await storeRef.current?.ask({ type: "read_picture", path: full, size: 96 }, 30_000);
            if (event?.picture) {
              uri = `data:image/${event.picture.type};base64,${event.picture.data}`;
              previews.set(key, uri);
            }
          } catch {
            // Left as a mark: it can still be chosen.
          }
        }
        if (live && uri) setShown((current) => ({ ...current, [full]: uri }));
      }
    };
    void Promise.all([work(), work(), work()]);
    return () => {
      live = false;
    };
  }, [listing, online, deviceKey]);

  if (!host || !store || !project) return null;

  const choose = async (file: string) => {
    const full = join(path, file);
    setChoosing(full);
    setProblem("");
    try {
      const event = await store.ask({ type: "read_picture", path: full, size: 256 }, 30_000);
      if (!event.picture) throw new Error("The Mac sent no picture.");
      const fitted = await fitProjectPicture(event.picture);
      const next = await store.changePrefs({ project, picture: { data: fitted.data, type: fitted.type } });
      const kept = next.projects?.[project]?.picture;
      if (kept) keepProjectPicture(store, project, kept, fitted.uri);
      router.back();
    } catch (error) {
      setProblem(error instanceof Error ? error.message : "That picture couldn't be used.");
    } finally {
      setChoosing(null);
    }
  };

  const parts = path.split("/").filter(Boolean);
  const here = parts[parts.length - 1] ?? "Home";
  const up = parts.length > 1 ? parts[parts.length - 2] : "Home";
  const current = listing?.path === path ? listing : null;

  return (
    <View style={[styles.page, { paddingTop: insets.top }]}>
      <View style={styles.bar}>
        <GlassButton icon="chevron-left" iconSize={22} label="Back" onPress={() => router.back()} />
      </View>
      <ScrollView contentContainerStyle={{ paddingBottom: insets.bottom + 32 }}>
        <View style={styles.head}>
          <Text style={styles.title} accessibilityRole="header">Choose Picture</Text>
          <Text style={styles.subtitle}>
            A picture from {fleet.hosts.length > 1 ? hostName(host, index) : "your Mac"} for {name || "this project"}.
          </Text>
        </View>
        <View style={styles.feed}>
          {!online ? (
            <Text style={styles.note}>
              {fleet.hosts.length > 1 ? `${hostName(host, index)} is offline.` : "Your Mac is offline."} Its files show here
              when it's back.
            </Text>
          ) : outdated ? (
            <Text style={styles.note}>Update Agentman on your Mac to choose a picture from its files.</Text>
          ) : (
            <>
              {problem ? <Text style={styles.error}>{problem}</Text> : null}
              {current && current.pictures.length > 0 ? (
                <>
                  <SectionHeading
                    title="Pictures"
                    count={current.pictures.length}
                    first
                    trailing={
                      <Text style={styles.where} numberOfLines={1} ellipsizeMode="head">
                        {path ? `~/${path}` : "~"}
                      </Text>
                    }
                  />
                  <CardList>
                    {current.pictures.map((file) => {
                      const full = join(path, file);
                      const preview = shown[full];
                      return (
                        <Row
                          key={file}
                          tile={
                            preview ? (
                              <Image source={{ uri: preview }} style={styles.preview} accessibilityIgnoresInvertColors />
                            ) : (
                              <View style={styles.tile}>
                                <Feather name="image" size={16} color={color.quiet} />
                              </View>
                            )
                          }
                          title={file}
                          trailing={choosing === full ? <Loader size={11} /> : undefined}
                          onPress={() => {
                            if (!choosing) void choose(file);
                          }}
                          label={`Use ${file}`}
                          dimmed={choosing !== null && choosing !== full}
                        />
                      );
                    })}
                  </CardList>
                </>
              ) : null}

              <SectionHeading
                title="Folders"
                first={!(current && current.pictures.length > 0)}
                trailing={
                  current && current.pictures.length > 0 ? undefined : (
                    <Text style={styles.where} numberOfLines={1} ellipsizeMode="head">
                      {path ? `~/${path}` : "~"}
                    </Text>
                  )
                }
              />
              <CardList>
                {path ? (
                  <Row
                    tile={
                      <View style={styles.tile}>
                        <Feather name="corner-left-up" size={16} color={color.quiet} />
                      </View>
                    }
                    title={`Up to ${up}`}
                    onPress={() => {
                      if (!choosing) setPath(parts.slice(0, -1).join("/"));
                    }}
                    label={`Up to ${up}`}
                    dimmed
                  />
                ) : null}
                {current?.folders.map((folder) => (
                  <Row
                    key={folder}
                    tile={
                      <View style={styles.tile}>
                        <Feather name="folder" size={16} color={color.subtle} />
                      </View>
                    }
                    title={folder}
                    trailing={<Feather name="chevron-right" size={18} color={color.quiet} />}
                    onPress={() => {
                      if (!choosing) setPath(join(path, folder));
                    }}
                    label={`${folder}. Go in`}
                  />
                ))}
                {loading && !current ? (
                  <View style={styles.loading}>
                    <Loader size={11} />
                    <Text style={styles.loadingText}>Reading the folder…</Text>
                  </View>
                ) : null}
                {current && current.folders.length === 0 && current.pictures.length === 0 ? (
                  <Text style={styles.empty}>No folders in here.</Text>
                ) : null}
              </CardList>
              {current && current.pictures.length === 0 ? (
                <Text style={styles.hint}>
                  {path
                    ? `No pictures in ${here}. A project's logo is often in its public, assets or images folder.`
                    : "Go into a project's folder to find its logo."}
                </Text>
              ) : null}
            </>
          )}
        </View>
      </ScrollView>
      <TopFade top={insets.top + BAR} />
    </View>
  );
}

/** The back button's bar: its padding and the button. */
const BAR = 6 + 44 + 4;

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    page: { flex: 1, backgroundColor: c.page },
    bar: { paddingHorizontal: 16, paddingTop: 6, paddingBottom: 4, flexDirection: "row" },
    head: { paddingHorizontal: 20, paddingTop: 10, gap: 4 },
    title: { ...font.sansBold, fontSize: scaled(28), letterSpacing: -0.6, color: c.text },
    subtitle: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet },
    feed: { paddingHorizontal: 16 },
    tile: { width: 36, height: 36, borderRadius: 11, backgroundColor: c.tile, alignItems: "center", justifyContent: "center" },
    preview: { width: 36, height: 36, borderRadius: 9, backgroundColor: c.tile },
    where: { ...font.mono, fontSize: scaled(12.5), color: c.quiet, flexShrink: 1, maxWidth: "55%" },
    loading: { flexDirection: "row", alignItems: "center", gap: 9, padding: 16 },
    loadingText: { ...font.sans, fontSize: scaled(14), color: c.quiet },
    empty: { ...font.sans, fontSize: scaled(14), color: c.quiet, padding: 16 },
    error: { ...font.sans, fontSize: scaled(13.5), lineHeight: scaled(19), color: c.errorText, paddingHorizontal: 4, paddingTop: 16 },
    hint: { ...font.sans, fontSize: scaled(12.5), lineHeight: scaled(18), color: c.quiet, paddingHorizontal: 4, paddingTop: 10 },
    note: { ...font.sans, fontSize: scaled(14), lineHeight: scaled(20), color: c.quiet, paddingHorizontal: 4, paddingTop: 24 },
  });
