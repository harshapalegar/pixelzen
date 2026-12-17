// Exact Canvas2D port of src/swift/mascot/zen-mascot.swift (ZenArt + ZenMascotView).
// Same 6-lobe cloud, same radial gradient (#C9F3FF -> #5CCCF9 -> #7FAEF8 -> #C9A3F0 -> #FF72B8),
// same pixel-art faces and props on the 100x100 design space.
// Guarantees zero timers and zero rAF callbacks when animating is false (e.g. resting state or reduced motion).

import { ZEN_COLOR } from "./theme";
import {
  buildEyeGrid,
  evaluateZenRig,
  HALF_BLINK_EYE,
  ZenBlinkStage,
  ZenFrame,
  ZenLevelSmoother,
  ZenMood,
  ZenMouthStage,
} from "./zen-rig";

const LOBES: readonly [number, number, number][] = [
  [50, 34, 22],
  [29, 47, 19],
  [71, 45, 20],
  [33, 70, 20],
  [65, 71, 21],
  [50, 56, 26],
];

const STATIC_EYES: Record<string, readonly string[]> = {
  sleep: ["......", "......", "......", "D....D", ".DDDD.", "......"],
  happy: ["......", "..DD..", ".D..D.", "D....D", "......", "......"],
  error: ["D....D", ".D..D.", "..DD..", "..DD..", ".D..D.", "D....D"],
  small: [".WWW.", "WWDWW", "WDDDW", "WWDWW", ".WWW."],
  closed: ["......", "......", "......", "......", "WWWWWW", ".DDDD.", "......", "......"],
};

const Z_SHAPE = ["XXXX", "..X.", ".X..", "XXXX"];
const Q_SHAPE = [".XXX.", "X...X", "...X.", "..X..", ".....", "..X.."];
const STAR_SHAPE = [".X.", "XXX", ".X."];

const UNIT = 3.2;
const LEFT_X = 27.6;
const RIGHT_X = 53.2;
const EYE_Y = 33;

function drawSprite(
  ctx: CanvasRenderingContext2D,
  rows: readonly string[],
  ox: number,
  oy: number,
  opacity = 1,
): void {
  const prevAlpha = ctx.globalAlpha;
  ctx.globalAlpha = prevAlpha * opacity;
  for (let r = 0; r < rows.length; r++) {
    const row = rows[r];
    for (let c = 0; c < row.length; c++) {
      const ch = row[c];
      if (ch === ".") continue;
      if (ch === "W") ctx.fillStyle = "#FFFFFF";
      else if (ch === "D") ctx.fillStyle = ZEN_COLOR.mascotInk;
      else if (ch === "P") ctx.fillStyle = ZEN_COLOR.mascotBlush;
      else continue;
      ctx.fillRect(ox + c * UNIT, oy + r * UNIT, UNIT + 0.28, UNIT + 0.28);
    }
  }
  ctx.globalAlpha = prevAlpha;
}

function drawPattern(
  ctx: CanvasRenderingContext2D,
  rows: readonly string[],
  ox: number,
  oy: number,
  pixel: number,
  color: string,
  opacity = 1,
): void {
  const prevAlpha = ctx.globalAlpha;
  ctx.globalAlpha = prevAlpha * opacity;
  ctx.fillStyle = color;
  for (let r = 0; r < rows.length; r++) {
    const row = rows[r];
    for (let c = 0; c < row.length; c++) {
      if (row[c] === ".") continue;
      ctx.fillRect(ox + c * pixel, oy + r * pixel, pixel + 0.05, pixel + 0.05);
    }
  }
  ctx.globalAlpha = prevAlpha;
}

function drawMouth(ctx: CanvasRenderingContext2D, stage: ZenMouthStage): void {
  switch (stage) {
    case "none":
      return;
    case "closed":
      drawSprite(ctx, ["....", "DDDD", "...."], 43.6, 64);
      break;
    case "small":
      drawSprite(ctx, [".DD.", ".DD."], 43.6, 65);
      break;
    case "medium":
      drawSprite(ctx, [".DD.", "DDDD", ".DD."], 43.6, 64);
      break;
    case "wide":
      drawSprite(ctx, [".DD.", "DDDD", "DDDD", ".DD."], 43.6, 63);
      break;
    case "yawn":
      drawSprite(ctx, [".DD.", "DDDD", "DDDD", ".DD."], 43.6, 60);
      break;
  }
}

