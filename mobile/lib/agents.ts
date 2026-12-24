/** The agents the Mac can start from the phone: for a new task, and to carry
 *  a thread on with another agent. */
export type LaunchKind = "claude" | "codex" | "cursor-cli" | "opencode" | "kiro" | "antigravity" | "muse";

export const launchAgents: { kind: LaunchKind; label: string }[] = [
  { kind: "claude", label: "Claude Code" },
  { kind: "codex", label: "Codex" },
  { kind: "cursor-cli", label: "Cursor CLI" },
  { kind: "opencode", label: "OpenCode" },
  { kind: "kiro", label: "Kiro CLI" },
  { kind: "antigravity", label: "Antigravity" },
  { kind: "muse", label: "Muse" },
];

/** The agents a thread can move to: every one but its own. Cursor's two
 *  names are one agent. */
export function switchTargets(current: string): { kind: LaunchKind; label: string }[] {
  const own = current === "cursor" ? "cursor-cli" : current;
  return launchAgents.filter((agent) => agent.kind !== own);
}

/** A refused switch, in words worth reading on a phone. */
export function switchAgentError(error: string, agent: string): string {
  const reason = error.replace(/^daemon: /, "");
  if (reason.includes("unsupported request")) {
    return `Update Agentman on your Mac to carry threads on with another agent from here.`;
  }
  if (reason.includes("is not installed")) return `${agent} isn't installed on your Mac.`;
  if (reason.startsWith("Not connected")) return reason;
  return `Couldn't move this thread to ${agent}: ${reason.charAt(0).toLowerCase()}${reason.slice(1)}`;
}

/** A side chat the Mac couldn't start, in words worth reading on a phone. */
export function sideChatError(error: string): string {
  const reason = error.replace(/^daemon: /, "");
  if (reason.includes("unsupported request")) {
    return "Update Agentman on your Mac to start side chats from here.";
  }
  if (reason.startsWith("Not connected")) return reason;
  return `Couldn't start a side chat: ${reason.charAt(0).toLowerCase()}${reason.slice(1)}`;
}

/** Pictures sent with a switch or a side chat to a Mac from before those took
 *  any: it starts the thread without them, and doesn't say. */
export function picturesStayedBehind(sent: number, event: { uploads?: number }): string | null {
  if (sent === 0 || event.uploads) return null;
  return `Your Mac has an older Agentman, so ${sent === 1 ? "the picture wasn't" : "the pictures weren't"} sent with your message. Update it, or attach ${sent === 1 ? "it" : "them"} again in this thread.`;
}

/** A fork the Mac couldn't start, in words worth reading on a phone. */
export function forkError(error: string): string {
  const reason = error.replace(/^daemon: /, "");
  if (reason.includes("unsupported request")) return "Update Agentman on your Mac to fork threads from here.";
  if (reason.startsWith("Not connected")) return reason;
  return `Couldn't fork this thread: ${reason.charAt(0).toLowerCase()}${reason.slice(1)}`;
}
