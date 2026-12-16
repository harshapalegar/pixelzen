import CoreGraphics
import Foundation

/// Padded transparent stage around Desktop Zen so hops, tilts, squash-and-stretch, and floating pixel props
/// (Zzz, hearts, dizzy stars, confetti) never clip against the window bounds, while keeping Zen's logical
/// body frame exact for hit-testing, hover bars, bubbles, and click tests.
enum PetStage {
	static let paddingRatio: CGFloat = 1.48
	static let bottomInsetRatio: CGFloat = 0.08

	static func panelSize(for bodySize: CGFloat) -> CGFloat {
		(bodySize * paddingRatio).rounded()
	}

	static func bodyInsets(for bodySize: CGFloat) -> (x: CGFloat, bottom: CGFloat) {
		let panel = panelSize(for: bodySize)
		return (x: (panel - bodySize) / 2, bottom: (bodySize * bottomInsetRatio).rounded())
	}

	/// The logical `bodySize × bodySize` rect inside `panelFrame` (AppKit bottom-left screen coordinates).
	static func bodyFrame(fromPanel panelFrame: CGRect, bodySize: CGFloat) -> CGRect {
		let insets = bodyInsets(for: bodySize)
		return CGRect(
			x: panelFrame.minX + insets.x,
			y: panelFrame.minY + insets.bottom,
			width: bodySize,
			height: bodySize)
	}

	/// The panel's screen origin that places Zen's body at `bodyOrigin`.
	static func panelOrigin(forBodyOrigin bodyOrigin: CGPoint, bodySize: CGFloat) -> CGPoint {
		let insets = bodyInsets(for: bodySize)
		return CGPoint(x: bodyOrigin.x - insets.x, y: bodyOrigin.y - insets.bottom)
	}

	/// Maps a point in panel-local coordinates (bottom-left origin) into body-local coordinates (0...bodySize).
	static func bodyLocalPoint(fromPanelLocal point: CGPoint, bodySize: CGFloat) -> CGPoint {
		let insets = bodyInsets(for: bodySize)
		return CGPoint(x: point.x - insets.x, y: point.y - insets.bottom)
	}
}

/// Critically damped spring glide + parabolic hop arc + velocity-driven drag pendulum.
/// Pure value type so every trajectory, interruption, and settle condition is unit-tested deterministically.
struct PetMotionEngine {
	var bodyOrigin = CGPoint.zero
	var velocity = CGVector.zero
	var target: CGPoint?
	var elevation: CGFloat = 0
	var tilt: Double = 0
	var tiltVelocity: Double = 0
	var isDragging = false
	/// Incremented when Zen lands from a hop or drop to fire a tactile squash impulse.
	private(set) var landedPulseCount = 0

	private var arcStart = CGPoint.zero
	private var arcDistance: CGFloat = 0
	private var arcHeight: CGFloat = 0
	private var dragTargetTilt: Double = 0
	private var hopElapsed: Double?
	private var hopCount = 0
	private static let hopDuration = 0.36

	/// Starts or retargets a smooth spring glide, optionally adding a parabolic hop arc for longer window jumps.
	mutating func glide(
		from current: CGPoint, to end: CGPoint, withArc: Bool = false, isReducedMotion: Bool = false
	) {
		guard target != end else { return }
		if target == nil && hypot(end.x - current.x, end.y - current.y) < 0.5 { return }
		if target == nil {
			bodyOrigin = current
			velocity = .zero
		}
		target = end
		let dist = hypot(end.x - bodyOrigin.x, end.y - bodyOrigin.y)
		if withArc, !isReducedMotion, dist >= 90 {
			arcStart = bodyOrigin
			arcDistance = dist
			arcHeight = min(34, dist * 0.14)
		} else {
			arcHeight = 0
			arcDistance = 0
		}
	}

	mutating func hop(from current: CGPoint, double: Bool) {
		reset()
		bodyOrigin = current
		hopElapsed = 0
		hopCount = double ? 2 : 1
	}

	/// Begins dragging Zen: cancels any active glide/hop so it never snaps back.
	mutating func beginDrag(at current: CGPoint) {
		isDragging = true
		bodyOrigin = current
		target = nil
		velocity = .zero
		arcHeight = 0
		arcDistance = 0
		elevation = 0
		hopElapsed = nil
		dragTargetTilt = 0
	}

	/// Feeds horizontal drag movement into Zen's dangling pendulum tilt.
	mutating func dragMoved(to newOrigin: CGPoint, dx: CGFloat, dt: Double) {
		bodyOrigin = newOrigin
		let clampedDt = max(0.008, min(0.1, dt))
		let speed = Double(dx) / clampedDt
		// Dangle gently opposite the hand's acceleration (bottom trails behind top).
		let desired = max(-14, min(14, -speed / 65))
		dragTargetTilt += (desired - dragTargetTilt) * 0.45
	}

