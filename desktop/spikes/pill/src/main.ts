import "./styles.css";
import { applyPresetById, mountDemoUI } from "./demo";
import { defaultPillState, PillState } from "./pill-state";
import { PillBounds, PillView } from "./pill-view";
import { ZenMood } from "./zen-rig";

interface TauriCommandPayload {
  seq?: number;
  preset?: string;
  patch?: Partial<PillState>;
  instant?: boolean;
  measure_paint?: boolean;
  query_idle?: boolean;
}

declare global {
  interface Window {
    __TAURI_INTERNALS__?: unknown;
    __ZEN_PILL__?: {
      view: PillView;
      applyPreset: (id: string, instant?: boolean) => boolean;
      getIdleTelemetry: () => ReturnType<PillView["getIdleTelemetry"]>;
    };
  }
}

const isTauriRuntime = () => typeof window.__TAURI_INTERNALS__ !== "undefined";

async function tauriInvoke<T>(cmd: string, args?: Record<string, unknown>): Promise<T | null> {
  if (!isTauriRuntime()) return null;
  const { invoke } = await import("@tauri-apps/api/core");
  return invoke<T>(cmd, args);
}

async function boot(): Promise<void> {
  const app = document.getElementById("app");
  if (!app) throw new Error("#app container missing");

  const params = new URLSearchParams(window.location.search);
  const isDemo = params.has("demo") || !isTauriRuntime();
  const initialState = defaultPillState();

  if (params.has("frozen")) {
    const parsed = Number(params.get("frozen"));
    initialState.frozenTime = Number.isFinite(parsed) ? parsed : 2.4;
  }
  if (params.get("reduced") === "1") {
    initialState.reducedMotion = true;
  }
  if (params.get("engine") === "codex") {
    initialState.engine = "codex";
  }

  const view = new PillView(app, initialState, {
    onBoundsChange: (bounds: PillBounds) => {
      void tauriInvoke("set_pill_bounds", { bounds });
    },
    onFocusChange: (wantsFocus: boolean) => {
      void tauriInvoke("set_pill_focusable", { focusable: wantsFocus });
    },
    onAction: (action: string, payload?: string) => {
      void tauriInvoke("pill_action", { action, payload: payload ?? null });
    },
  });

  window.__ZEN_PILL__ = {
    view,
    applyPreset: (id, instant) => applyPresetById(view, id, instant),
    getIdleTelemetry: () => view.getIdleTelemetry(),
  };

  const initialPreset = params.get("state");
  if (initialPreset) {
    applyPresetById(view, initialPreset, params.has("frozen"));
  }
  const initialMood = params.get("mood") as ZenMood | null;
  if (initialMood) {
    view.setState({ moodOverride: initialMood }, { instant: params.has("frozen") });
  }
  if (params.get("blink") === "closed" || params.get("blink") === "half") {
    view.setState({ blinkOverride: params.get("blink") as "closed" | "half" }, { instant: true });
  }

  // Respect live OS reduced-motion changes
  const mq = window.matchMedia?.("(prefers-reduced-motion: reduce)");
  mq?.addEventListener?.("change", (ev) => {
    view.setState({ reducedMotion: ev.matches });
  });

  if (isDemo) {
    mountDemoUI(app, view, {
      showGallery: params.get("gallery") === "1",
      hideDock: params.get("hudonly") === "1",
      lightBackdrop: params.get("bg") === "light",
      initialPreset: initialPreset ?? "resting",
    });
  }

  if (isTauriRuntime()) {
    const { listen } = await import("@tauri-apps/api/event");

    await listen<boolean>("pill:hover", (event) => {
      view.setHover(Boolean(event.payload));
    });

    await listen<TauriCommandPayload>("pill:command", async (event) => {
      const cmd = event.payload;
      if (cmd.query_idle) {
        const telemetry = view.getIdleTelemetry();
        await tauriInvoke("selftest_idle_report", {
          seq: cmd.seq ?? 0,
          telemetry,
        });
        return;
      }

      if (cmd.preset) {
        applyPresetById(view, cmd.preset, Boolean(cmd.instant));
      }
      if (cmd.patch) {
        view.setState(cmd.patch, { instant: Boolean(cmd.instant) });
      }

      if (cmd.measure_paint) {
        await view.waitForNextPaint();
        await tauriInvoke("selftest_painted", { seq: cmd.seq ?? 0 });
      }
    });

    // Wait for fonts + first resting paint, then announce warm webview ready to Rust
    if (document.fonts?.ready) {
      await document.fonts.ready;
    }
    const painted = await Promise.race([
      view.waitForNextPaint().then(() => true),
      new Promise<boolean>((done) => setTimeout(() => done(false), 1000)),
    ]);
    await tauriInvoke("pill_ready", { painted });
  }
}

const report = (message: string) => void tauriInvoke("pill_log", { message }).catch(() => {});
window.addEventListener("error", (e) => report(`error: ${e.message} at ${e.filename}:${e.lineno}`));
window.addEventListener("unhandledrejection", (e) => report(`unhandled: ${String(e.reason)}`));
boot().catch((e) => report(`boot failed: ${e instanceof Error ? e.stack ?? e.message : String(e)}`));
