// Exact TypeScript port of src/swift/mascot/zen-rig.swift.
// Pure deterministic procedural animation rig for Zen: organic blinks, living eyes,
// lip-sync mouth stages, squash-and-stretch impulses, secondary cloud lobe offsets, and shadow.

export type ZenMood =
  | "sleep"
  | "awake"
  | "listen"
  | "think"
  | "work"
  | "speak"
  | "happy"
  | "confused"
  | "error"
  | "curious"
  | "looking";

export const ALL_ZEN_MOODS: readonly ZenMood[] = [
  "sleep",
  "awake",
  "listen",
  "think",
  "work",
  "speak",
  "happy",
  "confused",
  "error",
] as const;

export type ZenDetail = "mini" | "standard" | "stage";
export type ZenBlinkStage = "open" | "half" | "closed";
export type ZenMouthStage = "none" | "closed" | "small" | "medium" | "wide" | "yawn";

export function detailTier(size: number): ZenDetail {
  if (size < 36) return "mini";
  if (size <= 70) return "standard";
  return "stage";
}

export class ZenLevelSmoother {
  value = 0;

  step(raw: number): number {
    const clamped = Math.max(0, Math.min(1, raw));
    const rate = clamped > this.value ? 0.55 : 0.22;
    this.value += (clamped - this.value) * rate;
    if (this.value < 0.005) this.value = 0;
    return this.value;
  }

  reset(): void {
    this.value = 0;
  }
}

const BLINKING_MOODS = new Set<ZenMood>([
  "awake",
  "listen",
  "speak",
  "work",
  "curious",
  "looking",
]);

const GAZE_SUPPRESSED_MOODS = new Set<ZenMood>(["sleep", "error", "happy"]);

// Fast deterministic hash mapped to [0, 1) using 32-bit mixing (exact behavior match to ZenBlink.hash01).
function hash01(n: number, seed: number): number {
  let x = (n ^ Math.imul(seed | 0, 0x9e3779b9)) >>> 0;
  x = Math.imul(x ^ (x >>> 16), 0x7feb352d) >>> 0;
  x = Math.imul(x ^ (x >>> 15), 0x846ca68b) >>> 0;
  x = (x ^ (x >>> 16)) >>> 0;
  return x / 4294967296;
}

function blinkFrame(elapsed: number): ZenBlinkStage | null {
  if (elapsed < 0 || elapsed >= 0.14) return null;
  if (elapsed < 0.03 || elapsed >= 0.11) return "half";
  return "closed";
}

export function blinkStage(t: number, mood: ZenMood, seed: number): ZenBlinkStage {
  if (!BLINKING_MOODS.has(mood)) return "open";
  const period = 4.2;
  const phaseOffset = hash01(0x517cc1b7, seed);
  const shifted = t / period + phaseOffset;
  const slot = Math.floor(shifted);
  const localSec = (shifted - slot) * period;
  const start1 = 0.55 + hash01(slot, seed) * 2.55;
  const s1 = blinkFrame(localSec - start1);
  if (s1) return s1;
  // ~18% natural double-blink
  const doubleRoll = hash01(slot ^ 0x7f4a7c15, seed);
  if (doubleRoll < 0.18) {
    const s2 = blinkFrame(localSec - (start1 + 0.26));
    if (s2) return s2;
  }
  return "open";
}