function drawShadow(ctx: CanvasRenderingContext2D, scaleX: number, opacity: number): void {
  const w = 60 * scaleX;
  const rx = Math.max(1, w / 2);
  ctx.save();
  ctx.translate(50, 94);
  ctx.scale(1, 3 / rx);
  const grad = ctx.createRadialGradient(0, 0, 0, 0, 0, rx);
  grad.addColorStop(0, `rgba(153, 122, 232, ${opacity.toFixed(3)})`);
  grad.addColorStop(1, "rgba(153, 122, 232, 0)");
  ctx.fillStyle = grad;
  ctx.beginPath();
  ctx.arc(0, 0, rx, 0, Math.PI * 2);
  ctx.fill();
  ctx.restore();
}

function drawBody(ctx: CanvasRenderingContext2D, frame: ZenFrame): void {
  // Single shared radial gradient across all 6 overlapping cloud lobes
  const bodyGrad = ctx.createRadialGradient(38, 28, 0, 38, 28, 72);
  bodyGrad.addColorStop(0, "#C9F3FF");
  bodyGrad.addColorStop(0.22, "#5CCCF9");
  bodyGrad.addColorStop(0.5, "#7FAEF8");
  bodyGrad.addColorStop(0.72, "#C9A3F0");
  bodyGrad.addColorStop(1, "#FF72B8");

  ctx.fillStyle = bodyGrad;
  ctx.beginPath();
  for (let i = 0; i < LOBES.length; i++) {
    const [cx, cy, r] = LOBES[i];
    const off = frame.lobeOffsets[i] ?? { x: 0, y: 0 };
    ctx.moveTo(cx + off.x + r, cy + off.y);
    ctx.arc(cx + off.x, cy + off.y, r, 0, Math.PI * 2);
  }
  ctx.fill();

  // Top-left specular highlight
  const hx = 43 + frame.highlightOffset.x;
  const hy = 24 + frame.highlightOffset.y;
  const hiGrad = ctx.createRadialGradient(hx, hy, 0, hx, hy, 13);
  hiGrad.addColorStop(0, "rgba(255, 255, 255, 0.75)");
  hiGrad.addColorStop(1, "rgba(255, 255, 255, 0)");
  ctx.fillStyle = hiGrad;
  ctx.beginPath();
  ctx.arc(hx, hy, 13, 0, Math.PI * 2);
  ctx.fill();
}