	/// Ends a drag: lets the pendulum spring back to upright and fires a landing squash.
	mutating func endDrag() {
		isDragging = false
		dragTargetTilt = 0
		landedPulseCount += 1
	}

	/// Stops all motion immediately (used when hiding/disabling the pet).
	mutating func reset() {
		target = nil
		velocity = .zero
		arcHeight = 0
		arcDistance = 0
		elevation = 0
		hopElapsed = nil
		tilt = 0
		tiltVelocity = 0
		dragTargetTilt = 0
		isDragging = false
	}

	/// Advances one frame. Returns `true` while motion or tilt is still settling (keep display link alive).
	@discardableResult
	mutating func step(dt rawDt: Double, curiosityTilt: Double = 0) -> Bool {
		let dt = min(1.0 / 30, max(1.0 / 240, rawDt))
		var moving = false

		if let dest = target, !isDragging {
			let omega = 2 * Double.pi / 0.62
			let dx = Double(dest.x - bodyOrigin.x)
			let dy = Double(dest.y - bodyOrigin.y)
			let ax = omega * omega * dx - 2 * omega * Double(velocity.dx)
			let ay = omega * omega * dy - 2 * omega * Double(velocity.dy)
			velocity.dx += CGFloat(ax * dt)
			velocity.dy += CGFloat(ay * dt)
			bodyOrigin.x += velocity.dx * CGFloat(dt)
			bodyOrigin.y += velocity.dy * CGFloat(dt)

			let remaining = hypot(dest.x - bodyOrigin.x, dest.y - bodyOrigin.y)
			let speed = hypot(velocity.dx, velocity.dy)
			if arcHeight > 0, arcDistance > 1 {
				let traveled = hypot(bodyOrigin.x - arcStart.x, bodyOrigin.y - arcStart.y)
				let u = max(0, min(1, traveled / arcDistance))
				elevation = sin(u * .pi) * arcHeight
			} else {
				elevation = 0
			}

			if remaining < 0.35, speed < 4 {
				let wasArc = arcHeight > 0
				bodyOrigin = dest
				velocity = .zero
				target = nil
				arcHeight = 0
				arcDistance = 0
				elevation = 0
				if wasArc { landedPulseCount += 1 }
			} else {
				moving = true
			}
		} else if let elapsed = hopElapsed {
			let duration = Self.hopDuration
			let next = elapsed + dt
			if Int(next / duration) > Int(elapsed / duration) { landedPulseCount += 1 }
			if next >= Double(hopCount) * duration {
				hopElapsed = nil
				elevation = 0
			} else {
				hopElapsed = next
				let phase = next.truncatingRemainder(dividingBy: duration) / duration
				elevation = CGFloat(4 * phase * (1 - phase)) * (next < duration ? 15 : 11)
				moving = true
			}
		} else if elevation > 0.1 {
			elevation *= CGFloat(max(0, 1 - dt * 14))
			if elevation < 0.1 { elevation = 0 } else { moving = true }
		}

		// Damped spring for tilt (pendulum while dragging, velocity lean while gliding, upright/curiosity at rest).
		let desiredTilt: Double
		if isDragging {
			desiredTilt = dragTargetTilt
			// Decay drag target toward upright when pointer pauses mid-drag.
			dragTargetTilt *= max(0, 1 - dt * 10)
		} else if moving {
			desiredTilt = Double(min(6, max(-6, velocity.dx / 60)))
		} else {
			desiredTilt = curiosityTilt
		}

		let tiltOmega = 16.0
		let tiltDamping = 0.72
		let tiltAcc = tiltOmega * tiltOmega * (desiredTilt - tilt) - 2 * tiltDamping * tiltOmega * tiltVelocity
		tiltVelocity += tiltAcc * dt
		tilt += tiltVelocity * dt

		let hasDragTilt = isDragging && abs(dragTargetTilt) >= 0.08
		if !moving, !hasDragTilt, abs(desiredTilt - tilt) < 0.08, abs(tiltVelocity) < 0.4 {
			tilt = desiredTilt
			tiltVelocity = 0
		} else if hasDragTilt || abs(desiredTilt - tilt) >= 0.08 || abs(tiltVelocity) >= 0.4 {
			moving = true
		}

		return moving
	}
}

/// Detects when Desktop Zen is dragged up into the screen's notch / camera-island docking zone.
enum NotchDockDetector {
	struct State: Equatable {
		let isInZone: Bool
		/// 0 outside the zone, ramping smoothly to 1 right against the notch.
		let pull: CGFloat
	}

