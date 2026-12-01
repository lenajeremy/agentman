/**
 * A folder chosen in the folder picker for New task, handed back to it as
 * it comes into view again: the picker is a screen of its own, and going
 * back to a sheet already open needs nothing pushed.
 */
let picked: { host: string; path: string } | null = null;

export function pickFolder(host: string, path: string): void {
  picked = { host, path };
}

/** The folder chosen since last asked, once. */
export function takePickedFolder(): { host: string; path: string } | null {
  const folder = picked;
  picked = null;
  return folder;
}
