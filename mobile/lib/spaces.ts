import type { Prefs } from "./protocol";

/**
 * Spaces on the phone: Work, Personal and the like, kept by each Mac. With
 * several Macs, a space is known by its name: Work on one and Work on
 * another are one space here.
 */
export interface SpaceChoice {
  name: string;
  icon?: string;
  /** Each Mac's own id for it, by Mac. */
  ids: Record<string, string>;
}

/** A Mac's prefs, by the Mac's id. */
export interface MacPrefs {
  id: string;
  prefs: Prefs | null | undefined;
}

/** Whether two names are one space's. */
export function sameSpace(a: string, b: string): boolean {
  return a.toLocaleLowerCase() === b.toLocaleLowerCase();
}
const same = sameSpace;

/** Every Mac's spaces, one each by name, in the order the Macs have them. */
export function spaceChoices(macs: MacPrefs[]): SpaceChoice[] {
  const choices: SpaceChoice[] = [];
  for (const mac of macs) {
    for (const space of mac.prefs?.spaces ?? []) {
      let choice = choices.find(({ name }) => same(name, space.name));
      if (!choice) {
        choice = { name: space.name, icon: space.icon, ids: {} };
        choices.push(choice);
      }
      choice.ids[mac.id] ??= space.id;
      choice.icon ??= space.icon;
    }
  }
  return choices;
}

/** The space the user is in, by name: the one the active Mac is in, or
 *  else the first Mac in one. A space goes to every Mac that has one so
 *  called, and the others show every space, so any Mac in a space is in
 *  the user's. "" is every space. */
export function currentSpace(macs: MacPrefs[], active?: string | null): string {
  const ordered = [...macs.filter(({ id }) => id === active), ...macs.filter(({ id }) => id !== active)];
  for (const { prefs } of ordered) {
    const name = prefs?.spaces?.find(({ id }) => id === prefs.space)?.name;
    if (name) return name;
  }
  return "";
}

/** The name of the space a project is in on its Mac; "" for none. */
export function spaceOf(prefs: Prefs | null | undefined, project: string): string {
  const id = prefs?.projects?.[project]?.space;
  return (id && prefs?.spaces?.find((space) => space.id === id)?.name) || "";
}

/** Whether a project shows in the space named `current` ("" is every
 *  space, where every project shows). */
export function inSpace(prefs: Prefs | null | undefined, project: string, current: string): boolean {
  return !current || same(spaceOf(prefs, project), current);
}

/** Whether an agent in project keeps quiet, as its Mac's service decides
 *  for the notifications it sends: the user is in a space the project
 *  isn't in, and hasn't asked to hear from every space. */
export function quietIn(prefs: Prefs | null | undefined, project: string): boolean {
  if (!prefs?.space || prefs.notifyAllSpaces) return false;
  return prefs.projects?.[project]?.space !== prefs.space;
}

/** What each Mac is told to go into for the space named `name`: its own
 *  id for it, or every space on a Mac without one so called. */
export function entering(choices: SpaceChoice[], macs: string[], name: string): Record<string, string> {
  const choice = name ? choices.find((space) => same(space.name, name)) : undefined;
  return Object.fromEntries(macs.map((mac) => [mac, choice?.ids[mac] ?? ""]));
}

/** A space as a menu says it: its emoji, then its name. */
export function spaceLabel(space: { name: string; icon?: string }): string {
  return space.icon ? `${space.icon}  ${space.name}` : space.name;
}