// Parametric 6-wide pixel eye generator matching ZenEyeGrid.eye in zen-rig.swift.
export function buildEyeGrid(opts: {
  tall?: boolean;
  lid?: boolean;
  dx?: number;
  dy?: number;
} = {}): string[] {
  const tall = opts.tall ?? false;
  const lid = opts.lid ?? false;
  const clampedDX = Math.max(-1, Math.min(1, opts.dx ?? 0));
  const clampedDY = Math.max(-1, Math.min(1, opts.dy ?? 0));
  const height = tall ? 9 : 8;
  const grid: string[][] = Array.from({ length: height }, () => Array(6).fill("."));

  // Rounded white sclera
  for (let r = 0; r < height; r++) {
    for (let c = 0; c < 6; c++) {
      const isCorner = (r === 0 || r === height - 1) && (c === 0 || c === 5);
      if (!isCorner) grid[r][c] = "W";
    }
  }

  // 4x4 (or 4x5 tall) pupil inside the sclera
  const pupilH = tall ? 5 : 4;
  const pupilCol = 1 + clampedDX;
  const pupilRow = Math.max(1, Math.min(height - pupilH - 1, (tall ? 1 : 2) + clampedDY));
  for (let r = 0; r < pupilH; r++) {
    for (let c = 0; c < 4; c++) {
      const isCorner = (r === 0 || r === pupilH - 1) && (c === 0 || c === 3);
      if (!isCorner) {
        const rr = pupilRow + r;
        const cc = pupilCol + c;
        if (rr >= 0 && rr < height && cc >= 0 && cc < 6) {
          grid[rr][cc] = "D";
        }
      }
    }
  }

  // 1px catchlight glint inside upper-right of pupil
  const glintR = pupilRow + 1;
  const glintC = Math.min(4, pupilCol + 2);
  if (glintR >= 0 && glintR < height && glintC >= 0 && glintC < 6) {
    grid[glintR][glintC] = "W";
  }

  if (lid) {
    return grid.slice(2, 7).map((row) => row.join(""));
  }
  return grid.map((row) => row.join(""));
}

export const HALF_BLINK_EYE: readonly string[] = [
  "......",
  "......",
  "......",
  ".DDDD.",
  "WDDDDW",
  "WWDDWW",
  ".WWWW.",
  "......",
];

export interface Point2D {
  x: number;
  y: number;
}

export interface ZenFrame {
  scaleX: number;
  scaleY: number;
  rotationDegrees: number;
  bodyOffsetY: number;
  shadowScaleX: number;
  shadowOpacity: number;
  lobeOffsets: Point2D[];
  highlightOffset: Point2D;
  faceParallax: Point2D;
  pupilDX: number;
  pupilDY: number;
  blink: ZenBlinkStage;
  mouth: ZenMouthStage;
  listenLevel: number;
  detail: ZenDetail;
  moodElapsed: number;
  time: number;
}

export function mouthForLevel(
  level: number,
  mood: ZenMood,
  moodElapsed: number,
  isAnimating: boolean,
): ZenMouthStage {
  if (mood === "sleep" && isAnimating && moodElapsed >= 0 && moodElapsed < 0.9) return "yawn";
  if (mood !== "speak") return "none";
  const clamped = Math.max(0, Math.min(1, level));
  if (clamped < 0.04) return "closed";
  if (clamped < 0.18) return "small";
  if (clamped < 0.42) return "medium";
  return "wide";
}

function squashImpulse(dt: number, amplitude = 0.09): { sx: number; sy: number } {
  if (dt < 0 || dt >= 0.65) return { sx: 1, sy: 1 };
  const wave = Math.exp(-8.5 * dt) * Math.sin(18.0 * dt);
  const sx = 1 + amplitude * wave;
  const sy = 1 / Math.max(0.75, sx);
  return { sx, sy };
}

function shadowMetrics(elevation: number, scaleX: number): { scaleX: number; opacity: number } {
  const liftFactor = Math.max(0.38, 1 - elevation / 55);
  return { scaleX: scaleX * liftFactor, opacity: 0.42 * liftFactor };
}

