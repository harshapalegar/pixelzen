// Exact port of src/swift/notch/notch-shape.swift.
// Generates an SVG path flush with the top edge (y = 0) that flares smoothly into the top
// of the screen with two concave quarter-circle shoulders, straight vertical sides, and
// rounded bottom corners.

export function notchShapePath(
  width: number,
  height: number,
  shoulder: number,
  bottomRadius: number,
): string {
  if (width <= 0 || height <= 0) return "";

  const s = Math.max(0, Math.min(shoulder, width / 4, height / 2));
  const bodyMinX = s;
  const bodyMaxX = width - s;
  const b = Math.max(0, Math.min(bottomRadius, (bodyMaxX - bodyMinX) / 2, height - s));

  const n = (v: number) => v.toFixed(2);

  // Move to top-left (0, 0)
  // Left concave shoulder: quarter circle centered at (0, s) with radius s from (0, 0) to (s, s), sweep=1 (CW in SVG y-down)
  // Vertical down left side to (s, height - b)
  // Bottom-left rounded corner: centered at (s + b, height - b) from (s, height - b) to (s + b, height), sweep=0 (CCW in SVG y-down)
  // Bottom horizontal line to (bodyMaxX - b, height)
  // Bottom-right rounded corner: centered at (bodyMaxX - b, height - b) to (bodyMaxX, height - b), sweep=0 (CCW)
  // Vertical up right side to (bodyMaxX, s)
  // Right concave shoulder: quarter circle centered at (width, s) from (bodyMaxX, s) to (width, 0), sweep=1 (CW)
  return [
    `M 0 0`,
    s > 0.01 ? `A ${n(s)} ${n(s)} 0 0 1 ${n(bodyMinX)} ${n(s)}` : `L ${n(bodyMinX)} 0`,
    `L ${n(bodyMinX)} ${n(height - b)}`,
    b > 0.01 ? `A ${n(b)} ${n(b)} 0 0 0 ${n(bodyMinX + b)} ${n(height)}` : `L ${n(bodyMinX)} ${n(height)}`,
    `L ${n(bodyMaxX - b)} ${n(height)}`,
    b > 0.01 ? `A ${n(b)} ${n(b)} 0 0 0 ${n(bodyMaxX)} ${n(height - b)}` : `L ${n(bodyMaxX)} ${n(height)}`,
    `L ${n(bodyMaxX)} ${n(s)}`,
    s > 0.01 ? `A ${n(s)} ${n(s)} 0 0 1 ${n(width)} 0` : `L ${n(width)} 0`,
    `Z`,
  ].join(" ");
}
