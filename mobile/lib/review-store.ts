import { useSyncExternalStore } from "react";

import type { ReviewGuide } from "./protocol";
import type { QueuedReviewNote } from "./review-guide";

interface SessionReviewState {
  notes: QueuedReviewNote[];
  showTests: boolean;
  showGenerated: boolean;
  hideFormatting: boolean;
  showTotalCounts: boolean;
  diffCommentsOnly: boolean;
  guide?: { signature: string; guide: ReviewGuide };
}

const EMPTY_STATE: SessionReviewState = {
  notes: [],
  showTests: false,
  showGenerated: false,
  hideFormatting: true,
  showTotalCounts: false,
  diffCommentsOnly: false,
};

let storeState: Record<string, SessionReviewState> = {};
const listeners = new Set<() => void>();

function emit() {
  storeState = { ...storeState };
  for (const listener of listeners) listener();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

function read(sessionId: string): SessionReviewState {
  return storeState[sessionId] ?? EMPTY_STATE;
}

function update(sessionId: string, mutate: (prev: SessionReviewState) => SessionReviewState) {
  storeState[sessionId] = mutate(read(sessionId));
  emit();
}

export function addReviewNote(
  sessionId: string,
  note: Omit<QueuedReviewNote, "id">,
): void {
  const trimmed = note.text.trim();
  if (!trimmed) return;
  const id = `note-${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
  update(sessionId, (prev) => ({
    ...prev,
    notes: [...prev.notes, { ...note, id, text: trimmed }],
  }));
}

export function removeReviewNote(sessionId: string, noteId: string): void {
  update(sessionId, (prev) => ({
    ...prev,
    notes: prev.notes.filter((n) => n.id !== noteId),
  }));
}

export function clearReviewNotes(sessionId: string): void {
  update(sessionId, (prev) => ({ ...prev, notes: [] }));
}

export function setReviewFilters(
  sessionId: string,
  patch: {
    showTests?: boolean;
    showGenerated?: boolean;
    hideFormatting?: boolean;
    showTotalCounts?: boolean;
    diffCommentsOnly?: boolean;
  },
): void {
  update(sessionId, (prev) => ({
    ...prev,
    showTests: patch.showTests ?? prev.showTests,
    showGenerated: patch.showGenerated ?? prev.showGenerated,
    hideFormatting: patch.hideFormatting ?? prev.hideFormatting,
    showTotalCounts: patch.showTotalCounts ?? prev.showTotalCounts,
    diffCommentsOnly: patch.diffCommentsOnly ?? prev.diffCommentsOnly,
  }));
}

export function setCachedReviewGuide(
  sessionId: string,
  signature: string,
  guide: ReviewGuide,
): void {
  update(sessionId, (prev) => ({
    ...prev,
    guide: { signature, guide },
  }));
}

export function clearCachedReviewGuide(sessionId: string): void {
  update(sessionId, (prev) => ({ ...prev, guide: undefined }));
}

/** Reactive per-session Guided Review state shared between Review overview and File diff drill-in. */
export function useSessionReview(sessionId: string): SessionReviewState {
  const all = useSyncExternalStore(subscribe, () => storeState);
  return all[sessionId] ?? EMPTY_STATE;
}
