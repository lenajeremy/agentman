import { useEffect, useState } from "react";
import { Text, View } from "react-native";

import type { Session } from "../../lib/protocol";
import { FolderPicture, useFolderIcon } from "../FolderBadge";

import { useTheme } from "../../lib/appearance";
import { draftNamespace } from "../../lib/draft-policy";
import { folderIconNow, keepFolderIcon, loadFolderIcon } from "../../lib/folder-icons";
import type { Store } from "../../lib/store";
import { font } from "../../lib/theme";
import { COLOUR_COUNT } from "../../lib/today";

/** The Mac's project colours (Sidebar.swift's ProjectTile), light and dark. */
const COLOURS: { light: string; dark: string }[] = [
  { light: "#FF6A2B", dark: "#FF7D45" },
  { light: "#3268F5", dark: "#5B86FF" },
  { light: "#12A66A", dark: "#2BC784" },
  { light: "#7C5CFF", dark: "#9A80FF" },
  { light: "#E0457B", dark: "#F06A96" },
  { light: "#0E9AA7", dark: "#2CB9C5" },
  { light: "#C98A0B", dark: "#E0A52E" },
];

/** A project's tile: its first letter on a colour of its own, the same as
 *  on the Mac. */
export function ProjectTile({ name, colour, size = 22 }: { name: string; colour: number; size?: number }) {
  const { scheme } = useTheme();
  const fill = COLOURS[colour % COLOUR_COUNT][scheme === "dark" ? "dark" : "light"];
  return (
    <View
      style={{
        width: size,
        height: size,
        borderRadius: Math.round(size * 0.28),
        backgroundColor: fill,
        alignItems: "center",
        justifyContent: "center",
      }}
      accessible={false}
    >
      <Text style={{ ...font.sansBold, fontSize: Math.round(size * 0.6), color: "#FFFFFF", marginTop: -1 }}>
        {name.slice(0, 1).toLowerCase()}
      </Text>
    </View>
  );
}

/**
 * A project's tile as the Mac draws it: the picture the user gave it, else
 * its folder's own logo (its favicon, logo.png or icon.png) when the Mac
 * found one, else its letter on its colour. `session` is one of its agents,
 * through which the logo is read; `store` and `project` find its picture.
 */
export function ProjectMark({ name, colour, size = 22, session, store, project }: {
  name: string;
  colour: number;
  size?: number;
  session?: Session;
  store?: Store;
  project?: string;
}) {
  const picture = useProjectPicture(store, project);
  const logo = useFolderIcon(session?.id ?? "", session?.cwd ?? "", session?.folderIcon);
  // Rounded as the Mac's tile is, and as the letter's is.
  if (picture) return <FolderPicture uri={picture} size={size} corner={0.28} />;
  if (logo) return <FolderPicture uri={logo} size={size} corner={0.28} />;
  return <ProjectTile name={name} colour={colour} size={size} />;
}

function pictureKey(store: Store, project: string, picture: string): string | null {
  if (!store.credentials) return null;
  return `agentman.projectPicture.v2:${draftNamespace(store.credentials)}:${project}\u0000${picture}`;
}

/** A picture just chosen on this phone, kept as the one the Mac now has. */
export function keepProjectPicture(store: Store, project: string, picture: string, uri: string): void {
  const key = pictureKey(store, project, picture);
  if (key) keepFolderIcon(key, uri);
}

/**
 * The picture the user gave a project, from its Mac: fetched the first time
 * it shows and kept on the phone, as folder logos are. A new picture has a
 * new name, so it is fetched in turn. Null while there is none, or while
 * the Mac can't be reached.
 */
export function useProjectPicture(store: Store | undefined, project: string | undefined): string | null {
  const picture = project ? store?.prefs?.projects?.[project]?.picture : undefined;
  const key = store && picture && project ? pictureKey(store, project, picture) : null;
  const [uri, setUri] = useState(() => (key ? folderIconNow(key) : null));
  const online = store?.daemonOnline === true;
  useEffect(() => {
    if (!key || !project || !store) {
      setUri(null);
      return;
    }
    setUri(folderIconNow(key));
    let live = true;
    void loadFolderIcon(key, async () => {
      const sent = await store.projectPicture(project);
      return { image: sent.data, mime: `image/${sent.type}` };
    }).then((loaded) => {
      if (live) setUri(loaded);
    });
    return () => {
      live = false;
    };
    // Asked again when the Mac comes back, if it couldn't be had before.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key, online]);
  return uri;
}
