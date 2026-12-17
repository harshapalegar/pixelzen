import { EngineId } from "./theme";
import { ZenBlinkStage, ZenMood } from "./zen-rig";

export type PillMode =
  | "resting"
  | "peek"
  | "listening"
  | "working"
  | "confirm"
  | "reply"
  | "notice"
  | "typing";

export interface PillState {
  mode: PillMode;
  engine: EngineId;
  talkKey: string;
  // Override mascot mood directly (used in ?demo mood showcase or error/confused notices)
  moodOverride: ZenMood | null;
  blinkOverride: ZenBlinkStage | null;
  // Audio level 0..1 for listening waveform & speaking mouth
  level: number;
  // Listening
  transcript: string;
  isHoldingTalkKey: boolean;
  // Working
  stepText: string;
  stepHistory: string[];
  stepCount: number;
  elapsedSeconds: number;
  isActingOnScreen: boolean;
  // Confirm
  confirmTitle: string;
  confirmDetail: string;
  // Reply
  replyContext: string;
  replyText: string;
  isSpeaking: boolean;
  // Notice / Error
  noticeText: string;
  noticeDetail: string;
  noticeTone: "happy" | "confused" | "error";
  noticeActionLabel: string | null;
  // Typing composer
  composerText: string;
  // Motion & freeze
  reducedMotion: boolean;
  frozenTime: number | null;
}

export function defaultPillState(): PillState {
  return {
    mode: "resting",
    engine: "claude",
    talkKey: "Ctrl + Win",
    moodOverride: null,
    blinkOverride: null,
    level: 0.48,
    transcript: "Move all screenshots on my Desktop into a Screenshots folder",
    isHoldingTalkKey: true,
    stepText: "Moving 14 screenshots into Desktop\\Screenshots...",
    stepHistory: ["Listed Desktop (14 PNGs)", "Created Screenshots folder"],
    stepCount: 3,
    elapsedSeconds: 6,
    isActingOnScreen: true,
    confirmTitle: "Zen wants to move 14 files to the Recycle Bin",
    confirmDetail:
      "Desktop\\Screenshot *.png\n14 files · 28.4 MB total (recoverable in Recycle Bin)",
    replyContext: "Summarise my last Downloads PDF",
    replyText:
      "Your Q4 report covers three headline changes:\n\n- Revenue grew 18% quarter over quarter to $4.2M.\n- Support response time dropped from 14m to 6m.\n- Two regional rollouts moved from January to February.",
    isSpeaking: true,
    noticeText: "Stopped",
    noticeDetail: "",
    noticeTone: "happy",
    noticeActionLabel: null,
    composerText: "",
    reducedMotion: window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false,
    frozenTime: null,
  };
}

export const LONG_REPLY_SAMPLE = [
  "Here is the breakdown from your Q4 operating spreadsheet across all six regions:",
  "",
  "1. North America closed at $1.92M (+21% QoQ) with enterprise renewals ahead of target.",
  "2. Europe finished at $1.18M (+15% QoQ) after two multi-year expansions landed in week 11.",
  "3. Asia-Pacific reached $0.74M (+24% QoQ), led by Bangalore and Singapore accounts.",
  "4. Latin America held steady at $0.36M while onboarding four new channel partners.",
  "",
  "Action items flagged in the notes tab:",
  "- Confirm revised February dates for the Frankfurt and Tokyo rollouts.",
  "- Share the updated headcount table with Finance before Thursday 16:00.",
  "- Archive the 14 draft exports sitting in your Downloads folder so the final deck uses v9.",
  "",
  "Want me to draft the Finance email or clean up those draft exports now?",
].join("\n");

export function resolveMood(state: PillState): ZenMood {
  if (state.moodOverride) return state.moodOverride;
  switch (state.mode) {
    case "resting":
      return "sleep";
    case "peek":
      return "awake";
    case "listening":
      return "listen";
    case "working":
      return state.stepCount > 0 ? "work" : "think";
    case "confirm":
      return "curious";
    case "reply":
      return state.isSpeaking ? "speak" : "awake";
    case "notice":
      return state.noticeTone;
    case "typing":
      return "awake";
  }
}

export function formatClock(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const m = Math.floor(s / 60);
  const rem = s % 60;
  return `${m}:${rem < 10 ? "0" : ""}${rem}`;
}
