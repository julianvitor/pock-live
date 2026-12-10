//
//  TouchBarOnekoView.swift
//  Pock
//

import AppKit
import CoreGraphics
import Foundation
import QuartzCore

private enum OnekoFrameKind: CaseIterable {
	case idle
	case alert
	case walkRight1
	case walkRight2
	case walkLeft1
	case walkLeft2
	case scratch1
	case scratch2
	case sleep1
	case sleep2
}

private enum OnekoSpriteAtlas {
	static let spriteDimension = 10

	private static let cache: [OnekoFrameKind: CGImage] = {
		var images: [OnekoFrameKind: CGImage] = [:]
		for kind in OnekoFrameKind.allCases {
			if let image = buildImage(for: kind) {
				images[kind] = image
			}
		}
		return images
	}()

	static func image(for kind: OnekoFrameKind) -> CGImage? {
		return cache[kind]
	}

	private static func buildImage(for kind: OnekoFrameKind) -> CGImage? {
		let size = spriteDimension
		let mirrored = kind == .walkLeft1 || kind == .walkLeft2
		let rows = pattern(for: kind)

		var pixels = [UInt8](repeating: 0, count: size * size * 4)
		for rowIdx in 0..<min(size, rows.count) {
			let chars = Array(rows[rowIdx])
			for colIdx in 0..<min(size, chars.count) {
				let sourceCol = mirrored ? (size - 1 - colIdx) : colIdx
				let symbol = sourceCol < chars.count ? chars[sourceCol] : Character(".")
				let rgba = colorBytes(for: symbol)
				let offset = (rowIdx * size + colIdx) * 4
				pixels[offset] = rgba.0
				pixels[offset + 1] = rgba.1
				pixels[offset + 2] = rgba.2
				pixels[offset + 3] = rgba.3
			}
		}

		guard let provider = CGDataProvider(data: Data(pixels) as CFData),
			  let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
			return nil
		}
		return CGImage(
			width: size,
			height: size,
			bitsPerComponent: 8,
			bitsPerPixel: 32,
			bytesPerRow: size * 4,
			space: colorSpace,
			bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
			provider: provider,
			decode: nil,
			shouldInterpolate: false,
			intent: .defaultIntent
		)
	}

	private static func colorBytes(for symbol: Character) -> (UInt8, UInt8, UInt8, UInt8) {
		switch symbol {
		case "K":
			return (20, 20, 24, 255)
		case "W":
			return (255, 255, 255, 255)
		case "P":
			return (255, 138, 168, 255)
		case "Y":
			return (255, 212, 92, 255)
		default:
			return (0, 0, 0, 0)
		}
	}

	private static func pattern(for kind: OnekoFrameKind) -> [String] {
		switch kind {
		case .idle:
			return [
				".KK...KK..",
				"KPKKKKPK..",
				"KWWWWWWK..",
				"KWKWWKWK..",
				"KWWPPWWK..",
				".KKKKKK.KK",
				".KWWWWKKWK",
				"KWWKKWWKK.",
				".KK..KK...",
				".........."
			]
		case .alert:
			return [
				"....YY....",
				".KK.YY.KK.",
				"KPKKKKKKPK",
				"KWWWWWWWWK",
				"KWKWWWWKWK",
				"KWWWWWWWWK",
				".KKKKKKKK.",
				".KWWWWWWK.",
				".KWWKKWWK.",
				"..KK..KK.."
			]
		case .walkRight1, .walkLeft1:
			return [
				"..........",
				"....KK.KK.",
				"...KPKKPK.",
				"...KWWWWWK",
				"...KWWKWKK",
				".KK.KKKKK.",
				"KWWKWWWWK.",
				".KKWWWWWKK",
				"..KWK..KWK",
				"..KK....KK"
			]
		case .walkRight2, .walkLeft2:
			return [
				"..........",
				"..........",
				"....KK.KK.",
				"...KPKKPK.",
				"...KWWWWWK",
				"...KWWKWKK",
				"..KKKKKKK.",
				"KKWWWWWWK.",
				".KKWWWWWKK",
				"...KK..KK."
			]
		case .scratch1:
			return [
				".KK...KK..",
				"KPKKKKPK..",
				"KWWWWWWK..",
				"KWKWWKWK..",
				"KWWPPWWK..",
				".KKKKKKK..",
				"KWWWWWWWK.",
				".KWWKKKKK.",
				"..KK...KK.",
				".........."
			]
		case .scratch2:
			return [
				".KK...KK..",
				"KPKKKKPK..",
				"KWWWWWWKK.",
				"KWKWWKWKWK",
				"KWWPPWWKK.",
				".KKKKKKK..",
				"KWWWWWWK..",
				".KWWKKWWK.",
				"..KK..KK..",
				".........."
			]
		case .sleep1:
			return [
				".......YY.",
				"........Y.",
				".......YY.",
				"..KKKKK...",
				".KWWWWWWK.",
				"KWWKWWKWWK",
				"KWWWWWWWWK",
				".KKKKKKKK.",
				"..........",
				".........."
			]
		case .sleep2:
			return [
				".......YYY",
				"........Y.",
				".......YYY",
				"..........",
				"..KKKKK...",
				".KWWWWWWK.",
				"KWWKWWKWWK",
				"KWWWWWWWWK",
				".KKKKKKKK.",
				".........."
			]
		}
	}
}

