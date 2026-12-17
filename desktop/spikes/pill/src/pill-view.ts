import { notchShapePath } from "./notch-shape";
import { formatClock, PillMode, PillState, resolveMood } from "./pill-state";
import { SPRINGS, SpringSpec, SpringValue, stepSpring } from "./spring";
import { ENGINE_META, ISLAND, pixelDrawable, ZEN_COLOR } from "./theme";
import { WaveformCanvas } from "./waveform";
import { ZenMascotCanvas } from "./zen-mascot";

export interface PillBounds {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface IdleTelemetry {
  frames_rendered: number;
  active_raf: boolean;
  active_timers: number;
}

export interface PillCallbacks {
  onBoundsChange?: (bounds: PillBounds) => void;
  onFocusChange?: (wantsFocus: boolean) => void;
  onAction?: (action: string, payload?: string) => void;
}

const MIC_ICON_SVG = `<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 1a2.5 2.5 0 0 0-2.5 2.5v4a2.5 2.5 0 0 0 5 0v-4A2.5 2.5 0 0 0 8 1zm-4 6.5a.75.75 0 0 0-1.5 0 5.5 5.5 0 0 0 4.75 5.45V14.5H5.5a.75.75 0 0 0 0 1.5h5a.75.75 0 0 0 0-1.5H8.75v-1.55A5.5 5.5 0 0 0 13.5 7.5a.75.75 0 0 0-1.5 0 4 4 0 0 1-8 0z"/></svg>`;

function renderReplyMarkdownLite(container: HTMLElement, text: string): void {
  container.replaceChildren();
  const paragraphs = text.replace(/\r\n/g, "\n").split(/\n{2,}/);

  for (const para of paragraphs) {
    const lines = para.split("\n").filter((l) => l.trim().length > 0);
    if (lines.length === 0) continue;

    const pEl = document.createElement("div");
    pEl.className = "reply-para";

    for (const rawLine of lines) {
      const bulletMatch = rawLine.match(/^(\s*)([-*•]|\d+\.)\s+(.*)$/);
      if (bulletMatch) {
        const indent = Math.floor(bulletMatch[1].length / 2);
        const marker = bulletMatch[2] === "-" || bulletMatch[2] === "*" ? "•" : bulletMatch[2];
        const row = document.createElement("div");
        row.className = "reply-list-item";
        if (indent > 0) row.style.paddingLeft = `${indent * 16}px`;

        const mSpan = document.createElement("span");
        mSpan.className = "reply-list-marker";
        mSpan.textContent = marker;

        const tSpan = document.createElement("span");
        tSpan.textContent = pixelDrawable(bulletMatch[3]);

        row.append(mSpan, tSpan);
        pEl.append(row);
      } else {
        const lineEl = document.createElement("div");
        lineEl.textContent = pixelDrawable(rawLine);
        pEl.append(lineEl);
      }
    }

    container.append(pEl);
  }
}

export class PillView {
  readonly stageEl: HTMLDivElement;
  readonly shellEl: HTMLDivElement;
  private glowEl: HTMLDivElement;
  private svgEl: SVGSVGElement;
  private svgPath: SVGPathElement;
  private clipEl: HTMLDivElement;
  private contentEl: HTMLDivElement;
  private measureEl: HTMLDivElement;
  private liveRegion: HTMLDivElement;

  private mascot: ZenMascotCanvas;
  private waveform: WaveformCanvas;

  private state: PillState;
  private callbacks: PillCallbacks;
  private isHoveringPill = false;
  private copiedFeedback = false;

  // Spring-animated geometry of the NotchShape
  private widthSpring: SpringValue;
  private heightSpring: SpringValue;
  private shoulderSpring: SpringValue;
  private radiusSpring: SpringValue;
  private activeSpringSpec: SpringSpec = SPRINGS.restingPeek;

  // Animation loop & idle telemetry (strictly 0 when resting + settled)
  private rafId: number | null = null;
  private lastRafMs = 0;
  private clockTimerId: number | null = null;
  private copyTimerId: number | null = null;
  private framesRendered = 0;
  private lastReportedBounds: PillBounds | null = null;
  private wasFocusable = false;
  private pendingPaintResolvers: Array<() => void> = [];

