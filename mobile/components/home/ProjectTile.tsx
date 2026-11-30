import { Text, View } from "react-native";

import type { Session } from "../../lib/protocol";
import { FolderPicture, useFolderIcon } from "../FolderBadge";

import { useTheme } from "../../lib/appearance";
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
 * A project's tile as the Mac draws it: its folder's own logo (its favicon,
 * logo.png or icon.png) when the Mac found one, else its letter on its
 * colour. `session` is one of its agents, through which the logo is read.
 */
export function ProjectMark({ name, colour, size = 22, session }: {
  name: string;
  colour: number;
  size?: number;
  session?: Session;
}) {
  const logo = useFolderIcon(session?.id ?? "", session?.cwd ?? "", session?.folderIcon);
  if (logo) return <FolderPicture uri={logo} size={size} />;
  return <ProjectTile name={name} colour={colour} size={size} />;
}
