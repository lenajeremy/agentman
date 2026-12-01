import { useRouter } from "expo-router";
import { NativeTabs } from "expo-router/unstable-native-tabs";

import { useTheme } from "../../lib/appearance";
import { useFleet } from "../../lib/fleet";
import { needsAnswer } from "../../lib/today";

/**
 * Today, Projects and Agentman in the system's own tab bar — Liquid Glass on
 * iOS 26, shrinking as a list scrolls — with New task as its separate round
 * button. A task, a project and everything else open over them, without it.
 */
export default function TabsLayout() {
  const { color } = useTheme();
  const router = useRouter();
  const fleet = useFleet();
  const online = fleet.hosts.filter((host) => host.store.daemonOnline);
  const asking = fleet.hosts.reduce(
    (sum, host) => sum + host.store.liveSessions.filter((session) => needsAnswer(session)).length,
    0,
  );

  return (
    <NativeTabs
      minimizeBehavior="onScrollDown"
      tintColor={color.text}
      badgeBackgroundColor={color.needsYou}
      screenListeners={{
        // New task is a button in the bar, not a place: it can't be
        // selected, and a tap opens the sheet.
        tabPress: (event) => {
          if (!event.target?.startsWith("new")) return;
          const target = online.find((host) => host.id === fleet.active) ?? online[0];
          if (target) fleet.select(target.id);
          router.push("/new-session");
        },
      }}
    >
      <NativeTabs.Trigger name="index">
        <NativeTabs.Trigger.Icon sf={{ default: "tray", selected: "tray.fill" }} />
        <NativeTabs.Trigger.Label>Today</NativeTabs.Trigger.Label>
        {/* No count when none: the tab takes any text, even "0", as a badge. */}
        <NativeTabs.Trigger.Badge hidden={asking === 0}>{asking === 0 ? undefined : asking > 99 ? "99+" : String(asking)}</NativeTabs.Trigger.Badge>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="projects">
        <NativeTabs.Trigger.Icon sf={{ default: "folder", selected: "folder.fill" }} />
        <NativeTabs.Trigger.Label>Projects</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="agentman">
        <NativeTabs.Trigger.Icon src={require("../../assets/images/tab-agentman.png")} renderingMode="template" />
        <NativeTabs.Trigger.Label>Agentman</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="new" role="search" disabled disableAutomaticSearchActivation>
        <NativeTabs.Trigger.Icon sf="plus" />
        <NativeTabs.Trigger.Label>New task</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
    </NativeTabs>
  );
}
