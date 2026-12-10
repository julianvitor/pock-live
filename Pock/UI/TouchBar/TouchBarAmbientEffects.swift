//
//  TouchBarAmbientEffects.swift
//  Pock
//

import AppKit
import ApplicationServices
import Foundation
import QuartzCore

private func systemNotificationAXCallback(
	_ observer: AXObserver,
	_ element: AXUIElement,
	_ notification: CFString,
	_ refcon: UnsafeMutableRawPointer?
) {
	guard let refcon = refcon else { return }
	let monitor = Unmanaged<SystemNotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
	monitor.handleAXNotification(notification as String, element: element)
}

internal final class SystemNotificationMonitor {
	internal var onNotificationReceived: (() -> Void)?

	private static let notificationCenterBundleID = "com.apple.notificationcenterui"
	private static let observedNotifications: [CFString] = [
		kAXWindowCreatedNotification as CFString,
		kAXCreatedNotification as CFString,
		kAXLayoutChangedNotification as CFString
	]
	private static let bannerSubroles: Set<String> = [
		"AXNotificationCenterBanner",
		"AXNotificationCenterAlert"
	]

	private var observer: AXObserver?
	private var appElement: AXUIElement?
	private var observedPID: pid_t = 0
	private var activeBannerSignatures: Set<String> = []
	private var workspaceObservers: [NSObjectProtocol] = []
	private var pendingScanWorkItem: DispatchWorkItem?
	private var isMonitoring = false

	deinit {
		stop()
	}

	var hasAccessibilityPermission: Bool {
		return AXIsProcessTrusted()
	}

	func start() {
		guard !isMonitoring else {
			ensureAttached()
			return
		}
		isMonitoring = true
		registerWorkspaceObservers()
		ensureAttached()
	}

	func stop() {
		guard isMonitoring else { return }
		isMonitoring = false
		pendingScanWorkItem?.cancel()
		pendingScanWorkItem = nil
		for token in workspaceObservers {
			NSWorkspace.shared.notificationCenter.removeObserver(token)
		}
		workspaceObservers.removeAll()
		tearDownObserver()
		activeBannerSignatures.removeAll()
	}

	func refreshAttachmentIfNeeded() {
		guard isMonitoring else { return }
		ensureAttached()
	}