function drawFace(ctx: CanvasRenderingContext2D, mood: ZenMood, frame: ZenFrame): void {
  let y = EYE_Y;

  if (frame.blink !== "open") {
    const yy = mood === "work" ? y + 3 : mood === "speak" ? y - 1 : y;
    const rows = frame.blink === "half" ? HALF_BLINK_EYE : STATIC_EYES.closed;
    drawSprite(ctx, rows, LEFT_X, yy);
    drawSprite(ctx, rows, RIGHT_X, yy);
    drawMouth(ctx, frame.mouth);
    return;
  }

  switch (mood) {
    case "confused": {
      const leftEye = buildEyeGrid({ tall: true, dx: -1, dy: 0 });
      drawSprite(ctx, leftEye, LEFT_X - 1, y - 2);
      drawSprite(ctx, STATIC_EYES.small, RIGHT_X + 2, y + 5);
      return;
    }
    case "speak": {
      const eyeRows = buildEyeGrid({ dx: frame.pupilDX, dy: frame.pupilDY });
      drawSprite(ctx, eyeRows, LEFT_X, y - 1);
      drawSprite(ctx, eyeRows, RIGHT_X, y - 1);
      drawMouth(ctx, frame.mouth);
      return;
    }
    case "awake":
    case "curious": {
      const eyeRows = buildEyeGrid({ dx: frame.pupilDX, dy: frame.pupilDY });
      drawSprite(ctx, eyeRows, LEFT_X, y);
      drawSprite(ctx, eyeRows, RIGHT_X, y);
      return;
    }
    case "listen":
    case "looking": {
      y -= 1;
      const eyeRows = buildEyeGrid({ tall: true, dx: frame.pupilDX, dy: frame.pupilDY });
      drawSprite(ctx, eyeRows, LEFT_X, y);
      drawSprite(ctx, eyeRows, RIGHT_X, y);
      return;
    }
    case "think": {
      const eyeRows = buildEyeGrid({
        dx: Math.max(0, frame.pupilDX),
        dy: Math.min(0, frame.pupilDY),
      });
      drawSprite(ctx, eyeRows, LEFT_X, y);
      drawSprite(ctx, eyeRows, RIGHT_X, y);
      return;
    }
    case "work": {
      y += 5;
      const eyeRows = buildEyeGrid({ lid: true, dx: frame.pupilDX, dy: frame.pupilDY });
      drawSprite(ctx, eyeRows, LEFT_X, y);
      drawSprite(ctx, eyeRows, RIGHT_X, y);
      return;
    }
    case "happy": {
      drawSprite(ctx, STATIC_EYES.happy, LEFT_X, y);
      drawSprite(ctx, STATIC_EYES.happy, RIGHT_X, y);
      const blushAlpha = 0.78 + 0.22 * Math.sin(frame.time * 4.2);
      drawSprite(ctx, ["PPP"], 22, 54, blushAlpha);
      drawSprite(ctx, ["PPP"], 69, 54, blushAlpha);
      return;
    }
    case "sleep": {
      drawSprite(ctx, STATIC_EYES.sleep, LEFT_X, y);
      drawSprite(ctx, STATIC_EYES.sleep, RIGHT_X, y);
      drawMouth(ctx, frame.mouth);
      return;
    }
    case "error": {
      drawSprite(ctx, STATIC_EYES.error, LEFT_X, y);
      drawSprite(ctx, STATIC_EYES.error, RIGHT_X, y);
      return;
    }
  }
}

function drawProps(ctx: CanvasRenderingContext2D, mood: ZenMood, frame: ZenFrame): void {
  if (frame.detail === "mini") return;
  const t = frame.time;

  switch (mood) {
    case "sleep": {
      const u = (t * 0.38) % 1;
      const alpha = Math.sin(u * Math.PI) * 0.9;
      const p = 1.15 + u * 0.9;
      const ox = 76 + u * 14 + Math.sin(u * 6) * 1.5;
      const oy = 25 - u * 21;
      drawPattern(ctx, Z_SHAPE, ox, oy, p, ZEN_COLOR.mascotSleepDim, alpha);
      break;
    }
    case "think": {
      const phase = Math.floor((t * 2.2) % 4);
      const shown = phase === 0 ? 3 : phase;
      const dots: readonly [number, number, number][] = [
        [78, 22, 2.6],
        [84, 15, 3.1],
        [90, 8, 3.6],
      ];
      ctx.fillStyle = "rgba(169, 155, 240, 0.95)";
      for (let j = 0; j < Math.min(shown, dots.length); j++) {
        const [dx, dy, s] = dots[j];
        ctx.fillRect(dx, dy, s, s);
      }
      break;
    }
    case "listen": {
      if (frame.listenLevel > 0.06) {
        const colors = [ZEN_COLOR.sky, ZEN_COLOR.lilac, ZEN_COLOR.blush];
        const bars = frame.detail === "stage" ? 3 : 2;
        for (const side of [-1, 1]) {
          for (let k = 0; k < bars; k++) {
            const wave = Math.abs(Math.sin(t * 9.0 + k * 1.1 + (side > 0 ? 1.0 : 0.0)));
            const h = (3.5 + wave * 11.0) * Math.min(1, frame.listenLevel * 1.6);
            const x = side < 0 ? 6.5 - k * 3.0 : 91.5 + k * 3.0;
            ctx.save();
            ctx.globalAlpha = 0.9;
            ctx.fillStyle = colors[k % colors.length];
            ctx.fillRect(x, 48 - h / 2, 2.0, h);
            ctx.restore();
          }
        }
      }
      break;
    }
    case "confused": {
      const pulse = 0.5 + 0.5 * (0.5 + 0.5 * Math.sin(t * 5.0));
      drawPattern(ctx, Q_SHAPE, 82, 7, 2.0, ZEN_COLOR.amber, pulse);
      break;
    }
    case "looking": {
      const pulse = 0.35 + 0.65 * (0.5 + 0.5 * Math.sin(t * 5.0));
      drawPattern(ctx, STAR_SHAPE, 82, 12, 2.2, ZEN_COLOR.sky, pulse);
      break;
    }
    default:
      break;
  }
}