  constructor(root: HTMLElement, initial: PillState, callbacks: PillCallbacks = {}) {
    this.state = { ...initial };
    this.callbacks = callbacks;

    this.mascot = new ZenMascotCanvas(ISLAND.mascot, 7);
    this.waveform = new WaveformCanvas(14, 24);

    // Stage
    this.stageEl = document.createElement("div");
    this.stageEl.className = "pill-stage";

    this.shellEl = document.createElement("div");
    this.shellEl.className = "pill-shell";
    this.shellEl.setAttribute("role", "region");
    this.shellEl.setAttribute("aria-label", "Zen assistant");

    this.glowEl = document.createElement("div");
    this.glowEl.className = "pill-glow";
    this.glowEl.setAttribute("aria-hidden", "true");

    this.svgEl = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    this.svgEl.setAttribute("class", "pill-svg");
    this.svgEl.setAttribute("aria-hidden", "true");
    this.svgPath = document.createElementNS("http://www.w3.org/2000/svg", "path");
    this.svgPath.setAttribute("class", "pill-svg-path");
    this.svgEl.append(this.svgPath);

    this.clipEl = document.createElement("div");
    this.clipEl.className = "pill-clip";

    this.contentEl = document.createElement("div");
    this.contentEl.className = "pill-content";
    this.clipEl.append(this.contentEl);

    this.shellEl.append(this.glowEl, this.svgEl, this.clipEl);
    this.stageEl.append(this.shellEl);

    // Off-flow hidden measurement mirror so we know exact target height before springing
    this.measureEl = document.createElement("div");
    this.measureEl.style.position = "fixed";
    this.measureEl.style.left = "-9999px";
    this.measureEl.style.top = "-9999px";
    this.measureEl.style.visibility = "hidden";
    this.measureEl.style.pointerEvents = "none";
    this.measureEl.setAttribute("aria-hidden", "true");

    // Screen-reader live region
    this.liveRegion = document.createElement("div");
    this.liveRegion.style.position = "absolute";
    this.liveRegion.style.width = "1px";
    this.liveRegion.style.height = "1px";
    this.liveRegion.style.overflow = "hidden";
    this.liveRegion.style.clipPath = "inset(50%)";
    this.liveRegion.setAttribute("aria-live", "polite");
    this.liveRegion.setAttribute("aria-atomic", "true");

    root.append(this.stageEl, this.measureEl, this.liveRegion);

    // Initialize springs at resting size
    const initTarget = this.computeTargetMetrics();
    this.widthSpring = { value: initTarget.width, velocity: 0, target: initTarget.width };
    this.heightSpring = { value: initTarget.height, velocity: 0, target: initTarget.height };
    this.shoulderSpring = { value: initTarget.shoulder, velocity: 0, target: initTarget.shoulder };
    this.radiusSpring = { value: initTarget.radius, velocity: 0, target: initTarget.radius };

    // Hover events on the pill shell (resting <-> peek, reply hover controls)
    this.shellEl.addEventListener("pointerenter", () => this.setHover(true));
    this.shellEl.addEventListener("pointerleave", () => this.setHover(false));

    // Global Escape shortcut while pill is active
    window.addEventListener("keydown", (ev) => {
      if (ev.key === "Escape") {
        if (this.state.mode === "confirm") {
          this.callbacks.onAction?.("confirm-skip");
          this.setState({ mode: "resting" });
        } else if (this.state.mode === "working") {
          this.callbacks.onAction?.("stop");
          this.setState({ mode: "notice", noticeText: "Stopped", noticeDetail: "", noticeTone: "happy", noticeActionLabel: null });
        } else if (this.state.mode !== "resting") {
          this.setState({ mode: "resting" });
        }
      }
    });

    this.rebuildDOM();
    this.snapSprings();
    this.paintFrame(performance.now() / 1000, false);
    this.syncLoopState();

    // Text measured before VT323 arrives wraps in the wrong places, which left an empty strip
    // under the card. Measure again once the font is in.
    document.fonts?.addEventListener("loadingdone", () => this.setState({}, { instant: true }));
  }

  getState(): PillState {
    return this.state;
  }

  getIdleTelemetry(): IdleTelemetry {
    let timers = 0;
    if (this.clockTimerId !== null) timers++;
    if (this.copyTimerId !== null) timers++;
    return {
      frames_rendered: this.framesRendered,
      active_raf: this.rafId !== null,
      active_timers: timers,
    };
  }

