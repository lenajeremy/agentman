import Feather from "@expo/vector-icons/Feather";
import * as Haptics from "expo-haptics";
import { ComponentProps, ReactNode, useCallback, useEffect, useRef } from "react";
import { Platform, StyleSheet, Text } from "react-native";
import { Gesture, GestureDetector } from "react-native-gesture-handler";
import Animated, {
  Easing,
  LinearTransition,
  ReduceMotion,
  runOnJS,
  useAnimatedStyle,
  useSharedValue,
  withSpring,
  withTiming,
} from "react-native-reanimated";

import { useStyles } from "../lib/appearance";
import { font, Palette, radius, scaled } from "../lib/theme";

/** How far the row must travel before letting go dismisses it. */
const THRESHOLD = 88;
/** Past this, the row is gone regardless of distance — a fast flick is intent. */
const FLICK_VELOCITY = 700;
/** Wide enough that the row is off screen on a landscape tablet. */
const OFF_SCREEN = 2000;
/** The space rows leave between each other; the backdrop must not fill it. */
export const ROW_GAP = 8;
/** How long a row in a card takes to fold away once it is off screen. */
const FOLD_MS = 200;

interface Props {
  children: ReactNode;
  onDismiss(): void;
  /** When false the row still moves a little, but never dismisses. Used for
   *  busy and blocked agents, which must not be hideable. */
  enabled?: boolean;
  /** Announced to screen readers, which cannot swipe. */
  accessibilityLabel?: string;
  /** What letting go does, said behind the row as it slides: "Hide" unless
   *  told otherwise. */
  action?: string;
  icon?: ComponentProps<typeof Feather>["name"];
  /** A row in a card, a hairline from the next, rather than a card of its
   *  own. What shows behind it is square and in ink, as the card rounds it
   *  and putting it away is not deleting it; the row brings its own ground,
   *  the card's; and once off screen it folds away before onDismiss, so the
   *  card closes up around it rather than keeping a hole until the list
   *  drops it. A screen reader's way to do it is the row's own: see Row's
   *  `actions`. */
  inCard?: boolean;
}

/**
 * A row that can be swiped left to hide it.
 *
 * Left only, deliberately: a right swipe is the system back gesture on iOS, and
 * competing with it means the user's back gesture sometimes deletes a row.
 *
 * The row does not spring back on success. It stays off screen and collapses,
 * because the alternative — snapping back while the list re-renders without it
 * — reads as the row you swiped being replaced by a different one.
 */
