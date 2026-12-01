import { StyleSheet, View } from "react-native";
import Svg, { Defs, LinearGradient, Rect, Stop } from "react-native-svg";

import { useTheme } from "../../lib/appearance";

/**
 * Where a page's list meets the top of the screen, a short fade into the
 * page, so what scrolls up goes soft under the clock rather than being cut
 * off by a hard line.
 */
export function TopFade({ top, height = 18 }: { top: number; height?: number }) {
  const { color } = useTheme();
  return (
    <View pointerEvents="none" style={[styles.fade, { top, height }]}>
      <Svg width="100%" height="100%">
        <Defs>
          <LinearGradient id="top-fade" x1="0" y1="0" x2="0" y2="1">
            <Stop offset="0" stopColor={color.page} stopOpacity={1} />
            <Stop offset="1" stopColor={color.page} stopOpacity={0} />
          </LinearGradient>
        </Defs>
        <Rect x="0" y="0" width="100%" height="100%" fill="url(#top-fade)" />
      </Svg>
    </View>
  );
}

const styles = StyleSheet.create({
  fade: { position: "absolute", left: 0, right: 0 },
});