function autonomousGaze(t: number, mood: ZenMood, seed: number): Point2D {
  switch (mood) {
    case "think":
      return { x: 1.4, y: -1.3 };
    case "work": {
      const cycle = (t * 0.75) % 1;
      const x = cycle < 0.75 ? -1.4 + (cycle / 0.75) * 2.8 : -1.4;
      return { x, y: 0.4 };
    }
    case "looking":
      return { x: Math.sin(t * 1.9) * 1.5, y: Math.cos(t * 1.3) * 1.2 };
    case "awake": {
      const slot = Math.floor(t / 3.4);
      const r = hash01(slot ^ 0x963ee407, seed);
      if (r < 0.16) return { x: -1.4, y: 0 };
      if (r < 0.32) return { x: 1.4, y: 0 };
      if (r < 0.40) return { x: 0, y: -1.1 };
      return { x: 0, y: 0 };
    }
    default:
      return { x: 0, y: 0 };
  }
}

export interface EvaluateRigOptions {
  time: number;
  mood: ZenMood;
  moodElapsed?: number;
  impulseElapsed?: number;
  impulseAmplitude?: number;
  level?: number;
  gaze?: Point2D;
  elevation?: number;
  canvasSize?: number;
  seed?: number;
  isAnimating?: boolean;
  blinkOverride?: ZenBlinkStage | null;
}