export function SwipeToDismiss({
  children,
  onDismiss,
  enabled = true,
  accessibilityLabel,
  action = "Hide",
  icon,
  inCard = false,
}: Props) {
  const translateX = useSharedValue(0);
  /** As tall as its content while below zero; folding, the height it has. */
  const height = useSharedValue(-1);
  /** Its height before it started folding. */
  const full = useSharedValue(0);
  const mounted = useRef(true);
  useEffect(() => () => {
    mounted.current = false;
  }, []);
  const styles = useStyles(makeStyles);

  const buzz = useCallback(() => {
    if (Platform.OS === "web") return;
    void Haptics.impactAsync(Haptics.ImpactFeedbackStyle.Medium).catch(() => {});
  }, []);

  const finish = useCallback(() => {
    onDismiss();
    if (!inCard) return;
    // A folded row is left out of its list in the same render. Should one
    // stay (its list keeping it after all), it comes back rather than
    // staying a sliver no one can see.
    setTimeout(() => {
      if (!mounted.current) return;
      height.value = withTiming(full.value, { duration: FOLD_MS, reduceMotion: ReduceMotion.System });
      translateX.value = withSpring(0, { damping: 24, stiffness: 280, mass: 0.7, overshootClamping: true, reduceMotion: ReduceMotion.System });
    }, 700);
  }, [onDismiss, inCard, height, full, translateX]);

  const pan = Gesture.Pan()
    // Vertical scrolling through a list of agents is the common gesture and
    // must win; only a clearly horizontal drag takes over.
    .activeOffsetX([-16, 16])
    .failOffsetY([-12, 12])
    .onUpdate((event) => {
      if (!enabled) {
        // Busy and blocked rows acknowledge the gesture without suggesting
        // that they can actually be hidden.
        translateX.value = event.translationX * 0.12;
        return;
      }
      if (event.translationX > 0) {
        // Progressive resistance feels like a boundary rather than a frozen
        // control, and keeps clear of iOS's rightward navigation gesture.
        const distance = event.translationX;
        translateX.value = (distance * 80 * 0.55) / (80 + 0.55 * distance);
        return;
      }
      translateX.value = event.translationX;
    })
    .onEnd((event) => {
      const far = event.translationX < -THRESHOLD;
      const flicked = event.velocityX < -FLICK_VELOCITY && event.translationX < -24;

      if (enabled && (far || flicked)) {
        runOnJS(buzz)();
        translateX.value = withTiming(
          -OFF_SCREEN,
          {
            duration: 170,
            easing: Easing.bezier(0.23, 1, 0.32, 1),
            reduceMotion: ReduceMotion.System,
          },
          (done) => {
            if (!done) return;
            if (!inCard) {
              runOnJS(finish)();
              return;
            }
            height.value = full.value;
            height.value = withTiming(
              0,
              { duration: FOLD_MS, easing: Easing.bezier(0.23, 1, 0.32, 1), reduceMotion: ReduceMotion.System },
              (folded) => {
                if (folded) runOnJS(finish)();
              },
            );
          },
        );
        return;
      }
      translateX.value = withSpring(0, {
        damping: 24,
        stiffness: 280,
        mass: 0.7,
        overshootClamping: true,
        reduceMotion: ReduceMotion.System,
      });
    });

  const rowStyle = useAnimatedStyle(() => ({
    transform: [{ translateX: translateX.value }],
  }));
  const foldStyle = useAnimatedStyle(() =>
    height.value < 0 ? {} : { height: height.value, overflow: "hidden" as const },
  );

  // The backdrop only fades in as the row travels, so a half-committed swipe
  // shows how close it is rather than flashing at the first pixel.
  const backdropStyle = useAnimatedStyle(() => {
    const progress = Math.min(1, Math.max(0, -translateX.value / THRESHOLD));
    return { opacity: enabled ? progress : 0 };
  });

  return (
    <Animated.View
      // In a card it moves by folding, which moves the rows after it too.
      layout={inCard ? undefined : LinearTransition.duration(180).reduceMotion(ReduceMotion.System)}
      style={inCard ? foldStyle : undefined}
      onLayout={(event) => {
        if (height.value < 0) full.value = event.nativeEvent.layout.height;
      }}
    >
      <Animated.View style={[inCard ? styles.backdropInCard : styles.backdrop, backdropStyle]} pointerEvents="none">
        {icon ? <Feather name={icon} size={16} color={inCard ? styles.backdropInCardText.color : "#fff"} /> : null}
        <Text style={inCard ? styles.backdropInCardText : styles.backdropText}>{action}</Text>
      </Animated.View>
      <GestureDetector gesture={pan}>
        <Animated.View
          style={[inCard && styles.ground, rowStyle]}
          // In a card, the row says it itself (Row's `actions`): this view
          // is not what a screen reader lands on.
          accessibilityActions={enabled && !inCard ? [{ name: "magicTap", label: action }] : []}
          onAccessibilityAction={(event) => {
            if (event.nativeEvent.actionName === "magicTap") finish();
          }}
          accessibilityLabel={inCard ? undefined : accessibilityLabel}
        >
          {children}
        </Animated.View>
      </GestureDetector>
    </Animated.View>
  );
}

const makeStyles = (c: Palette) =>
  StyleSheet.create({
    // Sits exactly behind the row it belongs to, so it only ever shows through
    // the gap the row leaves as it slides away.
    backdrop: {
      ...StyleSheet.absoluteFill,
      marginBottom: ROW_GAP,
      borderRadius: radius.xl,
      backgroundColor: c.error,
      alignItems: "flex-end",
      justifyContent: "center",
      paddingRight: 20,
    },
    backdropText: {
      color: "#fff",
      ...font.sansBold,
      fontSize: scaled(15),
    },
    backdropInCard: {
      ...StyleSheet.absoluteFill,
      backgroundColor: c.primary,
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "flex-end",
      gap: 8,
      paddingRight: 20,
    },
    backdropInCardText: {
      color: c.onPrimary,
      ...font.sansBold,
      fontSize: scaled(14),
    },
    ground: { backgroundColor: c.card },
  });