  setHover(hovering: boolean): void {
    if (this.isHoveringPill === hovering) return;
    this.isHoveringPill = hovering;
    if (hovering && this.state.mode === "resting") {
      this.setState({ mode: "peek" });
    } else if (!hovering && this.state.mode === "peek") {
      this.setState({ mode: "resting" });
    } else if (this.state.mode === "reply") {
      this.rebuildDOM();
    }
  }

  setState(patch: Partial<PillState>, opts: { instant?: boolean } = {}): void {
    const prevMode = this.state.mode;
    const prevMood = resolveMood(this.state);
    this.state = { ...this.state, ...patch };
    const nextMode = this.state.mode;
    const nextMood = resolveMood(this.state);

    const nowSec = this.state.frozenTime ?? performance.now() / 1000;
    if (nextMood !== prevMood) {
      this.mascot.setMood(nextMood, nowSec);
      this.mascot.triggerSquash(nowSec);
    }
    this.mascot.setLevel(this.state.level);
    this.mascot.setBlinkOverride(this.state.blinkOverride);
    this.mascot.setFrozenTime(this.state.frozenTime);

    // Pick spring curve matching NotchMotion in notch-shape.swift & hud.swift
    if (nextMode === "resting") {
      this.activeSpringSpec = prevMode === "peek" ? SPRINGS.restingPeek : SPRINGS.close;
    } else if (prevMode === "resting" && nextMode === "peek") {
      this.activeSpringSpec = SPRINGS.restingPeek;
    } else if (prevMode === "resting" || prevMode === "peek") {
      this.activeSpringSpec = SPRINGS.open;
    } else {
      this.activeSpringSpec = SPRINGS.phaseSwitch;
    }

    // Focusability: ONLY request window focus when typing to Zen
    const wantsFocus = nextMode === "typing";
    if (wantsFocus !== this.wasFocusable) {
      this.wasFocusable = wantsFocus;
      this.callbacks.onFocusChange?.(wantsFocus);
    }

    // Manage working step clock timer (zero timers outside active working state!)
    this.syncClockTimer();

    this.rebuildDOM();
    this.updateSpringTargets();

    if (opts.instant || this.state.reducedMotion || this.state.frozenTime !== null) {
      this.snapSprings();
    }

    this.announceForScreenReader(prevMode, nextMode);
    this.paintFrame(nowSec, this.shouldAnimateContinuously());
    this.syncLoopState();
  }

  // Wait until the browser has painted the latest DOM & canvas state (2 rAFs).
  // Used by --selftest to measure real command -> first painted frame latency.
  waitForNextPaint(): Promise<void> {
    return new Promise((resolve) => {
      requestAnimationFrame(() => {
        requestAnimationFrame(() => resolve());
      });
    });
  }

  private announceForScreenReader(prevMode: PillMode, nextMode: PillMode): void {
    if (prevMode === nextMode) return;
    switch (nextMode) {
      case "listening":
        this.liveRegion.setAttribute("aria-live", "polite");
        this.liveRegion.textContent = `Zen is listening. ${this.state.transcript || ""}`;
        break;
      case "working":
        this.liveRegion.setAttribute("aria-live", "polite");
        this.liveRegion.textContent = `Zen is working. ${this.state.stepText}`;
        break;
      case "confirm":
        this.liveRegion.setAttribute("aria-live", "assertive");
        this.liveRegion.textContent = `Confirmation needed: ${this.state.confirmTitle}`;
        break;
      case "reply":
        this.liveRegion.setAttribute("aria-live", "polite");
        this.liveRegion.textContent = `Zen replied: ${this.state.replyText.slice(0, 180)}`;
        break;
      case "notice":
        this.liveRegion.setAttribute(
          "aria-live",
          this.state.noticeTone === "error" ? "assertive" : "polite",
        );
        this.liveRegion.textContent = `${this.state.noticeText} ${this.state.noticeDetail}`.trim();
        break;
      case "typing":
        this.liveRegion.setAttribute("aria-live", "polite");
        this.liveRegion.textContent = "Type to Zen";
        break;
      default:
        break;
    }
  }

