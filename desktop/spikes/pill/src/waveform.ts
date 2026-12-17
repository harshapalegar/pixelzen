// Exact port of Waveform & WaveAnimator from src/swift/hud/hud.swift.
// 14 thin rounded bars (3px wide, 3px gap) sampled along Zen's gradient (sky -> lilac -> blush).

const BASE_SHAPE = [6, 12, 20, 14, 24, 10, 18, 8, 22, 12, 6, 16, 10, 4].map((v) => v / 24);
const STOPS: readonly [number, number, number][] = [
  [0x5c, 0xcc, 0xf9], // sky
  [0xa8, 0xa6, 0xf3], // lilac
  [0xff, 0x76, 0xba], // blush
];

function barColor(p: number): string {
  const scaled = p * (STOPS.length - 1);
  const i = Math.min(STOPS.length - 2, Math.floor(scaled));
  const f = scaled - i;
  const a = STOPS[i];
  const b = STOPS[i + 1];
  const r = Math.round(a[0] + (b[0] - a[0]) * f);
  const g = Math.round(a[1] + (b[1] - a[1]) * f);
  const bl = Math.round(a[2] + (b[2] - a[2]) * f);
  return `rgb(${r}, ${g}, ${bl})`;
}

export class WaveformCanvas {
  readonly canvas: HTMLCanvasElement;
  private ctx: CanvasRenderingContext2D;
  private bars: number;
  private maxHeight: number;
  private heights: number[];
  private colors: string[];

  constructor(bars = 14, maxHeight = 24) {
    this.bars = bars;
    this.maxHeight = maxHeight;
    this.heights = Array.from({ length: bars }, (_, i) => BASE_SHAPE[i % BASE_SHAPE.length] * 0.45);
    this.colors = Array.from({ length: bars }, (_, i) => barColor(i / Math.max(1, bars - 1)));

    this.canvas = document.createElement("canvas");
    this.canvas.className = "zen-waveform";
    this.canvas.setAttribute("aria-hidden", "true");
    const width = bars * 6 - 3;
    this.canvas.style.width = `${width}px`;
    this.canvas.style.height = `${maxHeight}px`;

    const ctx = this.canvas.getContext("2d");
    if (!ctx) throw new Error("2D context unavailable");
    this.ctx = ctx;
  }

  render(t: number, level: number, isAnimating: boolean): void {
    const width = this.bars * 6 - 3;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const pw = Math.round(width * dpr);
    const ph = Math.round(this.maxHeight * dpr);
    if (this.canvas.width !== pw || this.canvas.height !== ph) {
      this.canvas.width = pw;
      this.canvas.height = ph;
    }

    const l = Math.min(1, Math.max(0, level) * 1.8);
    for (let i = 0; i < this.bars; i++) {
      const base = BASE_SHAPE[Math.floor((i * BASE_SHAPE.length) / this.bars) % BASE_SHAPE.length];
      if (!isAnimating) {
        this.heights[i] = Math.min(1, 0.18 + base * (0.45 + 0.55 * l));
      } else {
        const wobble = (Math.sin(t * (5.3 + i * 0.7) + i * 1.7) + 1) / 2;
        const breath = (Math.sin(t * 2.2 + i * 0.5) + 1) / 2;
        const target =
          0.14 + base * (0.25 + 0.75 * l) * (0.55 + 0.45 * wobble) + (1 - l) * 0.08 * breath;
        this.heights[i] += (target - this.heights[i]) * (target > this.heights[i] ? 0.45 : 0.14);
      }
    }

    const ctx = this.ctx;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, width, this.maxHeight);

    const w = 3;
    const gap = 3;
    let x = 0;
    for (let i = 0; i < this.bars; i++) {
      const bh = Math.max(4, this.heights[i] * this.maxHeight);
      const y = (this.maxHeight - bh) / 2;
      ctx.fillStyle = this.colors[i];
      ctx.beginPath();
      ctx.roundRect(x, y, w, bh, 1.5);
      ctx.fill();
      x += w + gap;
    }
  }
}