	private func registerWorkspaceObservers() {
		let center = NSWorkspace.shared.notificationCenter
		workspaceObservers = [
			center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
				guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
					  app.bundleIdentifier == Self.notificationCenterBundleID else {
					return
				}
				self?.ensureAttached()
			},
			center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
				guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
					  app.bundleIdentifier == Self.notificationCenterBundleID else {
					return
				}
				self?.tearDownObserver()
				self?.activeBannerSignatures.removeAll()
			}
		]
	}

	private func ensureAttached() {
		guard AXIsProcessTrusted(),
			  let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.notificationCenterBundleID).first else {
			return
		}
		if observer != nil, observedPID == app.processIdentifier {
			return
		}
		tearDownObserver()

		var createdObserver: AXObserver?
		let pid = app.processIdentifier
		guard AXObserverCreate(pid, systemNotificationAXCallback, &createdObserver) == .success,
			  let axObserver = createdObserver else {
			return
		}

		let element = AXUIElementCreateApplication(pid)
		let selfPtr = Unmanaged.passUnretained(self).toOpaque()
		for notification in Self.observedNotifications {
			AXObserverAddNotification(axObserver, element, notification, selfPtr)
		}
		CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(axObserver), .defaultMode)

		observer = axObserver
		appElement = element
		observedPID = pid
		activeBannerSignatures = collectVisibleBannerSignatures()
	}

	private func tearDownObserver() {
		if let axObserver = observer, let element = appElement {
			for notification in Self.observedNotifications {
				AXObserverRemoveNotification(axObserver, element, notification)
			}
			CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(axObserver), .defaultMode)
		}
		observer = nil
		appElement = nil
		observedPID = 0
	}

	fileprivate func handleAXNotification(_ notification: String, element: AXUIElement) {
		DispatchQueue.main.async { [weak self] in
			guard let self = self, self.isMonitoring else { return }
			if let subrole = self.copyStringAttribute(kAXSubroleAttribute as CFString, of: element),
			   Self.bannerSubroles.contains(subrole) {
				let sig = self.signature(for: element, subrole: subrole)
				if !self.activeBannerSignatures.contains(sig) {
					self.activeBannerSignatures.insert(sig)
					self.onNotificationReceived?()
				}
			}
			self.scheduleBannerScan()
		}
	}

	private func scheduleBannerScan() {
		pendingScanWorkItem?.cancel()
		let work = DispatchWorkItem { [weak self] in
			self?.scanVisibleBanners()
		}
		pendingScanWorkItem = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
	}

	private func scanVisibleBanners() {
		let current = collectVisibleBannerSignatures()
		let newlyAppeared = current.subtracting(activeBannerSignatures)
		activeBannerSignatures = current
		if !newlyAppeared.isEmpty {
			onNotificationReceived?()
		}
	}

	private func collectVisibleBannerSignatures() -> Set<String> {
		guard let appElement = appElement else { return [] }
		var windowsRef: CFTypeRef?
		guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
			  let windows = windowsRef as? [AXUIElement] else {
			return []
		}
		var signatures: Set<String> = []
		var visited = 0
		for window in windows {
			inspectElement(window, depth: 0, visited: &visited, signatures: &signatures)
		}
		return signatures
	}

	private func inspectElement(
		_ element: AXUIElement,
		depth: Int,
		visited: inout Int,
		signatures: inout Set<String>
	) {
		guard depth <= 5, visited < 80 else { return }
		visited += 1

		if let subrole = copyStringAttribute(kAXSubroleAttribute as CFString, of: element),
		   Self.bannerSubroles.contains(subrole) {
			signatures.insert(signature(for: element, subrole: subrole))
			return
		}

		var childrenRef: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
			  let children = childrenRef as? [AXUIElement] else {
			return
		}
		for child in children {
			inspectElement(child, depth: depth + 1, visited: &visited, signatures: &signatures)
		}
	}

	private func signature(for element: AXUIElement, subrole: String) -> String {
		let title = copyStringAttribute(kAXTitleAttribute as CFString, of: element) ?? ""
		let desc = copyStringAttribute(kAXDescriptionAttribute as CFString, of: element) ?? ""
		return "\(CFHash(element))|\(subrole)|\(title)|\(desc)"
	}

	private func copyStringAttribute(_ attribute: CFString, of element: AXUIElement) -> String? {
		var value: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
			return nil
		}
		return value as? String
	}
}

internal final class TouchBarIdleEffectView: NSView {
	internal var onWakeInteraction: (() -> Void)?
	internal private(set) var isIdleActive = false
	private var swallowTouchesUntil: TimeInterval = 0

	private let backdropLayer = CALayer()
	private let rainbowLayer = CAGradientLayer()
	private let solidBaseLayer = CALayer()
	private let solidSweepLayer = CAGradientLayer()
	private let sheenLayer = CAGradientLayer()
	private var style: EdgeGlowStyle = .rainbow
	private var solidColor: NSColor = NSColor(srgbRed: 0.0, green: 0.78, blue: 1.0, alpha: 1.0)