  private syncClockTimer(): void {
    const needsClock =
      this.state.mode === "working" && this.state.frozenTime === null && !this.state.reducedMotion;
    if (needsClock && this.clockTimerId === null) {
      this.clockTimerId = window.setInterval(() => {
        if (this.state.mode !== "working") {
          this.clearClockTimer();
          return;
        }
        this.state.elapsedSeconds += 1;
        const clockEl = this.contentEl.querySelector<HTMLElement>(".step-clock");
        if (clockEl) {
          clockEl.textContent = this.workingClockText();
        }
      }, 1000);
    } else if (!needsClock) {
      this.clearClockTimer();
    }
  }

  private clearClockTimer(): void {
    if (this.clockTimerId !== null) {
      window.clearInterval(this.clockTimerId);
      this.clockTimerId = null;
    }
  }

  private workingClockText(): string {
    const clock = formatClock(this.state.elapsedSeconds);
    return this.state.stepCount > 0
      ? `STEP ${this.state.stepCount} · ${clock}`
      : `THINKING · ${clock}`;
  }

  private shouldAnimateContinuously(): boolean {
    if (this.state.reducedMotion || this.state.frozenTime !== null) return false;
    // Resting state MUST run zero animations and zero rAF loops once settled.
    return this.state.mode !== "resting";
  }

  private springsSettled(): boolean {
    return (
      Math.abs(this.widthSpring.value - this.widthSpring.target) < 0.15 &&
      Math.abs(this.heightSpring.value - this.heightSpring.target) < 0.15 &&
      Math.abs(this.shoulderSpring.value - this.shoulderSpring.target) < 0.15 &&
      Math.abs(this.radiusSpring.value - this.radiusSpring.target) < 0.15 &&
      Math.abs(this.widthSpring.velocity) < 0.5 &&
      Math.abs(this.heightSpring.velocity) < 0.5
    );
  }

  private syncLoopState(): void {
    const needsLoop = !this.springsSettled() || this.shouldAnimateContinuously();
    if (needsLoop && this.rafId === null) {
      this.lastRafMs = performance.now();
      this.rafId = requestAnimationFrame(this.onTick);
    } else if (!needsLoop && this.rafId !== null) {
      cancelAnimationFrame(this.rafId);
      this.rafId = null;
    }
  }

  private onTick = (nowMs: number): void => {
    this.rafId = null;
    const dt = Math.min(0.05, Math.max(0.001, (nowMs - this.lastRafMs) / 1000));
    this.lastRafMs = nowMs;

    let allSettled = true;
    if (!this.springsSettled()) {
      const s1 = stepSpring(this.widthSpring, dt, this.activeSpringSpec);
      const s2 = stepSpring(this.heightSpring, dt, this.activeSpringSpec);
      const s3 = stepSpring(this.shoulderSpring, dt, this.activeSpringSpec);
      const s4 = stepSpring(this.radiusSpring, dt, this.activeSpringSpec);
      allSettled = s1.settled && s2.settled && s3.settled && s4.settled;
    }

    const nowSec = this.state.frozenTime ?? nowMs / 1000;
    this.paintFrame(nowSec, this.shouldAnimateContinuously());
    this.framesRendered += 1;

    if (this.pendingPaintResolvers.length > 0) {
      const resolvers = this.pendingPaintResolvers.splice(0);
      for (const r of resolvers) r();
    }

    if (!allSettled || this.shouldAnimateContinuously()) {
      this.rafId = requestAnimationFrame(this.onTick);
    } else {
      // Settled in resting state -> report final tight bounds and stop completely!
      this.reportBounds(true);
    }
  };