	static func evaluate(pointer: CGPoint, screenFrame: CGRect, notch: NotchGeometry) -> State {
		guard pointer.x >= screenFrame.minX, pointer.x <= screenFrame.maxX else {
			return State(isInZone: false, pull: 0)
		}
		let topDist = screenFrame.maxY - pointer.y
		let zoneHeight = max(notch.rect.height + 26, 58)
		let horizDist = abs(pointer.x - notch.rect.midX)
		let zoneHalfWidth = notch.rect.width / 2 + 80
		guard topDist >= -10, topDist <= zoneHeight, horizDist <= zoneHalfWidth else {
			return State(isInZone: false, pull: 0)
		}
		let verticalPull = max(0, min(1, 1 - max(0, topDist) / zoneHeight))
		let horizPull = max(0, min(1, 1 - horizDist / zoneHalfWidth))
		return State(isInZone: true, pull: max(0.15, verticalPull * 0.7 + horizPull * 0.3))
	}
}

/// Tracks playful tactile gestures on Desktop Zen: gentle petting (blush + hearts) and fast shaking (dizzy + stars).
struct PetInteractionTracker {
	private var lastHoverX: CGFloat?
	private var lastHoverDir: CGFloat = 0
	private var petReversals: [Date] = []
	private var pettedUntil = Date.distantPast
	private var petCooldownUntil = Date.distantPast

	private var lastDragDir: CGFloat = 0
	private var shakeReversals: [Date] = []
	private var dizzyUntil = Date.distantPast

	/// Records pointer motion over Zen. Returns `true` on the tick petting triggers.
	@discardableResult
	mutating func hoverMoved(pointerX: CGFloat, isOnBody: Bool, isDragging: Bool, now: Date) -> Bool {
		guard isOnBody, !isDragging else {
			lastHoverX = nil
			lastHoverDir = 0
			petReversals.removeAll()
			return false
		}
		defer { lastHoverX = pointerX }
		guard let prevX = lastHoverX else { return false }
		let dx = pointerX - prevX
		// Gentle rub speed: ignores motionless hover and huge accidental swipe-throughs.
		guard abs(dx) >= 2.5, abs(dx) <= 45 else { return false }
		if lastHoverDir != 0, dx * lastHoverDir < 0 {
			petReversals.append(now)
			petReversals.removeAll { now.timeIntervalSince($0) > 1.2 }
			if petReversals.count >= 3, now >= petCooldownUntil {
				pettedUntil = now.addingTimeInterval(2.6)
				petCooldownUntil = now.addingTimeInterval(4.0)
				petReversals.removeAll()
				lastHoverDir = dx
				return true
			}
		}
		lastHoverDir = dx
		return false
	}

	/// Records horizontal drag movement. Returns `true` when fast shaking makes Zen dizzy.
	@discardableResult
	mutating func dragDelta(_ dx: CGFloat, now: Date) -> Bool {
		guard abs(dx) > 8 else { return false }
		defer { lastDragDir = dx }
		guard lastDragDir != 0, dx * lastDragDir < 0 else { return false }
		shakeReversals.append(now)
		shakeReversals.removeAll { now.timeIntervalSince($0) > 0.45 }
		if shakeReversals.count >= 2 {
			dizzyUntil = now.addingTimeInterval(2.2)
			shakeReversals.removeAll()
			return true
		}
		return false
	}

	mutating func resetDrag() {
		lastDragDir = 0
		shakeReversals.removeAll()
	}

	func isPetted(at now: Date) -> Bool { now < pettedUntil }
	func isDizzy(at now: Date) -> Bool { now < dizzyUntil }
}

/// Schedules rare, low-CPU autonomous Desktop Zen behaviors and task-completion celebrations.
struct PetActionScheduler {
	enum Event: Equatable {
		case celebrate
		case wiggle
		case miniHop
	}

	private var lastCheerAt: Date
	private var cheerUntil = Date.distantPast
	private var nextIdleActionAt: Date

	init(now: Date = Date()) {
		lastCheerAt = now
		nextIdleActionAt = now.addingTimeInterval(35)
	}

	func isCelebrating(at now: Date) -> Bool { now < cheerUntil }

	mutating func update(
		now: Date, isBusy: Bool, isSleeping: Bool, latestDoneWellTaskAt: Date?,
		idleInterval: TimeInterval = 36
	) -> Event? {
		if let finished = latestDoneWellTaskAt, finished > lastCheerAt {
			lastCheerAt = finished
			cheerUntil = now.addingTimeInterval(2.4)
			nextIdleActionAt = now.addingTimeInterval(idleInterval)
			return .celebrate
		}
		guard !isBusy, !isSleeping, now >= cheerUntil else {
			if isBusy { nextIdleActionAt = max(nextIdleActionAt, now.addingTimeInterval(12)) }
			return nil
		}
		if now >= nextIdleActionAt {
			nextIdleActionAt = now.addingTimeInterval(idleInterval)
			let isHop = Int(now.timeIntervalSinceReferenceDate) % 2 == 0
			return isHop ? .miniHop : .wiggle
		}
		return nil
	}
}
