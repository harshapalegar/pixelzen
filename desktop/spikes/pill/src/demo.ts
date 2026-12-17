import { LONG_REPLY_SAMPLE, PillState } from "./pill-state";
import { PillView } from "./pill-view";
import { ALL_ZEN_MOODS, ZenMood } from "./zen-rig";
import { ZenMascotCanvas } from "./zen-mascot";

interface StatePreset {
  id: string;
  label: string;
  patch: Partial<PillState>;
}

const SHORT_REPLY =
  "Your Q4 report covers three headline changes:\n\n- Revenue grew 18% quarter over quarter to $4.2M.\n- Support response time dropped from 14m to 6m.\n- Two regional rollouts moved from January to February.";

export const DEMO_PRESETS: readonly StatePreset[] = [
  { id: "resting", label: "Resting", patch: { mode: "resting", moodOverride: null } },
  { id: "peek", label: "Peek", patch: { mode: "peek", moodOverride: null } },
  {
    id: "listening",
    label: "Listening",
    patch: {
      mode: "listening",
      moodOverride: null,
      level: 0.56,
      transcript: "Move all screenshots on my Desktop into a Screenshots folder",
      isHoldingTalkKey: true,
    },
  },
  {
    id: "working",
    label: "Working",
    patch: {
      mode: "working",
      moodOverride: null,
      stepText: "Moving 14 screenshots into Desktop\\Screenshots...",
      stepHistory: ["Listed Desktop (14 PNGs)", "Created Screenshots folder"],
      stepCount: 3,
      elapsedSeconds: 6,
      isActingOnScreen: true,
    },
  },
  {
    id: "confirm",
    label: "Confirm",
    patch: {
      mode: "confirm",
      moodOverride: null,
      confirmTitle: "Zen wants to move 14 files to the Recycle Bin",
      confirmDetail:
        "Desktop\\Screenshot *.png\n14 files · 28.4 MB total (recoverable in Recycle Bin)",
    },
  },
  {
    id: "reply",
    label: "Reply",
    patch: {
      mode: "reply",
      moodOverride: null,
      replyContext: "Summarise my last Downloads PDF",
      replyText: SHORT_REPLY,
      isSpeaking: true,
      level: 0.45,
    },
  },
  {
    id: "reply-long",
    label: "Reply (Scroll)",
    patch: {
      mode: "reply",
      moodOverride: null,
      replyContext: "Break down Q4 regions & action items",
      replyText: LONG_REPLY_SAMPLE,
      isSpeaking: false,
      level: 0,
    },
  },
  {
    id: "notice",
    label: "Notice",
    patch: {
      mode: "notice",
      moodOverride: null,
      noticeText: "Stopped",
      noticeDetail: "",
      noticeTone: "happy",
      noticeActionLabel: null,
    },
  },
  {
    id: "error",
    label: "Error",
    patch: {
      mode: "notice",
      moodOverride: null,
      noticeText: "Microphone access needed",
      noticeDetail: "Allow PixelZen in System Privacy Settings to talk to Zen.",
      noticeTone: "error",
      noticeActionLabel: "Fix",
    },
  },
  {
    id: "typing",
    label: "Type",
    patch: {
      mode: "typing",
      moodOverride: null,
      composerText: "",
    },
  },
];

export function applyPresetById(view: PillView, id: string, instant = false): boolean {
  const preset = DEMO_PRESETS.find((p) => p.id === id);
  if (!preset) return false;
  view.setState(preset.patch, { instant });
  return true;
}

