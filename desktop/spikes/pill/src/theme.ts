// Exact colour tokens and layout constants from src/swift/design/zen-design.swift
// and src/swift/hud/hud.swift ("PixelZen — Zen in the Notch").

export const ZEN_COLOR = {
  island: "#000000",
  window: "#121211",
  sidebar: "#0E0E0D",
  recess: "#1A1A18",
  recessLine: "#2B2B28",
  border: "#262623",
  borderStrong: "#3A3A36",
  buttonDark: "#21211F",
  chip: "#262624",
  dial: "#F3F2EE",
  dialDim: "#A3A29D",
  muted: "#8A8984",
  faint: "#5E5D59",
  ink: "#111110",
  desk: "#ECECEA",
  amber: "#D97757", // Claude brand terracotta
  mint: "#46E0A0", // ChatGPT semantic mint / ready
  warn: "#FF5A3C",
  sky: "#5CCCF9",
  lilac: "#A99BF0",
  orchid: "#C99CEB",
  blush: "#FF7FC4",
  listeningLabel: "#8FD8FF",
  mascotInk: "#141A33",
  mascotBlush: "#FF70B5",
  mascotSleepDim: "#8C94B8",
} as const;

export type EngineId = "claude" | "codex";

export const ENGINE_META: Record<EngineId, { title: string; color: string }> = {
  claude: { title: "Claude", color: ZEN_COLOR.amber },
  codex: { title: "ChatGPT", color: ZEN_COLOR.mint },
};

// Fixed native window size so the OS window never resizes (no resize flash).
export const WINDOW_CANVAS = {
  width: 560,
  height: 520,
} as const;

// Island geometry straight from Island / PillMetrics in hud.swift & notch-island.swift.
export const ISLAND = {
  // Resting virtual-notch pill (non-notched display)
  restingWidth: 168,
  restingHeight: 24,
  restingShoulder: 6,
  restingRadius: 10,

  // Peek on hover
  peekWidth: 268,
  peekHeight: 34,
  peekShoulder: 8,
  peekRadius: 12,
  peekMascot: 24,

  // Compact one-line pill (notice, error)
  compactMinWidth: 320,
  compactMaxWidth: 460,
  compactHeight: 44,
  compactMascot: 30,
  compactRadius: 16,
  compactShoulder: 12,
  compactPadding: 14,

  // Full card (listening, working, confirm, reply, typing)
  cardWidth: 460,
  cardPadding: 18,
  headerHeight: 52,
  mascot: 44,
  radius: 22,
  shoulder: 12,
  replyMaxHeight: 320,
  confirmDetailMaxHeight: 126,
} as const;

// VT323 has no ellipsis glyph and renders "_" instead; replace with three dots.
export function pixelDrawable(text: string): string {
  return text.replace(/…/g, "...");
}
