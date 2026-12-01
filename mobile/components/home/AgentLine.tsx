import { Text } from "react-native";

import { useTheme } from "../../lib/appearance";
import { askShort } from "../../lib/ask-words";
import { outOfUsageLabel } from "../../lib/out-of-usage";
import type { Session } from "../../lib/protocol";
import { needsAnswer, when } from "../../lib/today";
import type { ChangeTotals } from "./changeTotals";

/**
 * The line under an agent's name in Projects, as the board words it: how
 * it stands, in the needs-you colour when it needs you ("Needs you · wants
 * to run a command"); working, what it is doing now ("Running the tests ·
 * 4m"); ready to review, what it changed ("Ready to review · +64 −2").
 */
export function AgentLine({
  session,
  news,
  doing,
  totals,
}: {
  session: Session;
  news: boolean;
  /** What it is doing now, as its Mac's Agentman says it. */
  doing?: string;
  /** What it changed, when known. */
  totals?: ChangeTotals;
}) {
  const { color } = useTheme();
  if (needsAnswer(session)) {
    return <Text style={{ color: color.needsYouText }}>Needs you · {askShort(session.question)}</Text>;
  }
  const ago = when(session.lastActivityAt);
  const since = ago === "now" ? "" : ` · ${ago}`;
  if (session.state === "busy") return <Text>{doing?.trim() || "Working"}{since}</Text>;
  if (session.limit) return <Text style={{ color: color.errorText }}>{outOfUsageLabel(session.limit)}</Text>;
  if (session.state === "ended") return <Text>Ended · {ago}</Text>;
  if (news) {
    if (totals && (totals.added > 0 || totals.removed > 0)) {
      return (
        <Text>
          Ready to review ·
          {totals.added > 0 ? <Text style={{ color: color.added }}>{` +${totals.added}`}</Text> : null}
          {totals.removed > 0 ? <Text style={{ color: color.removed }}>{` −${totals.removed}`}</Text> : null}
        </Text>
      );
    }
    return <Text>Ready to review · {ago}</Text>;
  }
  return <Text>{ago === "now" || /^\d/.test(ago) ? `Idle · ${ago}` : ago}</Text>;
}