export class ZenMascotCanvas {
  readonly canvas: HTMLCanvasElement;
  private ctx: CanvasRenderingContext2D;
  private mood: ZenMood = "sleep";
  private size = 44;
  private level = 0;
  private smoother = new ZenLevelSmoother();
  private moodChangedAt = -100;
  private impulseAt = -100;
  private seed: number;
  private blinkOverride: ZenBlinkStage | null = null;
  private frozenTime: number | null = null;

  constructor(size = 44, seed = 42) {
    this.canvas = document.createElement("canvas");
    this.canvas.className = "zen-mascot";
    this.canvas.setAttribute("role", "img");
    this.canvas.setAttribute("aria-label", "Zen, sleep");
    const ctx = this.canvas.getContext("2d");
    if (!ctx) throw new Error("2D context unavailable");
    this.ctx = ctx;
    this.seed = seed;
    this.setSize(size);
  }

  setSize(size: number): void {
    if (this.size === size && this.canvas.width > 0) return;
    this.size = size;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    this.canvas.style.width = `${size}px`;
    this.canvas.style.height = `${size}px`;
    this.canvas.width = Math.round(size * dpr);
    this.canvas.height = Math.round(size * dpr);
  }

  setMood(mood: ZenMood, nowSec: number): void {
    if (this.mood !== mood) {
      this.mood = mood;
      this.moodChangedAt = nowSec;
      this.smoother.reset();
      this.canvas.setAttribute("aria-label", `Zen, ${mood}`);
    }
  }

  setLevel(level: number): void {
    this.level = Math.max(0, Math.min(1, level));
  }

  setBlinkOverride(blink: ZenBlinkStage | null): void {
    this.blinkOverride = blink;
  }

  setFrozenTime(t: number | null): void {
    this.frozenTime = t;
  }

  triggerSquash(nowSec: number): void {
    this.impulseAt = nowSec;
  }

  render(nowSec: number, isAnimating: boolean): void {
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const expectedW = Math.round(this.size * dpr);
    if (this.canvas.width !== expectedW) {
      this.canvas.width = expectedW;
      this.canvas.height = expectedW;
    }

    const t = this.frozenTime ?? nowSec;
    const smoothLevel =
      isAnimating && this.frozenTime === null ? this.smoother.step(this.level) : this.level;
    const moodElapsed = this.frozenTime !== null ? 10 : Math.max(0, t - this.moodChangedAt);
    const impulseElapsed = this.frozenTime !== null ? 10 : Math.max(0, t - this.impulseAt);

    const frame = evaluateZenRig({
      time: t,
      mood: this.mood,
      moodElapsed,
      impulseElapsed,
      level: smoothLevel,
      canvasSize: this.size,
      seed: this.seed,
      isAnimating,
      blinkOverride: this.blinkOverride,
    });

    const ctx = this.ctx;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, this.canvas.width, this.canvas.height);

    const scale = (this.size * dpr) / 100;
    ctx.scale(scale, scale);

    drawShadow(ctx, frame.shadowScaleX, frame.shadowOpacity);

    ctx.save();
    ctx.translate(50, 92 + frame.bodyOffsetY);
    if (frame.rotationDegrees !== 0) {
      ctx.rotate((frame.rotationDegrees * Math.PI) / 180);
    }
    ctx.scale(frame.scaleX, frame.scaleY);
    ctx.translate(-50, -92);

    drawBody(ctx, frame);
    ctx.translate(frame.faceParallax.x, frame.faceParallax.y);
    drawFace(ctx, this.mood, frame);
    ctx.restore();

    drawProps(ctx, this.mood, frame);
  }
}
