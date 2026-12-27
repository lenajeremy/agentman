// Where a file is, for reading. Apart from the editor, so tests can run it.

/** A path as it is in a folder; whole when it is somewhere else. */
export function inFolder(path: string, folder: string): string {
  const root = folder.replace(/\/+$/, '')
  if (!root) return path
  if (path === root) return ''
  return path.startsWith(root + '/') ? path.slice(root.length + 1) : path
}