  private paintFrame(nowSec: number, isAnimating: boolean): void {
    const w = Math.max(40, this.widthSpring.value);
    const h = Math.max(16, this.heightSpring.value);
    const s = Math.max(0, this.shoulderSpring.value);
    const r = Math.max(0, this.radiusSpring.value);

    this.shellEl.style.width = `${w.toFixed(2)}px`;
    this.shellEl.style.height = `${h.toFixed(2)}px`;
    this.svgEl.setAttribute("viewBox", `0 0 ${w.toFixed(2)} ${h.toFixed(2)}`);
    this.svgPath.setAttribute("d", notchShapePath(w, h, s, r));
    this.clipEl.style.paddingLeft = `${s.toFixed(2)}px`;
    this.clipEl.style.paddingRight = `${s.toFixed(2)}px`;
    this.clipEl.style.borderBottomLeftRadius = `${r.toFixed(2)}px`;
    this.clipEl.style.borderBottomRightRadius = `${r.toFixed(2)}px`;

    // Glow backdrop matching NotchShadow in notch-shape.swift & hud.swift
    const mode = this.state.mode;
    let glowIntensity = 0;
    if (mode === "listening") glowIntensity = 1.0;
    else if (mode === "working" && this.state.isActingOnScreen) glowIntensity = 0.38;

    if (glowIntensity > 0) {
      const breath = isAnimating ? 0.5 + 0.5 * Math.sin(nowSec * 2.1) : 0.5;
      const voice = mode === "listening" ? Math.min(1, this.state.level * 1.8) : 0;
      const opacity = Math.min(0.95, (0.58 + 0.22 * breath + 0.28 * voice) * glowIntensity);
      this.glowEl.style.opacity = opacity.toFixed(3);
      this.glowEl.style.filter = `blur(${(22 + voice * 8).toFixed(1)}px)`;
      this.shellEl.dataset.shadow = "glow";
    } else {
      this.glowEl.style.opacity = "0";
      this.shellEl.dataset.shadow =
        mode === "resting" ? "none" : mode === "peek" ? "soft" : "card";
    }

    // Render mascot & waveform when present in current state
    if (mode !== "resting") {
      this.mascot.setMood(resolveMood(this.state), nowSec);
      this.mascot.setLevel(this.state.level);
      this.mascot.render(nowSec, isAnimating);
    }

    if (mode === "listening") {
      this.waveform.render(nowSec, this.state.level, isAnimating);
    }

    this.reportBounds(false);
  }

  private reportBounds(force: boolean): void {
    const rect = this.shellEl.getBoundingClientRect();
    const bounds: PillBounds = {
      x: Math.round(rect.left),
      y: Math.round(rect.top),
      width: Math.round(rect.width),
      height: Math.round(rect.height),
    };
    if (
      !force &&
      this.lastReportedBounds &&
      Math.abs(this.lastReportedBounds.x - bounds.x) < 2 &&
      Math.abs(this.lastReportedBounds.y - bounds.y) < 2 &&
      Math.abs(this.lastReportedBounds.width - bounds.width) < 2 &&
      Math.abs(this.lastReportedBounds.height - bounds.height) < 2
    ) {
      return;
    }
    this.lastReportedBounds = bounds;
    this.callbacks.onBoundsChange?.(bounds);
  }

  private computeTargetMetrics(): {
    width: number;
    height: number;
    shoulder: number;
    radius: number;
  } {
    const m = this.state.mode;
    if (m === "resting") {
      return {
        width: ISLAND.restingWidth + 2 * ISLAND.restingShoulder,
        height: ISLAND.restingHeight,
        shoulder: ISLAND.restingShoulder,
        radius: ISLAND.restingRadius,
      };
    }
    if (m === "peek") {
      return {
        width: ISLAND.peekWidth + 2 * ISLAND.peekShoulder,
        height: ISLAND.peekHeight,
        shoulder: ISLAND.peekShoulder,
        radius: ISLAND.peekRadius,
      };
    }
    if (m === "notice") {
      const inner = this.measureContentSize();
      const bodyW = Math.max(
        ISLAND.compactMinWidth,
        Math.min(ISLAND.compactMaxWidth, Math.ceil(inner.width)),
      );
      const bodyH = Math.max(ISLAND.compactHeight, Math.ceil(inner.height));
      return {
        width: bodyW + 2 * ISLAND.compactShoulder,
        height: bodyH,
        shoulder: ISLAND.compactShoulder,
        radius: ISLAND.compactRadius,
      };
    }

    // Full card (listening, working, confirm, reply, typing)
    const inner = this.measureContentSize();
    return {
      width: ISLAND.cardWidth + 2 * ISLAND.shoulder,
      height: Math.max(ISLAND.headerHeight + 24, Math.ceil(inner.height)),
      shoulder: ISLAND.shoulder,
      radius: ISLAND.radius,
    };
  }

  private measureContentSize(): { width: number; height: number } {
    this.measureEl.replaceChildren();
    const clone = this.contentEl.cloneNode(true) as HTMLElement;
    this.measureEl.append(clone);
    const rect = clone.getBoundingClientRect();
    this.measureEl.replaceChildren();
    return { width: rect.width, height: rect.height };
  }