	private static let flowAnimationKey = "pock.idleEffect.flow"
	private static let rainbowSpectrum: [CGColor] = {
		let colors: [NSColor] = [
			NSColor(srgbRed: 1.00, green: 0.16, blue: 0.36, alpha: 1.0),
			NSColor(srgbRed: 1.00, green: 0.56, blue: 0.00, alpha: 1.0),
			NSColor(srgbRed: 1.00, green: 0.84, blue: 0.05, alpha: 1.0),
			NSColor(srgbRed: 0.18, green: 0.86, blue: 0.45, alpha: 1.0),
			NSColor(srgbRed: 0.00, green: 0.82, blue: 0.92, alpha: 1.0),
			NSColor(srgbRed: 0.10, green: 0.50, blue: 1.00, alpha: 1.0),
			NSColor(srgbRed: 0.72, green: 0.30, blue: 0.96, alpha: 1.0)
		]
		let cycle = colors.map(\.cgColor)
		return cycle + cycle + [cycle[0]]
	}()
	private static let rainbowLocations: [NSNumber] = (0..<15).map { NSNumber(value: Double($0) / 14.0) }

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setupView()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setupView()
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		if isIdleActive || CACurrentMediaTime() < swallowTouchesUntil {
			return self
		}
		return nil
	}

	override func touchesBegan(with event: NSEvent) {
		if isIdleActive {
			swallowTouchesUntil = CACurrentMediaTime() + 0.25
			onWakeInteraction?()
			return
		}
		if CACurrentMediaTime() < swallowTouchesUntil {
			return
		}
		super.touchesBegan(with: event)
	}

	override func mouseDown(with event: NSEvent) {
		if isIdleActive {
			swallowTouchesUntil = CACurrentMediaTime() + 0.25
			onWakeInteraction?()
			return
		}
		if CACurrentMediaTime() < swallowTouchesUntil {
			return
		}
		super.mouseDown(with: event)
	}

	override func viewDidMoveToSuperview() {
		super.viewDidMoveToSuperview()
		if let superview = superview {
			frame = superview.bounds
		}
		needsLayout = true
	}

	override func layout() {
		super.layout()
		updateLayerGeometry()
	}

	private func setupView() {
		wantsLayer = true
		autoresizingMask = [.width, .height]
		translatesAutoresizingMaskIntoConstraints = true
		allowedTouchTypes = [.direct]
		wantsRestingTouches = true

		let directTap = NSClickGestureRecognizer(target: self, action: #selector(handleWakeGesture))
		directTap.allowedTouchTypes = [.direct]
		addGestureRecognizer(directTap)

		guard let rootLayer = layer else { return }
		rootLayer.masksToBounds = true
		rootLayer.backgroundColor = NSColor.clear.cgColor

		backdropLayer.masksToBounds = true
		backdropLayer.opacity = 0
		backdropLayer.backgroundColor = NSColor.black.cgColor
		backdropLayer.cornerRadius = 6

		rainbowLayer.type = .axial
		rainbowLayer.startPoint = CGPoint(x: 0, y: 0.5)
		rainbowLayer.endPoint = CGPoint(x: 1, y: 0.5)
		rainbowLayer.colors = Self.rainbowSpectrum
		rainbowLayer.locations = Self.rainbowLocations

		solidSweepLayer.type = .axial
		solidSweepLayer.startPoint = CGPoint(x: 0, y: 0.5)
		solidSweepLayer.endPoint = CGPoint(x: 1, y: 0.5)
		solidSweepLayer.locations = [0.0, 0.25, 0.5, 0.75, 1.0]

		sheenLayer.type = .axial
		sheenLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
		sheenLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
		sheenLayer.colors = [
			NSColor.black.withAlphaComponent(0.35).cgColor,
			NSColor.clear.cgColor,
			NSColor.clear.cgColor,
			NSColor.black.withAlphaComponent(0.35).cgColor
		]
		sheenLayer.locations = [0.0, 0.25, 0.75, 1.0]

		backdropLayer.addSublayer(rainbowLayer)
		backdropLayer.addSublayer(solidBaseLayer)
		backdropLayer.addSublayer(solidSweepLayer)
		backdropLayer.addSublayer(sheenLayer)
		rootLayer.addSublayer(backdropLayer)

		applyAppearance()
	}

	@objc private func handleWakeGesture() {
		if isIdleActive {
			swallowTouchesUntil = CACurrentMediaTime() + 0.25
			onWakeInteraction?()
		}
	}

	func configure(style: EdgeGlowStyle, color: NSColor) {
		self.style = style
		self.solidColor = color
		applyAppearance()
	}

	func setActive(_ active: Bool, animated: Bool) {
		let stateChanged = isIdleActive != active
		if !active && stateChanged && animated {
			swallowTouchesUntil = max(swallowTouchesUntil, CACurrentMediaTime() + 0.25)
		} else if active {
			swallowTouchesUntil = 0
		}
		isIdleActive = active
		if active {
			isHidden = false
			startFlowAnimationIfNeeded()
		}

		let targetOpacity: Float = active ? 1.0 : 0.0
		if animated && stateChanged {
			CATransaction.begin()
			CATransaction.setAnimationDuration(active ? 0.45 : 0.20)
			CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: active ? .easeOut : .easeIn))
			CATransaction.setCompletionBlock { [weak self] in
				guard let self = self, !self.isIdleActive else { return }
				self.stopFlowAnimation()
				self.isHidden = true
			}
			backdropLayer.opacity = targetOpacity
			CATransaction.commit()
		} else {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			backdropLayer.opacity = targetOpacity
			CATransaction.commit()
			if !active {
				stopFlowAnimation()
				isHidden = true
			}
		}
	}

	private func applyAppearance() {
		let isRainbow = style == .rainbow
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		rainbowLayer.isHidden = !isRainbow
		solidBaseLayer.isHidden = isRainbow
		solidSweepLayer.isHidden = isRainbow

		let baseColor = solidColor.usingColorSpace(.sRGB) ?? solidColor
		let brightColor = baseColor.blended(withFraction: 0.45, of: .white) ?? baseColor
		solidBaseLayer.backgroundColor = baseColor.withAlphaComponent(0.32).cgColor
		let dim = baseColor.withAlphaComponent(0.28).cgColor
		let peak = brightColor.withAlphaComponent(0.95).cgColor
		solidSweepLayer.colors = [dim, peak, dim, peak, dim]
		CATransaction.commit()

		if isIdleActive {
			startFlowAnimationIfNeeded()
		} else {
			stopFlowAnimation()
		}
	}

	private func updateLayerGeometry() {
		let size = bounds.size
		guard size.width > 1, size.height > 1 else { return }
		let width = ceil(size.width)
		let height = ceil(size.height)

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		backdropLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
		solidBaseLayer.frame = backdropLayer.bounds
		sheenLayer.frame = backdropLayer.bounds

		let doubleBounds = CGRect(x: 0, y: 0, width: width * 2, height: height)
		rainbowLayer.bounds = doubleBounds
		rainbowLayer.anchorPoint = .zero
		rainbowLayer.position = .zero

		solidSweepLayer.bounds = doubleBounds
		solidSweepLayer.anchorPoint = .zero
		solidSweepLayer.position = .zero
		CATransaction.commit()

		if isIdleActive {
			startFlowAnimationIfNeeded(forceRestart: true)
		}
	}

	private func startFlowAnimationIfNeeded(forceRestart: Bool = false) {
		let width = ceil(bounds.width)
		guard width > 1 else { return }
		let activeLayer = style == .rainbow ? rainbowLayer : solidSweepLayer
		let inactiveLayer = style == .rainbow ? solidSweepLayer : rainbowLayer
		inactiveLayer.removeAnimation(forKey: Self.flowAnimationKey)

		if !forceRestart, activeLayer.animation(forKey: Self.flowAnimationKey) != nil {
			return
		}
		activeLayer.removeAnimation(forKey: Self.flowAnimationKey)
		let slide = CABasicAnimation(keyPath: "position.x")
		slide.fromValue = 0.0
		slide.toValue = -Double(width)
		slide.duration = style == .rainbow ? 4.4 : 3.6
		slide.repeatCount = .infinity
		slide.isRemovedOnCompletion = false
		activeLayer.add(slide, forKey: Self.flowAnimationKey)
	}

	private func stopFlowAnimation() {
		rainbowLayer.removeAnimation(forKey: Self.flowAnimationKey)
		solidSweepLayer.removeAnimation(forKey: Self.flowAnimationKey)
	}
}
