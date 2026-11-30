import { Tabs } from "expo-router";

import { TabBar } from "../../components/home/TabBar";
import { useTheme } from "../../lib/appearance";

/** Today, Projects and Agentman, under one floating glass bar. A task, a
 *  project and everything else open over them, without it. */
export default function TabsLayout() {
  const { color } = useTheme();
  return (
    <Tabs
      tabBar={(props) => <TabBar {...props} />}
      screenOptions={{ headerShown: false, sceneStyle: { backgroundColor: color.page }, animation: "fade" }}
    >
      <Tabs.Screen name="index" />
      <Tabs.Screen name="projects" />
      <Tabs.Screen name="agentman" />
    </Tabs>
  );
}