  private updateSpringTargets(): void {
    const t = this.computeTargetMetrics();
    this.widthSpring.target = t.width;
    this.heightSpring.target = t.height;
    this.shoulderSpring.target = t.shoulder;
    this.radiusSpring.target = t.radius;
  }

  private snapSprings(): void {
    const t = this.computeTargetMetrics();
    this.widthSpring = { value: t.width, velocity: 0, target: t.width };
    this.heightSpring = { value: t.height, velocity: 0, target: t.height };
    this.shoulderSpring = { value: t.shoulder, velocity: 0, target: t.shoulder };
    this.radiusSpring = { value: t.radius, velocity: 0, target: t.radius };
  }

  private makeEngineDot(size: number): HTMLSpanElement {
    const dot = document.createElement("span");
    dot.className = "engine-dot";
    dot.style.width = `${size}px`;
    dot.style.height = `${size}px`;
    dot.style.backgroundColor = ENGINE_META[this.state.engine].color;
    dot.setAttribute("aria-label", `Engine: ${ENGINE_META[this.state.engine].title}`);
    return dot;
  }

  private rebuildDOM(): void {
    this.contentEl.replaceChildren();
    const s = this.state;

    if (s.mode === "resting") {
      const row = document.createElement("div");
      row.className = "resting-row";
      row.setAttribute("role", "button");
      row.setAttribute("tabindex", "0");
      row.setAttribute("aria-label", "Zen pill resting. Hover or press Enter to wake.");

      const dot = document.createElement("span");
      dot.className = "resting-hint-dot";
      dot.style.backgroundColor = ENGINE_META[s.engine].color;
      row.append(dot);

      row.addEventListener("click", () => this.setState({ mode: "typing" }));
      row.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          this.setState({ mode: "typing" });
        }
      });
      this.contentEl.append(row);
      return;
    }

    if (s.mode === "peek") {
      this.mascot.setSize(ISLAND.peekMascot);
      const row = document.createElement("div");
      row.className = "peek-row";
      row.setAttribute("role", "button");
      row.setAttribute("tabindex", "0");
      row.setAttribute("aria-label", `Zen ready. Click to type, or hold ${s.talkKey} to talk.`);

      const left = document.createElement("div");
      left.className = "peek-left";
      left.append(this.mascot.canvas, this.makeEngineDot(5));

      const right = document.createElement("span");
      right.className = "peek-right";
      right.textContent = pixelDrawable(`HOLD ${s.talkKey}`);

      row.append(left, right);
      row.addEventListener("click", () => this.setState({ mode: "typing" }));
      row.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          this.setState({ mode: "typing" });
        }
      });
      this.contentEl.append(row);
      return;
    }

    if (s.mode === "notice") {
      this.mascot.setSize(ISLAND.compactMascot);
      const wrap = document.createElement("div");
      wrap.className = `compact-wrap${s.noticeDetail ? " has-detail" : ""}`;

      const textCol = document.createElement("div");
      textCol.className = "compact-text";

      const title = document.createElement("div");
      title.className = "compact-title";
      title.textContent = pixelDrawable(s.noticeText);
      textCol.append(title);

      if (s.noticeDetail) {
        const detail = document.createElement("div");
        detail.className = "compact-detail";
        detail.textContent = pixelDrawable(s.noticeDetail);
        textCol.append(detail);
      }

      wrap.append(this.mascot.canvas, textCol);

      if (s.noticeActionLabel) {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "chip-btn primary";
        btn.textContent = pixelDrawable(s.noticeActionLabel);
        btn.setAttribute("aria-label", s.noticeActionLabel);
        btn.addEventListener("click", () => this.callbacks.onAction?.("notice-action"));
        wrap.append(btn);
      } else if (s.noticeTone === "error") {
        const closeBtn = document.createElement("button");
        closeBtn.type = "button";
        closeBtn.className = "circle-close-btn";
        closeBtn.textContent = "×";
        closeBtn.title = "Dismiss";
        closeBtn.setAttribute("aria-label", "Dismiss error");
        closeBtn.addEventListener("click", () => this.setState({ mode: "resting" }));
        wrap.append(closeBtn);
      }

      this.contentEl.append(wrap);
      return;
    }

    // Full card states: listening, working, confirm, reply, typing
    this.mascot.setSize(ISLAND.mascot);
    const card = document.createElement("div");
    card.className = "card-wrap";

    const header = document.createElement("div");
    header.className = "card-header";

    const hLeft = document.createElement("div");
    hLeft.className = "card-header-left";
    hLeft.append(this.mascot.canvas, this.makeEngineDot(6));

    if (s.mode === "listening") {
      const marker = document.createElement("span");
      marker.className = "voice-marker";
      marker.innerHTML = `${MIC_ICON_SVG}<span>LISTEN</span>`;
      hLeft.append(marker);
    }

    const spacer = document.createElement("div");
    spacer.className = "card-header-spacer";

    const hRight = document.createElement("div");
    hRight.className = "card-header-right";

    if (s.mode === "listening") {
      hRight.append(this.waveform.canvas);
    } else if (s.mode === "working") {
      const clock = document.createElement("span");
      clock.className = "step-clock";
      clock.textContent = this.workingClockText();

      const stopBtn = document.createElement("button");
      stopBtn.type = "button";
      stopBtn.className = "stop-btn";
      stopBtn.title = "Stop (Esc)";
      stopBtn.setAttribute("aria-label", "Stop");
      const sq = document.createElement("span");
      sq.className = "stop-btn-square";
      stopBtn.append(sq);
      stopBtn.addEventListener("click", () => {
        this.callbacks.onAction?.("stop");
        this.setState({
          mode: "notice",
          noticeText: "Stopped",
          noticeDetail: "",
          noticeTone: "happy",
          noticeActionLabel: null,
        });
      });

      hRight.append(clock, stopBtn);
    } else if (s.mode === "confirm") {
      const status = document.createElement("span");
      status.className = "confirm-status";
      status.textContent = "CONFIRM";
      hRight.append(status);
    } else if (s.mode === "reply") {
      if (this.isHoveringPill) {
        const controls = document.createElement("div");
        controls.className = "reply-hover-controls";

        const copyBtn = document.createElement("button");
        copyBtn.type = "button";
        copyBtn.className = `icon-action-btn${this.copiedFeedback ? " copied" : ""}`;
        copyBtn.textContent = this.copiedFeedback ? "✓" : "⧉";
        copyBtn.title = this.copiedFeedback ? "Copied" : "Copy reply";
        copyBtn.setAttribute("aria-label", this.copiedFeedback ? "Copied" : "Copy reply");
        copyBtn.addEventListener("click", () => {
          navigator.clipboard?.writeText(s.replyText).catch(() => {});
          this.copiedFeedback = true;
          this.rebuildDOM();
          if (this.copyTimerId !== null) window.clearTimeout(this.copyTimerId);
          this.copyTimerId = window.setTimeout(() => {
            this.copyTimerId = null;
            this.copiedFeedback = false;
            if (this.state.mode === "reply") this.rebuildDOM();
          }, 1200);
        });

        const closeBtn = document.createElement("button");
        closeBtn.type = "button";
        closeBtn.className = "icon-action-btn";
        closeBtn.textContent = s.isSpeaking ? "■" : "×";
        closeBtn.title = s.isSpeaking ? "Stop speaking" : "Close";
        closeBtn.setAttribute("aria-label", s.isSpeaking ? "Stop speaking" : "Close reply");
        closeBtn.addEventListener("click", () => this.setState({ mode: "resting" }));

        controls.append(copyBtn, closeBtn);
        hRight.append(controls);
      } else if (s.replyContext) {
        const ctx = document.createElement("span");
        ctx.className = "reply-context";
        ctx.textContent = pixelDrawable(s.replyContext);
        hRight.append(ctx);
      }
    } else if (s.mode === "typing") {
      const closeBtn = document.createElement("button");
      closeBtn.type = "button";
      closeBtn.className = "circle-close-btn";
      closeBtn.textContent = "×";
      closeBtn.title = "Close (Esc)";
      closeBtn.setAttribute("aria-label", "Close input");
      closeBtn.addEventListener("click", () => this.setState({ mode: "resting" }));
      hRight.append(closeBtn);
    }

    header.append(hLeft, spacer, hRight);
    card.append(header);

    // Body per card mode
    const body = document.createElement("div");
    body.className = "card-body";

    if (s.mode === "listening") {
      const tr = document.createElement("div");
      const hasWords = s.transcript.trim().length > 0;
      tr.className = `transcript-text${hasWords ? "" : " is-placeholder"}`;
      tr.textContent = pixelDrawable(hasWords ? s.transcript : "Go ahead, I'm listening");

      const footer = document.createElement("div");
      footer.className = "card-footer";
      const hint = document.createElement("span");
      hint.className = "footer-hint";
      hint.textContent = s.isHoldingTalkKey ? "Release to send" : "Pause to send · Esc cancels";
      footer.append(hint);

      body.append(tr, footer);
    } else if (s.mode === "working") {
      const main = document.createElement("p");
      main.className = "main-text";
      main.textContent = pixelDrawable(s.stepText);

      const sec = document.createElement("div");
      sec.className = "secondary-text";
      sec.textContent = pixelDrawable(
        s.stepHistory.length > 0 ? s.stepHistory.slice(-2).join(" · ") : "Thinking...",
      );

      body.append(main, sec);
    } else if (s.mode === "confirm") {
      const main = document.createElement("p");
      main.className = "main-text";
      main.textContent = pixelDrawable(s.confirmTitle);
      body.append(main);

      if (s.confirmDetail) {
        const detail = document.createElement("div");
        detail.className = "confirm-detail";
        detail.textContent = s.confirmDetail;
        body.append(detail);
      }

      const actions = document.createElement("div");
      actions.className = "confirm-actions";

      const skipBtn = document.createElement("button");
      skipBtn.type = "button";
      skipBtn.className = "island-btn secondary";
      skipBtn.textContent = "Skip";
      skipBtn.setAttribute("aria-label", "Skip this action");
      skipBtn.addEventListener("click", () => {
        this.callbacks.onAction?.("confirm-skip");
        this.setState({ mode: "notice", noticeText: "Skipped", noticeDetail: "", noticeTone: "happy", noticeActionLabel: null });
      });

      const allowBtn = document.createElement("button");
      allowBtn.type = "button";
      allowBtn.className = "island-btn primary";
      allowBtn.textContent = "Allow";
      allowBtn.setAttribute("aria-label", "Allow this action");
      allowBtn.addEventListener("click", () => {
        this.callbacks.onAction?.("confirm-allow");
        this.setState({ mode: "working", stepText: "Moving 14 files to Recycle Bin...", stepCount: 1, elapsedSeconds: 0 });
      });

      actions.append(skipBtn, allowBtn);
      body.append(actions);
    } else if (s.mode === "reply") {
      const scroll = document.createElement("div");
      scroll.className = "reply-scroll";
      scroll.setAttribute("tabindex", "0");
      scroll.setAttribute("aria-label", "Zen reply text");
      renderReplyMarkdownLite(scroll, s.replyText);
      body.append(scroll);

      // Check after mount whether reply exceeds maxHeight (320px) so we show the bottom fade mask
      queueMicrotask(() => {
        if (scroll.scrollHeight > ISLAND.replyMaxHeight + 1) {
          scroll.classList.add("is-overflowing");
        }
      });
    } else if (s.mode === "typing") {
      const row = document.createElement("form");
      row.className = "composer-row";
      row.addEventListener("submit", (e) => {
        e.preventDefault();
        const msg = input.value.trim();
        if (!msg) return;
        this.callbacks.onAction?.("send", msg);
        this.setState({
          mode: "working",
          stepText: `Working on "${msg}"...`,
          stepHistory: [],
          stepCount: 1,
          elapsedSeconds: 0,
          composerText: "",
        });
      });

      const input = document.createElement("input");
      input.type = "text";
      input.className = "composer-input";
      input.placeholder = "Ask Zen anything...";
      input.value = s.composerText;
      input.setAttribute("aria-label", "Ask Zen anything");
      input.addEventListener("input", () => {
        this.state.composerText = input.value;
        sendBtn.disabled = input.value.trim().length === 0;
      });

      const sendBtn = document.createElement("button");
      sendBtn.type = "submit";
      sendBtn.className = "composer-send";
      sendBtn.textContent = "↑";
      sendBtn.disabled = s.composerText.trim().length === 0;
      sendBtn.setAttribute("aria-label", "Send message to Zen");

      row.append(input, sendBtn);
      body.append(row);

      queueMicrotask(() => input.focus());
    }

    card.append(body);
    this.contentEl.append(card);
  }
}

export { ZEN_COLOR };