export function evaluateZenRig(opts: EvaluateRigOptions): ZenFrame {
  const t = opts.time;
  const mood = opts.mood;
  const isAnimating = opts.isAnimating ?? true;
  const canvasSize = opts.canvasSize ?? 44;
  const detail = detailTier(canvasSize);
  const clampedLevel = Math.max(0, Math.min(1, opts.level ?? 0));
  const activeMoodElapsed = isAnimating ? Math.max(0, opts.moodElapsed ?? 10) : 10;
  const mouth = mouthForLevel(clampedLevel, mood, activeMoodElapsed, isAnimating);
  const seed = opts.seed ?? 1;
  const elevation = opts.elevation ?? 0;

  const allowsGaze = !GAZE_SUPPRESSED_MOODS.has(mood);
  const inputGaze = opts.gaze ?? { x: 0, y: 0 };
  let effGaze: Point2D = allowsGaze ? { ...inputGaze } : { x: 0, y: 0 };
  if (isAnimating && allowsGaze && Math.abs(inputGaze.x) < 0.05 && Math.abs(inputGaze.y) < 0.05) {
    effGaze = autonomousGaze(t, mood, seed);
  } else if (!isAnimating && mood === "think") {
    effGaze = { x: 1.4, y: -1.3 };
  }

  const pupilDX = Math.max(-1, Math.min(1, Math.round(effGaze.x / 1.1)));
  const pupilDY = Math.max(-1, Math.min(1, Math.round(effGaze.y / 1.1)));
  const faceParallax: Point2D = allowsGaze
    ? {
        x: Math.max(-1.6, Math.min(1.6, effGaze.x * 0.42)),
        y: Math.max(-1.2, Math.min(1.2, effGaze.y * 0.36)),
      }
    : { x: 0, y: 0 };

  const blink: ZenBlinkStage =
    opts.blinkOverride ?? (isAnimating ? blinkStage(t, mood, seed) : "open");

  if (!isAnimating) {
    const sh = shadowMetrics(Math.max(0, elevation), 1);
    return {
      scaleX: 1,
      scaleY: 1,
      rotationDegrees: mood === "curious" ? 4 : 0,
      bodyOffsetY: 0,
      shadowScaleX: sh.scaleX,
      shadowOpacity: sh.opacity,
      lobeOffsets: Array.from({ length: 6 }, () => ({ x: 0, y: 0 })),
      highlightOffset: { x: 0, y: 0 },
      faceParallax,
      pupilDX,
      pupilDY,
      blink,
      mouth,
      listenLevel: mood === "listen" ? clampedLevel : 0,
      detail,
      moodElapsed: activeMoodElapsed,
      time: t,
    };
  }

  let breathSpeed = 1.3;
  let breathAmp = 0.015;
  switch (mood) {
    case "sleep":
      breathSpeed = 0.95;
      breathAmp = 0.024;
      break;
    case "work":
    case "think":
    case "looking":
      breathSpeed = 2.4;
      breathAmp = 0.017;
      break;
    case "listen":
      breathSpeed = 2.1;
      breathAmp = 0.016;
      break;
    case "happy":
      breathSpeed = 2.2;
      breathAmp = 0.018;
      break;
    default:
      breathSpeed = 1.3;
      breathAmp = 0.015;
      break;
  }

  const breath = Math.sin(t * breathSpeed) * breathAmp;
  let sx = 1 + breath;
  let sy = 1 - breath;

  const listenBoost = mood === "listen" ? clampedLevel * 0.045 : 0;
  sx += listenBoost;
  sy += listenBoost * 0.7;

  let rot = 0;
  let offsetY = 0;
  switch (mood) {
    case "happy": {
      const hop = Math.max(0, Math.sin(t * 4.4));
      offsetY = -(hop * hop) * (detail === "mini" ? 1.2 : 3.2);
      sx += (1 - hop) * 0.018;
      sy -= (1 - hop) * 0.018;
      break;
    }
    case "think":
      rot = -2.4 * Math.sin(t * 1.4);
      break;
    case "work": {
      const tap = Math.max(0, Math.sin(t * 9.5));
      sx += tap * 0.015;
      sy -= tap * 0.015;
      rot = 1.2 * Math.sin(t * 4.75);
      break;
    }
    case "speak":
      offsetY = -clampedLevel * 1.6;
      sx += clampedLevel * 0.014;
      sy += clampedLevel * 0.012;
      break;
    case "confused":
      rot = 6.0 * Math.sin(t * 2.2);
      break;
    case "curious":
      rot = 4.5 + 1.2 * Math.sin(t * 1.8);
      break;
    case "error":
      if (activeMoodElapsed < 0.65) {
        rot = 5.5 * Math.exp(-5.0 * activeMoodElapsed) * Math.sin(38.0 * activeMoodElapsed);
      }
      break;
    case "sleep":
      rot = 1.6 * Math.sin(t * 0.65);
      if (mouth === "yawn") {
        const u = Math.sin((activeMoodElapsed / 0.9) * Math.PI);
        sx *= 1 - u * 0.035;
        sy *= 1 + u * 0.055;
      }
      break;
    default:
      break;
  }

  const moodPop = squashImpulse(activeMoodElapsed, 0.085);
  const hitPop = squashImpulse(opts.impulseElapsed ?? 10, opts.impulseAmplitude ?? 0.12);
  sx *= moodPop.sx * hitPop.sx;
  sy *= moodPop.sy * hitPop.sy;

  const lobePhases = [0.0, 0.7, 1.3, 2.0, 2.6, 0.3];
  const lobeAmp = detail === "mini" ? 0.25 : 0.65;
  const lobeOffsets: Point2D[] = lobePhases.map((phase, index) => {
    const wave = Math.sin(t * breathSpeed * 1.15 + phase);
    const xSign = index === 1 || index === 3 ? -1 : index === 2 || index === 4 ? 1 : 0;
    return { x: xSign * wave * lobeAmp * 0.6, y: wave * lobeAmp };
  });

  const highlightOffset: Point2D = {
    x: Math.sin(t * 0.9) * 0.7,
    y: Math.cos(t * 0.9) * 0.5,
  };

  const totalLift = Math.max(0, elevation) + Math.max(0, -offsetY);
  const sh = shadowMetrics(totalLift, sx);

  return {
    scaleX: sx,
    scaleY: sy,
    rotationDegrees: rot,
    bodyOffsetY: offsetY,
    shadowScaleX: sh.scaleX,
    shadowOpacity: sh.opacity,
    lobeOffsets,
    highlightOffset,
    faceParallax,
    pupilDX,
    pupilDY,
    blink,
    mouth,
    listenLevel: mood === "listen" ? clampedLevel : 0,
    detail,
    moodElapsed: activeMoodElapsed,
    time: t,
  };
}
