import { Text } from "react-native";

import { useTheme } from "../../lib/appearance";
import { outOfUsageLabel } from "../../lib/out-of-usage";
import type { Session } from "../../lib/protocol";
import { needsAnswer, when } from "../../lib/today";

/** What an agent is asking for, in a few words. */
export function askWords(session: Session): string {
  if (!session.question) return "waiting on you";
  return session.question.closable ? "asks a question" : "wants your OK";
}

/**
 * The line under an agent's name in Projects: how it stands, in the
 * needs-you colour when it needs you, and how long ago.
 */
export function AgentLine({ session, news }: { session: Session; news: boolean }) {
  const { color } = useTheme();
  if (needsAnswer(session)) {
    return <Text style={{ color: color.needsYouText }}>Needs you · {askWords(session)}</Text>;
  }
  const ago = when(session.lastActivityAt);
  if (session.state === "busy") return <Text>Working · {ago}</Text>;
  if (session.limit) return <Text style={{ color: color.errorText }}>{outOfUsageLabel(session.limit)}</Text>;
  if (session.state === "ended") return <Text>Ended · {ago}</Text>;
  if (news) return <Text>Ready to review · {ago}</Text>;
  return <Text>{ago === "now" || /^\d/.test(ago) ? `Idle · ${ago}` : ago}</Text>;
}