export function mountDemoUI(
  root: HTMLElement,
  view: PillView,
  opts: { showGallery?: boolean; hideDock?: boolean; lightBackdrop?: boolean; initialPreset?: string } = {},
): void {
  document.body.classList.add("demo-mode");
  if (opts.lightBackdrop) document.body.classList.add("demo-light");

  // Optional 9-mood gallery strip showing every Zen mood side-by-side
  let galleryEl: HTMLDivElement | null = null;
  let galleryCanvases: Array<{ mood: ZenMood; canvas: ZenMascotCanvas }> = [];

  function buildGallery(): HTMLDivElement {
    const strip = document.createElement("div");
    strip.className = "demo-mood-strip";
    strip.setAttribute("role", "region");
    strip.setAttribute("aria-label", "All Zen mascot moods");
    galleryCanvases = [];

    for (const mood of ALL_ZEN_MOODS) {
      const cell = document.createElement("button");
      cell.type = "button";
      cell.className = "demo-mood-cell";
      cell.setAttribute("aria-label", `Preview mood ${mood}`);

      const mascot = new ZenMascotCanvas(60, 10 + ALL_ZEN_MOODS.indexOf(mood));
      mascot.setMood(mood, 2.4);
      mascot.setLevel(mood === "speak" ? 0.55 : mood === "listen" ? 0.65 : 0);
      mascot.setFrozenTime(view.getState().frozenTime);
      mascot.render(view.getState().frozenTime ?? 2.4, false);
      galleryCanvases.push({ mood, canvas: mascot });

      const label = document.createElement("span");
      label.textContent = mood;

      cell.append(mascot.canvas, label);
      cell.addEventListener("click", () => {
        view.setState({
          mode: mood === "sleep" ? "notice" : "reply",
          moodOverride: mood,
          isSpeaking: mood === "speak",
          level: mood === "speak" || mood === "listen" ? 0.55 : 0,
          replyContext: `Mood preview · ${mood}`,
          replyText: `Zen is showing the "${mood}" mood.`,
          noticeText: `Mood · ${mood}`,
          noticeDetail: "",
          noticeTone: "happy",
          noticeActionLabel: null,
        });
      });
      strip.append(cell);
    }
    return strip;
  }

  if (opts.showGallery) {
    galleryEl = buildGallery();
    root.append(galleryEl);
  }

  if (opts.hideDock) return;

  const dock = document.createElement("div");
  dock.className = "demo-dock";
  dock.setAttribute("role", "toolbar");
  dock.setAttribute("aria-label", "Pill demo controls");

  // Row 1: Pill States
  const stateRow = document.createElement("div");
  stateRow.className = "demo-row";
  const stateLabel = document.createElement("span");
  stateLabel.className = "demo-group-label";
  stateLabel.textContent = "States";
  stateRow.append(stateLabel);

  const stateButtons = new Map<string, HTMLButtonElement>();
  let activePresetId = opts.initialPreset ?? "resting";

  const refreshActiveButtons = () => {
    for (const [id, btn] of stateButtons) {
      btn.classList.toggle("is-active", id === activePresetId);
    }
  };

  for (const preset of DEMO_PRESETS) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "demo-btn";
    btn.textContent = preset.label;
    btn.addEventListener("click", () => {
      activePresetId = preset.id;
      view.setState(preset.patch);
      refreshActiveButtons();
    });
    stateButtons.set(preset.id, btn);
    stateRow.append(btn);
  }

  // Row 2: Moods + Audio Level + Engine + Toggles
  const moodRow = document.createElement("div");
  moodRow.className = "demo-row";
  const moodLabel = document.createElement("span");
  moodLabel.className = "demo-group-label";
  moodLabel.textContent = "Moods";
  moodRow.append(moodLabel);

  for (const mood of ALL_ZEN_MOODS) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "demo-btn";
    btn.textContent = mood;
    btn.addEventListener("click", () => {
      const cur = view.getState();
      view.setState({
        mode: cur.mode === "resting" ? "listening" : cur.mode,
        moodOverride: mood,
        isSpeaking: mood === "speak",
      });
    });
    moodRow.append(btn);
  }

  // Row 3: Controls (Level slider, Engine, Reduced Motion, Blink, Backdrop, Mood Grid)
  const ctrlRow = document.createElement("div");
  ctrlRow.className = "demo-row";
  const ctrlLabel = document.createElement("span");
  ctrlLabel.className = "demo-group-label";
  ctrlLabel.textContent = "Tweak";
  ctrlRow.append(ctrlLabel);

  const engineBtn = document.createElement("button");
  engineBtn.type = "button";
  engineBtn.className = "demo-btn";
  const syncEngineBtn = () => {
    engineBtn.textContent =
      view.getState().engine === "claude" ? "Engine: Claude (Amber)" : "Engine: ChatGPT (Mint)";
  };
  syncEngineBtn();
  engineBtn.addEventListener("click", () => {
    view.setState({ engine: view.getState().engine === "claude" ? "codex" : "claude" });
    syncEngineBtn();
  });

  const motionBtn = document.createElement("button");
  motionBtn.type = "button";
  motionBtn.className = "demo-btn";
  const syncMotionBtn = () => {
    motionBtn.textContent = view.getState().reducedMotion ? "Motion: Reduced" : "Motion: Full";
    motionBtn.classList.toggle("is-active", view.getState().reducedMotion);
  };
  syncMotionBtn();
  motionBtn.addEventListener("click", () => {
    view.setState({ reducedMotion: !view.getState().reducedMotion });
    syncMotionBtn();
  });

  const blinkBtn = document.createElement("button");
  blinkBtn.type = "button";
  blinkBtn.className = "demo-btn";
  blinkBtn.textContent = "Blink";
  blinkBtn.addEventListener("click", () => {
    view.setState({ blinkOverride: "closed" });
    window.setTimeout(() => view.setState({ blinkOverride: null }), 140);
  });

  const bgBtn = document.createElement("button");
  bgBtn.type = "button";
  bgBtn.className = "demo-btn";
  bgBtn.textContent = "Light / Dark BG";
  bgBtn.addEventListener("click", () => {
    document.body.classList.toggle("demo-light");
  });

  const gridBtn = document.createElement("button");
  gridBtn.type = "button";
  gridBtn.className = "demo-btn";
  gridBtn.textContent = "Mood Strip";
  gridBtn.addEventListener("click", () => {
    if (galleryEl) {
      galleryEl.remove();
      galleryEl = null;
      gridBtn.classList.remove("is-active");
    } else {
      galleryEl = buildGallery();
      root.append(galleryEl);
      gridBtn.classList.add("is-active");
    }
  });

  const levelWrap = document.createElement("label");
  levelWrap.className = "demo-slider-wrap";
  levelWrap.textContent = "Voice ";
  const slider = document.createElement("input");
  slider.type = "range";
  slider.min = "0";
  slider.max = "100";
  slider.value = String(Math.round(view.getState().level * 100));
  slider.setAttribute("aria-label", "Simulated audio level");
  slider.addEventListener("input", () => {
    const level = Number(slider.value) / 100;
    view.setState({ level });
    for (const item of galleryCanvases) {
      if (item.mood === "speak" || item.mood === "listen") {
        item.canvas.setLevel(level);
        item.canvas.render(2.4, false);
      }
    }
  });
  levelWrap.append(slider);

  ctrlRow.append(engineBtn, motionBtn, blinkBtn, bgBtn, gridBtn, levelWrap);
  dock.append(stateRow, moodRow, ctrlRow);
  root.append(dock);
  refreshActiveButtons();
}
