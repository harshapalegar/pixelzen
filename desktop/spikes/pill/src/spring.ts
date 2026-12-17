// Analytical damped spring matching SwiftUI's .spring(response:dampingFraction:).
// Reference parameters from notch-shape.swift, notch-island.swift and hud.swift:
//   open:        response 0.46, dampingFraction 0.80  (quick, touch of overshoot)
//   close:       response 0.30, dampingFraction 1.00  (critically damped, no bounce)
//   restingPeek: response 0.42, dampingFraction 0.82
//   phaseSwitch: response 0.36, dampingFraction 0.86

export interface SpringSpec {
  response: number;
  dampingFraction: number;
}

export const SPRINGS = {
  open: { response: 0.46, dampingFraction: 0.80 } as SpringSpec,
  close: { response: 0.30, dampingFraction: 1.00 } as SpringSpec,
  restingPeek: { response: 0.42, dampingFraction: 0.82 } as SpringSpec,
  phaseSwitch: { response: 0.36, dampingFraction: 0.86 } as SpringSpec,
} as const;

export interface SpringValue {
  value: number;
  velocity: number;
  target: number;
}

export function stepSpring(
  state: SpringValue,
  dt: number,
  spec: SpringSpec,
): { settled: boolean } {
  const clampedDt = Math.min(Math.max(dt, 0.001), 0.05);
  const omega = (2 * Math.PI) / Math.max(0.05, spec.response);
  const zeta = Math.max(0.1, spec.dampingFraction);

  const x0 = state.value - state.target;
  const v0 = state.velocity;

  let x: number;
  let v: number;

  if (zeta < 1 - 1e-4) {
    // Underdamped
    const omegaD = omega * Math.sqrt(1 - zeta * zeta);
    const decay = Math.exp(-zeta * omega * clampedDt);
    const cos = Math.cos(omegaD * clampedDt);
    const sin = Math.sin(omegaD * clampedDt);
    const b = (v0 + zeta * omega * x0) / omegaD;
    x = decay * (x0 * cos + b * sin);
    v = decay * ((b * omegaD - zeta * omega * x0) * cos - (x0 * omegaD + zeta * omega * b) * sin);
  } else if (zeta > 1 + 1e-4) {
    // Overdamped
    const root = omega * Math.sqrt(zeta * zeta - 1);
    const r1 = -zeta * omega + root;
    const r2 = -zeta * omega - root;
    const c1 = (v0 - r2 * x0) / (r1 - r2);
    const c2 = x0 - c1;
    const e1 = Math.exp(r1 * clampedDt);
    const e2 = Math.exp(r2 * clampedDt);
    x = c1 * e1 + c2 * e2;
    v = c1 * r1 * e1 + c2 * r2 * e2;
  } else {
    // Critically damped (zeta == 1)
    const decay = Math.exp(-omega * clampedDt);
    const c1 = x0;
    const c2 = v0 + omega * x0;
    x = decay * (c1 + c2 * clampedDt);
    v = decay * (c2 - omega * (c1 + c2 * clampedDt));
  }

  state.value = state.target + x;
  state.velocity = v;

  if (Math.abs(x) < 0.15 && Math.abs(v) < 0.5) {
    state.value = state.target;
    state.velocity = 0;
    return { settled: true };
  }
  return { settled: false };
}