internal final class TouchBarOnekoView: NSView {
	internal var restingPositionsProvider: (() -> [CGFloat])?

	private enum BehaviorState {
		case idle
		case alert
		case moving
		case scratching
		case sleeping
	}

	private static let catSize = CGSize(width: 10, height: 10)
	private static let moveTickInterval: TimeInterval = 0.08
	private static let scratchTickInterval: TimeInterval = 0.16
	private static let sleepTickInterval: TimeInterval = 0.60
	private static let chaseSpeed: CGFloat = 8.5
	private static let wanderSpeed: CGFloat = 4.2
	private static let arrivalThreshold: CGFloat = 2.0

	private let spriteLayer = CALayer()
	private var updateTimer: Timer?
	private var isPaused = false

	private var catCenter: CGPoint = .zero
	private var targetCenter: CGPoint = .zero
	private var hasInitializedPosition = false
	private var isChasingTouch = false
	private var behaviorState: BehaviorState = .idle
	private var facingRight = true

	private var frameCount = 0
	private var idleStartedAt: TimeInterval = 0
	private var alertTicksRemaining = 0
	private var scratchTicksRemaining = 0
	private var nextAutonomousDelay: TimeInterval = 3.5
	private var lastRenderedKind: OnekoFrameKind?
	private var lastRenderedPosition: CGPoint = .zero

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setupLayer()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setupLayer()
	}

	deinit {
		stopAnimation()
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		return nil
	}

	override func viewDidMoveToSuperview() {
		super.viewDidMoveToSuperview()
		if let superview = superview {
			frame = superview.bounds
		}
		initializePositionIfNeeded()
		syncTimerState()
	}

	override func layout() {
		super.layout()
		initializePositionIfNeeded()
		catCenter = clampedCenter(catCenter)
		targetCenter = clampedCenter(targetCenter)
		renderCurrentFrame(disableActions: true)
	}

	func setPaused(_ paused: Bool) {
		guard isPaused != paused else { return }
		isPaused = paused
		isHidden = paused
		syncTimerState()
	}

	func moveToTouchPoint(_ point: CGPoint) {
		guard bounds.width > Self.catSize.width, bounds.height >= Self.catSize.height else { return }
		initializePositionIfNeeded()

		let clampedTarget = CGPoint(x: resolveRestingX(near: point.x), y: bottomEdgeCenterY)
		targetCenter = clampedTarget
		isChasingTouch = true

		if abs(clampedTarget.x - catCenter.x) > 1.0 {
			facingRight = clampedTarget.x >= catCenter.x
		}

		let distance = abs(clampedTarget.x - catCenter.x)
		guard distance > Self.arrivalThreshold else { return }

		idleStartedAt = 0
		scratchTicksRemaining = 0
		if behaviorState == .sleeping || behaviorState == .idle || behaviorState == .scratching {
			behaviorState = .alert
			alertTicksRemaining = 3
		} else {
			behaviorState = .moving
		}
		renderCurrentFrame(disableActions: true)
		scheduleNextStep()
	}

	private func setupLayer() {
		wantsLayer = true
		autoresizingMask = [.width, .height]
		translatesAutoresizingMaskIntoConstraints = true
		guard let rootLayer = layer else { return }
		rootLayer.masksToBounds = true
		rootLayer.backgroundColor = NSColor.clear.cgColor

		spriteLayer.bounds = CGRect(origin: .zero, size: Self.catSize)
		spriteLayer.magnificationFilter = .nearest
		spriteLayer.minificationFilter = .nearest
		spriteLayer.contentsScale = 2.0
		spriteLayer.shadowColor = NSColor.black.withAlphaComponent(0.6).cgColor
		spriteLayer.shadowOpacity = 0.7
		spriteLayer.shadowOffset = .zero
		spriteLayer.shadowRadius = 1.0
		spriteLayer.contents = OnekoSpriteAtlas.image(for: .idle)

		rootLayer.addSublayer(spriteLayer)
	}

	private var bottomEdgeCenterY: CGFloat {
		return min(max(Self.catSize.height * 0.5 + 0.5, 0), max(Self.catSize.height * 0.5, bounds.height - Self.catSize.height * 0.5))
	}

	private func initializePositionIfNeeded() {
		guard !hasInitializedPosition, bounds.width > Self.catSize.width, bounds.height >= Self.catSize.height else {
			return
		}
		hasInitializedPosition = true
		let initialX = resolveRestingX(near: bounds.width * 0.25)
		let start = clampedCenter(CGPoint(x: initialX, y: bottomEdgeCenterY))
		catCenter = start
		targetCenter = start
		renderCurrentFrame(disableActions: true)
	}

	private func syncTimerState() {
		let shouldRun = superview != nil && !isPaused
		if shouldRun {
			if updateTimer == nil {
				scheduleNextStep()
			}
		} else {
			stopAnimation()
		}
	}

	private func stopAnimation() {
		updateTimer?.invalidate()
		updateTimer = nil
	}

	private func scheduleNextStep() {
		stopAnimation()
		guard superview != nil && !isPaused else { return }
		let interval: TimeInterval
		let tolerance: TimeInterval
		switch behaviorState {
		case .alert, .moving:
			interval = Self.moveTickInterval
			tolerance = 0.015
		case .scratching:
			interval = Self.scratchTickInterval
			tolerance = 0.03
		case .sleeping:
			interval = Self.sleepTickInterval
			tolerance = 0.15
		case .idle:
			interval = nextAutonomousDelay
			tolerance = min(0.8, nextAutonomousDelay * 0.2)
		}
		let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
			self?.stepAnimation()
		}
		timer.tolerance = tolerance
		RunLoop.main.add(timer, forMode: .common)
		updateTimer = timer
	}

	private func stepAnimation() {
		updateTimer = nil
		guard bounds.width > Self.catSize.width else { return }
		initializePositionIfNeeded()
		frameCount += 1

		switch behaviorState {
		case .alert:
			alertTicksRemaining -= 1
			if alertTicksRemaining <= 0 {
				behaviorState = .moving
			}
		case .moving:
			advanceTowardTarget()
		case .scratching:
			scratchTicksRemaining -= 1
			if scratchTicksRemaining <= 0 {
				enterIdleState()
			}
		case .sleeping:
			break
		case .idle:
			stepIdleBehavior()
		}

		renderCurrentFrame(disableActions: true)
		scheduleNextStep()
	}

	private func enterIdleState() {
		behaviorState = .idle
		if idleStartedAt == 0 {
			idleStartedAt = ProcessInfo.processInfo.systemUptime
		}
		nextAutonomousDelay = TimeInterval.random(in: 2.5...5.5)
	}

	private func stepIdleBehavior() {
		let idleElapsed = ProcessInfo.processInfo.systemUptime - idleStartedAt
		let roll = Int.random(in: 0..<10)
		if roll < 3 {
			behaviorState = .scratching
			scratchTicksRemaining = Int.random(in: 6...10)
			return
		}
		if roll == 9 && idleElapsed > 6.0 {
			behaviorState = .sleeping
			return
		}
		idleStartedAt = 0
		pickAutonomousDestination()
	}

	private func pickAutonomousDestination() {
		let resting = validRestingPositionsX()
		let farResting = resting.filter { abs($0 - catCenter.x) > 12 }
		let chosenX: CGFloat
		if let picked = (farResting.isEmpty ? resting : farResting).randomElement() {
			chosenX = picked
		} else {
			let minX = Self.catSize.width * 0.5 + 6
			let maxX = max(minX + 1, bounds.width - Self.catSize.width * 0.5 - 6)
			chosenX = CGFloat.random(in: minX...maxX)
		}

		targetCenter = CGPoint(x: clampX(chosenX), y: bottomEdgeCenterY)
		isChasingTouch = false
		facingRight = targetCenter.x >= catCenter.x
		behaviorState = .moving
	}

	private func advanceTowardTarget() {
		let dx = targetCenter.x - catCenter.x
		let distance = abs(dx)

		if distance <= Self.arrivalThreshold {
			let settledX = resolveRestingX(near: targetCenter.x)
			catCenter = clampedCenter(CGPoint(x: abs(settledX - catCenter.x) <= 10 ? settledX : targetCenter.x, y: bottomEdgeCenterY))
			isChasingTouch = false
			idleStartedAt = ProcessInfo.processInfo.systemUptime
			enterIdleState()
			return
		}

		if abs(dx) > 0.5 {
			facingRight = dx >= 0
		}

		let speed = isChasingTouch ? Self.chaseSpeed : Self.wanderSpeed
		let step = min(speed, distance)
		let nx = catCenter.x + (dx >= 0 ? step : -step)
		catCenter = clampedCenter(CGPoint(x: nx, y: bottomEdgeCenterY))
	}

	private func validRestingPositionsX() -> [CGFloat] {
		return (restingPositionsProvider?() ?? []).map { clampX($0) }
	}

	private func resolveRestingX(near desiredX: CGFloat) -> CGFloat {
		let clamped = clampX(desiredX)
		let candidates = validRestingPositionsX()
		guard let nearest = candidates.min(by: { abs($0 - clamped) < abs($1 - clamped) }) else {
			return clamped
		}
		return nearest
	}

	private func clampX(_ x: CGFloat) -> CGFloat {
		let halfW = Self.catSize.width * 0.5
		let minX = halfW + 4
		let maxX = max(minX, bounds.width - halfW - 4)
		return min(max(x, minX), maxX)
	}

	private func clampedCenter(_ point: CGPoint) -> CGPoint {
		return CGPoint(x: clampX(point.x), y: bottomEdgeCenterY)
	}

	private func renderCurrentFrame(disableActions: Bool) {
		let kind: OnekoFrameKind
		let phase = (frameCount / 2) % 2
		switch behaviorState {
		case .idle:
			kind = .idle
		case .alert:
			kind = .alert
		case .moving:
			if facingRight {
				kind = phase == 0 ? .walkRight1 : .walkRight2
			} else {
				kind = phase == 0 ? .walkLeft1 : .walkLeft2
			}
		case .scratching:
			kind = (frameCount % 2 == 0) ? .scratch1 : .scratch2
		case .sleeping:
			kind = (frameCount % 2 == 0) ? .sleep1 : .sleep2
		}

		let positionChanged = abs(lastRenderedPosition.x - catCenter.x) > 0.1 || abs(lastRenderedPosition.y - catCenter.y) > 0.1
		let kindChanged = lastRenderedKind != kind
		guard positionChanged || kindChanged else { return }
		lastRenderedKind = kind
		lastRenderedPosition = catCenter

		CATransaction.begin()
		CATransaction.setDisableActions(disableActions)
		if positionChanged {
			spriteLayer.position = catCenter
		}
		if kindChanged, let image = OnekoSpriteAtlas.image(for: kind) {
			spriteLayer.contents = image
		}
		CATransaction.commit()
	}
}
