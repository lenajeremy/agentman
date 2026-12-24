/** Whether this phone shows Agentman's notifications: "undetermined" while
 *  the system still has a question to ask, after which only Settings changes
 *  it. */
export type NotifyPermission = "granted" | "denied" | "undetermined";

/** What the system's answer means. Android reports "denied" before it has
 *  asked anything, and says apart that it still can; iOS never can again once
 *  someone has said no. */
export function notifyState(permission: { granted: boolean; status: string; canAskAgain?: boolean }, provisional = false): NotifyPermission {
  // Provisional (quiet) delivery counts as on.
  if (permission.granted || provisional) return "granted";
  return permission.status === "undetermined" || permission.canAskAgain ? "undetermined" : "denied";
}
