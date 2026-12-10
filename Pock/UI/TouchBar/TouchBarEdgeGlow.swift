//
//  TouchBarEdgeGlow.swift
//  Pock
//

import AppKit
import CoreGraphics
import Foundation
import IOKit
import QuartzCore

internal final class TouchBarPowerMonitor {
	internal var onLitStateChange: ((Bool) -> Void)?
	internal private(set) var isTouchBarLit: Bool = true

	private var isMonitoring = false
	private var hasHardwareBacklight = false
	private var isHardwareBacklightOn = true
	private var isDisplayAsleep = false
	private var isScreenLocked = false

	private var backlightService: io_object_t = IO_OBJECT_NULL
	private var notifyPort: IONotificationPortRef?
	private var interestNotification: io_object_t = IO_OBJECT_NULL
	private var reconcileTimer: Timer?
	private var observers: [NSObjectProtocol] = []
	private var distributedObservers: [NSObjectProtocol] = []

	deinit {
		stop()
	}

	func start() {
		guard !isMonitoring else {
			refreshState(notify: false)
			return
		}
		isMonitoring = true
		isDisplayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
		isScreenLocked = AppController.shared.isLocked
		setupWorkspaceAndLockObservers()
		setupHardwareBacklightMonitor()
		refreshState(notify: false)
	}

	func stop() {
		guard isMonitoring else { return }
		isMonitoring = false
		reconcileTimer?.invalidate()
		reconcileTimer = nil
		tearDownHardwareBacklightMonitor()
		for token in observers {
			NSWorkspace.shared.notificationCenter.removeObserver(token)
		}
		observers.removeAll()
		for token in distributedObservers {
			DistributedNotificationCenter.default().removeObserver(token)
		}
		distributedObservers.removeAll()
	}

	private func setupWorkspaceAndLockObservers() {
		let workspaceCenter = NSWorkspace.shared.notificationCenter
		observers = [
			workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
				self?.isDisplayAsleep = true
				self?.refreshState(notify: true)
			},
			workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
				self?.isDisplayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
				self?.refreshState(notify: true)
			},
			workspaceCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
				self?.isDisplayAsleep = true
				self?.refreshState(notify: true)
			},
			workspaceCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
				self?.isDisplayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
				self?.refreshState(notify: true)
			}
		]

		let distributedCenter = DistributedNotificationCenter.default()
		distributedObservers = [
			distributedCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
				self?.isScreenLocked = true
				self?.refreshState(notify: true)
			},
			distributedCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
				self?.isScreenLocked = false
				self?.refreshState(notify: true)
			}
		]
	}

	private func setupHardwareBacklightMonitor() {
		tearDownHardwareBacklightMonitor()
		guard let service = findTouchBarBacklightService() else {
			hasHardwareBacklight = false
			isHardwareBacklightOn = true
			return
		}
		backlightService = service
		hasHardwareBacklight = true
		isHardwareBacklightOn = readHardwareBacklightLit(from: service)

		let masterPort: mach_port_t
		if #available(macOS 12.0, *) {
			masterPort = kIOMainPortDefault
		} else {
			masterPort = kIOMasterPortDefault
		}
		if let port = IONotificationPortCreate(masterPort) {
			notifyPort = port
			IONotificationPortSetDispatchQueue(port, .main)
			var notification: io_object_t = IO_OBJECT_NULL
			let refCon = Unmanaged.passUnretained(self).toOpaque()
			let status = IOServiceAddInterestNotification(port, service, kIOGeneralInterest, { refCon, _, _, _ in
				guard let refCon = refCon else { return }
				let monitor = Unmanaged<TouchBarPowerMonitor>.fromOpaque(refCon).takeUnretainedValue()
				DispatchQueue.main.async {
					monitor.handleHardwareBacklightUpdate()
				}
			}, refCon, &notification)
			if status == KERN_SUCCESS {
				interestNotification = notification
			}
		}

		if interestNotification == IO_OBJECT_NULL {
			// Fallback poll only when kernel interest notification could not be registered.
			let timer = Timer(timeInterval: 6.0, repeats: true) { [weak self] _ in
				self?.handleHardwareBacklightUpdate()
			}
			timer.tolerance = 2.0
			reconcileTimer = timer
			RunLoop.main.add(timer, forMode: .common)
		}
	}

	private func tearDownHardwareBacklightMonitor() {
		if interestNotification != IO_OBJECT_NULL {
			IOObjectRelease(interestNotification)
			interestNotification = IO_OBJECT_NULL
		}
		if let port = notifyPort {
			IONotificationPortDestroy(port)
			notifyPort = nil
		}
		if backlightService != IO_OBJECT_NULL {
			IOObjectRelease(backlightService)
			backlightService = IO_OBJECT_NULL
		}
		hasHardwareBacklight = false
	}

	private func findTouchBarBacklightService() -> io_object_t? {
		let masterPort: mach_port_t
		if #available(macOS 12.0, *) {
			masterPort = kIOMainPortDefault
		} else {
			masterPort = kIOMasterPortDefault
		}
		guard let matching = IOServiceMatching("IOPlatformDevice") else { return nil }
		var iterator: io_iterator_t = IO_OBJECT_NULL
		guard IOServiceGetMatchingServices(masterPort, matching, &iterator) == KERN_SUCCESS else {
			return nil
		}
		defer { IOObjectRelease(iterator) }

		var service = IOIteratorNext(iterator)
		while service != IO_OBJECT_NULL {
			var nameBuffer = [CChar](repeating: 0, count: 128)
			IORegistryEntryGetName(service, &nameBuffer)
			let entryName = String(cString: nameBuffer)
			if entryName == "backlight-dfr" {
				var childIterator: io_iterator_t = IO_OBJECT_NULL
				if IORegistryEntryGetChildIterator(service, kIOServicePlane, &childIterator) == KERN_SUCCESS {
					defer { IOObjectRelease(childIterator) }
					var child = IOIteratorNext(childIterator)
					while child != IO_OBJECT_NULL {
						if hasBacklightProperties(child) {
							IOObjectRelease(service)
							return child
						}
						IOObjectRelease(child)
						child = IOIteratorNext(childIterator)
					}
				}
			}
			IOObjectRelease(service)
			service = IOIteratorNext(iterator)
		}
		return nil
	}

	private func hasBacklightProperties(_ entry: io_object_t) -> Bool {
		var properties: Unmanaged<CFMutableDictionary>?
		guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
			  let dict = properties?.takeRetainedValue() as? [String: Any] else {
			return false
		}
		return dict["IOPowerManagement"] != nil || dict["IODisplayParameters"] != nil
	}

	private func readHardwareBacklightLit(from entry: io_object_t) -> Bool {
		var properties: Unmanaged<CFMutableDictionary>?
		guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
			  let dict = properties?.takeRetainedValue() as? [String: Any] else {
			return true
		}
		if let powerInfo = dict["IOPowerManagement"] as? [String: Any],
		   let currentPowerState = powerInfo["CurrentPowerState"] as? Int {
			return currentPowerState > 0
		}
		if let displayParams = dict["IODisplayParameters"] as? [String: Any],
		   let brightness = displayParams["brightness"] as? [String: Any],
		   let value = brightness["value"] as? Int {
			return value > 0
		}
		return true
	}

	private func handleHardwareBacklightUpdate() {
		guard isMonitoring, hasHardwareBacklight, backlightService != IO_OBJECT_NULL else { return }
		isHardwareBacklightOn = readHardwareBacklightLit(from: backlightService)
		refreshState(notify: true)
	}

	private func refreshState(notify: Bool) {
		let nextLit = !isScreenLocked && !isDisplayAsleep && (!hasHardwareBacklight || isHardwareBacklightOn)
		guard nextLit != isTouchBarLit else { return }
		isTouchBarLit = nextLit
		if notify {
			onLitStateChange?(nextLit)
		}
	}
}

internal final class TouchBarEdgeGlowView: NSView {
	private let glowContainerLayer = CALayer()
	private let solidLayer = CALayer()
	private let rainbowLayer = CAGradientLayer()
	private let innerHighlightLayer = CAShapeLayer()
	private let glowMaskLayer = CALayer()

	private var style: EdgeGlowStyle = .rainbow
	private var solidColor: NSColor = Preferences.edgeGlowColor
	private var isLit = false
	private var lastRenderedMaskSize: CGSize = .zero
	private var lastRenderedScale: CGFloat = 0

	private static let rainbowKey = "pock.edgeGlow.rainbowSlide"
	private static let rainbowSpectrum: [CGColor] = {
		let colors: [NSColor] = [
			NSColor(srgbRed: 1.00, green: 0.18, blue: 0.35, alpha: 1.0),
			NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1.0),
			NSColor(srgbRed: 1.00, green: 0.84, blue: 0.05, alpha: 1.0),
			NSColor(srgbRed: 0.20, green: 0.85, blue: 0.42, alpha: 1.0),
			NSColor(srgbRed: 0.00, green: 0.82, blue: 0.90, alpha: 1.0),
			NSColor(srgbRed: 0.08, green: 0.52, blue: 1.00, alpha: 1.0),
			NSColor(srgbRed: 0.72, green: 0.32, blue: 0.96, alpha: 1.0)
		]
		let cycle = colors.map(\.cgColor)
		return cycle + cycle + [cycle[0]]
	}()
	private static let rainbowLocations: [NSNumber] = (0..<15).map { NSNumber(value: Double($0) / 14.0) }

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setupLayers()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setupLayers()
	}

	override func hitTest(_ point: NSPoint) -> NSView? {
		return nil
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		needsLayout = true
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

	private func setupLayers() {
		wantsLayer = true
		autoresizingMask = [.width, .height]
		translatesAutoresizingMaskIntoConstraints = true
		guard let rootLayer = layer else { return }
		rootLayer.masksToBounds = true
		rootLayer.backgroundColor = NSColor.clear.cgColor

		glowContainerLayer.masksToBounds = true
		glowContainerLayer.opacity = 0
		glowContainerLayer.mask = glowMaskLayer

		solidLayer.backgroundColor = solidColor.cgColor

		rainbowLayer.type = .axial
		rainbowLayer.startPoint = CGPoint(x: 0, y: 0.5)
		rainbowLayer.endPoint = CGPoint(x: 1, y: 0.5)
		rainbowLayer.colors = Self.rainbowSpectrum
		rainbowLayer.locations = Self.rainbowLocations

		innerHighlightLayer.fillColor = nil
		innerHighlightLayer.lineWidth = 1.0

		glowContainerLayer.addSublayer(solidLayer)
		glowContainerLayer.addSublayer(rainbowLayer)
		glowContainerLayer.addSublayer(innerHighlightLayer)
		rootLayer.addSublayer(glowContainerLayer)

		applyAppearance()
	}

	func configure(style: EdgeGlowStyle, color: NSColor) {
		self.style = style
		self.solidColor = color
		applyAppearance()
	}

	func setLit(_ lit: Bool, animated: Bool) {
		isLit = lit
		if lit {
			isHidden = false
			if style == .rainbow {
				startRainbowAnimationIfNeeded()
			}
		}

		let targetOpacity: Float = lit ? 1.0 : 0.0
		if animated {
			CATransaction.begin()
			CATransaction.setAnimationDuration(lit ? 0.35 : 0.25)
			CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: lit ? .easeOut : .easeIn))
			CATransaction.setCompletionBlock { [weak self] in
				guard let self = self, !self.isLit else { return }
				self.stopRainbowAnimation()
				self.isHidden = true
			}
			glowContainerLayer.opacity = targetOpacity
			CATransaction.commit()
		} else {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			glowContainerLayer.opacity = targetOpacity
			CATransaction.commit()
			if !lit {
				stopRainbowAnimation()
				isHidden = true
			}
		}
	}

	private func applyAppearance() {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		switch style {
		case .solid:
			solidLayer.isHidden = false
			solidLayer.backgroundColor = solidColor.cgColor
			innerHighlightLayer.isHidden = false
			let highlight = solidColor.blended(withFraction: 0.38, of: .white) ?? solidColor
			innerHighlightLayer.strokeColor = highlight.withAlphaComponent(0.75).cgColor
			rainbowLayer.isHidden = true
			stopRainbowAnimation()
		case .rainbow:
			solidLayer.isHidden = true
			innerHighlightLayer.isHidden = true
			rainbowLayer.isHidden = false
			if isLit {
				startRainbowAnimationIfNeeded()
			}
		}
		CATransaction.commit()
	}

	private func updateLayerGeometry() {
		let size = bounds.size
		guard size.width > 1, size.height > 1 else { return }
		let scale = window?.backingScaleFactor ?? 2.0

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		glowContainerLayer.frame = bounds
		solidLayer.frame = bounds
		rainbowLayer.frame = CGRect(x: 0, y: 0, width: size.width * 2, height: size.height)
		glowMaskLayer.frame = bounds

		let cornerRadius = min(5.0, min(size.width, size.height) * 0.25)
		let insetRect = bounds.insetBy(dx: 0.45, dy: 0.45)
		innerHighlightLayer.frame = bounds
		innerHighlightLayer.lineWidth = 0.7
		innerHighlightLayer.path = CGPath(roundedRect: insetRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
		CATransaction.commit()

		if lastRenderedMaskSize != size || lastRenderedScale != scale {
			lastRenderedMaskSize = size
			lastRenderedScale = scale
			glowMaskLayer.contentsScale = scale
			glowMaskLayer.contents = makeGlowMaskImage(size: size, scale: scale, cornerRadius: cornerRadius)
		}

		if isLit && style == .rainbow {
			restartRainbowAnimation()
		}
	}

	private func startRainbowAnimationIfNeeded() {
		guard rainbowLayer.animation(forKey: Self.rainbowKey) == nil, bounds.width > 1 else { return }
		restartRainbowAnimation()
	}

	private func restartRainbowAnimation() {
		guard bounds.width > 1 else { return }
		rainbowLayer.removeAnimation(forKey: Self.rainbowKey)
		let animation = CABasicAnimation(keyPath: "transform.translation.x")
		animation.fromValue = 0
		animation.toValue = -bounds.width
		animation.duration = 4.5
		animation.repeatCount = .infinity
		animation.timingFunction = CAMediaTimingFunction(name: .linear)
		animation.isRemovedOnCompletion = false
		rainbowLayer.add(animation, forKey: Self.rainbowKey)
	}

	private func stopRainbowAnimation() {
		rainbowLayer.removeAnimation(forKey: Self.rainbowKey)
	}

	private func makeGlowMaskImage(size: CGSize, scale: CGFloat, cornerRadius: CGFloat) -> CGImage? {
		let pixelWidth = max(1, Int(ceil(size.width * scale)))
		let pixelHeight = max(1, Int(ceil(size.height * scale)))
		let colorSpace = CGColorSpaceCreateDeviceRGB()
		guard let context = CGContext(
			data: nil,
			width: pixelWidth,
			height: pixelHeight,
			bitsPerComponent: 8,
			bytesPerRow: 0,
			space: colorSpace,
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
		) else {
			return nil
		}
		context.scaleBy(x: scale, y: scale)

		let rect = CGRect(origin: .zero, size: size)
		let rimRect = rect.insetBy(dx: 0.45, dy: 0.45)
		let rimPath = CGPath(roundedRect: rimRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

		context.saveGState()
		context.setShadow(offset: .zero, blur: 1.25, color: NSColor.white.withAlphaComponent(0.55).cgColor)
		context.setStrokeColor(NSColor.white.withAlphaComponent(0.50).cgColor)
		context.setLineWidth(0.9)
		context.addPath(rimPath)
		context.strokePath()
		context.restoreGState()

		context.setStrokeColor(NSColor.white.cgColor)
		context.setLineWidth(0.9)
		context.addPath(rimPath)
		context.strokePath()

		return context.makeImage()
	}
}

internal final class TouchBarEdgeGlowController {
	static let shared = TouchBarEdgeGlowController()

	private let powerMonitor = TouchBarPowerMonitor()
	private let notificationMonitor = SystemNotificationMonitor()
	private var glowView: TouchBarEdgeGlowView?
	private var idleView: TouchBarIdleEffectView?
	private var onekoView: TouchBarOnekoView?
	private var isAttached = false
	private var attachGeneration = 0
	private var viewsProvider: (() -> [NSView])?
	private weak var hostTouchBarView: NSView?

	private var isNotificationGlowActive = false
	private var isIdleEffectVisible = false
	private var notificationHideWorkItem: DispatchWorkItem?
	private var idleTimer: Timer?
	private var touchEventMonitor: Any?

	private init() {
		powerMonitor.onLitStateChange = { [weak self] isLit in
			self?.handleLitStateChange(isLit)
		}
		notificationMonitor.onNotificationReceived = { [weak self] in
			self?.triggerNotificationGlow()
		}
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(handleSettingsDidChange),
			name: .edgeGlowSettingsDidChange,
			object: nil
		)
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(handleTestNotificationGlow),
			name: .edgeGlowTestRequested,
			object: nil
		)
	}

	deinit {
		NotificationCenter.default.removeObserver(self)
		stopTouchEventMonitor()
		cancelTimers()
		notificationMonitor.stop()
		powerMonitor.stop()
	}

	func attach(preferringItemViews viewsProvider: @escaping () -> [NSView]) {
		self.viewsProvider = viewsProvider
		isAttached = true
		attachGeneration += 1
		let generation = attachGeneration
		Roger.info("[TouchBarEdgeGlowController] attach (glow=\(isNotificationGlowEnabled), idle=\(isIdleEffectEnabled), oneko=\(isOnekoEnabled))")

		reconfigureServices(resetIdleTimer: true)
		guard isAnyFeatureEnabled else {
			return
		}

		[0.0, 0.05, 0.15, 0.35, 0.75].forEach { delay in
			async(after: delay) { [weak self] in
				guard let self = self,
					  self.isAttached,
					  self.attachGeneration == generation,
					  self.isAnyFeatureEnabled else {
					return
				}
				self.installOverlayViewsIfPossible()
			}
		}
	}

	func detach() {
		if isAttached {
			Roger.info("[TouchBarEdgeGlowController] detach")
		}
		isAttached = false
		attachGeneration += 1
		viewsProvider = nil
		hostTouchBarView = nil
		isNotificationGlowActive = false
		isIdleEffectVisible = false
		cancelTimers()
		stopTouchEventMonitor()
		notificationMonitor.stop()
		powerMonitor.stop()
		removeOverlayViews(animated: false)
	}

	private var isNotificationGlowEnabled: Bool {
		return Preferences[.edgeGlowEnabled] as Bool
	}

	private var isIdleEffectEnabled: Bool {
		return Preferences[.touchBarIdleEffectEnabled] as Bool
	}

	private var isOnekoEnabled: Bool {
		return Preferences[.onekoCatEnabled] as Bool
	}

	private var isAnyFeatureEnabled: Bool {
		return isNotificationGlowEnabled || isIdleEffectEnabled || isOnekoEnabled
	}

	@objc private func handleSettingsDidChange() {
		guard isAttached else { return }
		reconfigureServices(resetIdleTimer: true)
		if isAnyFeatureEnabled {
			installOverlayViewsIfPossible()
		}
	}

	@objc private func handleTestNotificationGlow() {
		guard isAttached else { return }
		wakeFromIdle(animated: true)
		triggerNotificationGlow(force: true)
	}

	private func reconfigureServices(resetIdleTimer: Bool) {
		if !isAnyFeatureEnabled {
			isNotificationGlowActive = false
			isIdleEffectVisible = false
			cancelTimers()
			stopTouchEventMonitor()
			notificationMonitor.stop()
			powerMonitor.stop()
			removeOverlayViews(animated: true)
			return
		}

		powerMonitor.start()

		if isNotificationGlowEnabled {
			notificationMonitor.start()
		} else {
			isNotificationGlowActive = false
			notificationHideWorkItem?.cancel()
			notificationHideWorkItem = nil
			notificationMonitor.stop()
			glowView?.setLit(false, animated: true)
		}

		if isIdleEffectEnabled {
			startTouchEventMonitorIfNeeded()
			if resetIdleTimer {
				isIdleEffectVisible = false
				idleView?.setActive(false, animated: true)
				scheduleIdleTimerIfNeeded()
			}
		} else {
			isIdleEffectVisible = false
			idleTimer?.invalidate()
			idleTimer = nil
			idleView?.setActive(false, animated: true)
		}

		if isIdleEffectEnabled || isOnekoEnabled {
			startTouchEventMonitorIfNeeded()
		} else {
			stopTouchEventMonitor()
		}

		if !isOnekoEnabled {
			onekoView?.removeFromSuperview()
			onekoView = nil
		}

		updateOnekoPauseState()
		syncOverlayAppearances()
	}

	static let touchBarLitDidChangeNotification = Notification.Name("io.github.pock-live.touchBarLitDidChange")

	private func handleLitStateChange(_ isLit: Bool) {
		NotificationCenter.default.post(name: Self.touchBarLitDidChangeNotification, object: nil, userInfo: ["isLit": isLit])
		guard isAttached, isAnyFeatureEnabled else { return }
		if isLit {
			notificationMonitor.refreshAttachmentIfNeeded()
			installOverlayViewsIfPossible()
			if isIdleEffectEnabled {
				isIdleEffectVisible = false
				idleView?.setActive(false, animated: false)
				scheduleIdleTimerIfNeeded()
			}
			if isNotificationGlowActive && isNotificationGlowEnabled {
				glowView?.setLit(true, animated: true)
			}
		} else {
			idleTimer?.invalidate()
			idleTimer = nil
			isIdleEffectVisible = false
			idleView?.setActive(false, animated: false)
			glowView?.setLit(false, animated: false)
		}
		updateOnekoPauseState()
	}

	private func triggerNotificationGlow(force: Bool = false) {
		guard isAttached, force || isNotificationGlowEnabled else { return }
		Roger.info("[TouchBarEdgeGlowController] triggerNotificationGlow (force=\(force), lit=\(powerMonitor.isTouchBarLit))")
		installOverlayViewsIfPossible(forceGlowView: force)
		guard let glowView = glowView else { return }

		let style: EdgeGlowStyle = Preferences[.edgeGlowStyle]
		glowView.configure(style: style, color: Preferences.edgeGlowColor)

		isNotificationGlowActive = true
		if powerMonitor.isTouchBarLit {
			glowView.setLit(true, animated: true)
		}

		notificationHideWorkItem?.cancel()
		let duration = Preferences.edgeGlowNotificationDuration
		let work = DispatchWorkItem { [weak self] in
			guard let self = self else { return }
			self.isNotificationGlowActive = false
			self.glowView?.setLit(false, animated: true)
			if !self.isNotificationGlowEnabled {
				self.removeGlowViewOnly(animated: true)
			}
		}
		notificationHideWorkItem = work
		DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
	}

	private func scheduleIdleTimerIfNeeded() {
		idleTimer?.invalidate()
		idleTimer = nil
		guard isAttached,
			  isIdleEffectEnabled,
			  powerMonitor.isTouchBarLit,
			  !isIdleEffectVisible else {
			return
		}
		let delay = Preferences.touchBarIdleDelay
		idleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
			self?.activateIdleEffect()
		}
	}

	private func activateIdleEffect() {
		guard isAttached, isIdleEffectEnabled, powerMonitor.isTouchBarLit else { return }
		Roger.info("[TouchBarEdgeGlowController] activateIdleEffect")
		installOverlayViewsIfPossible()
		guard let idleView = idleView else { return }

		let style: EdgeGlowStyle = Preferences[.edgeGlowStyle]
		idleView.configure(style: style, color: Preferences.edgeGlowColor)
		isIdleEffectVisible = true
		idleView.setActive(true, animated: true)
		updateOnekoPauseState()
	}

	private func wakeFromIdle(animated: Bool = true) {
		if isIdleEffectVisible {
			Roger.info("[TouchBarEdgeGlowController] wakeFromIdle")
			isIdleEffectVisible = false
			idleView?.setActive(false, animated: animated)
		}
		updateOnekoPauseState()
		scheduleIdleTimerIfNeeded()
	}

	private func updateOnekoPauseState() {
		let shouldPause = !isOnekoEnabled || !powerMonitor.isTouchBarLit || isIdleEffectVisible
		onekoView?.setPaused(shouldPause)
	}

	private func startTouchEventMonitorIfNeeded() {
		guard touchEventMonitor == nil else { return }
		touchEventMonitor = NSEvent.addLocalMonitorForEvents(
			matching: [.directTouch, .leftMouseDown, .leftMouseDragged, .scrollWheel]
		) { [weak self] event in
			self?.handleLocalTouchBarEvent(event)
			return event
		}
	}

	private func stopTouchEventMonitor() {
		if let monitor = touchEventMonitor {
			NSEvent.removeMonitor(monitor)
			touchEventMonitor = nil
		}
	}

	private func handleLocalTouchBarEvent(_ event: NSEvent) {
		guard isAttached, (isIdleEffectEnabled || isOnekoEnabled) else { return }
		guard isTouchBarInteractionEvent(event) else { return }

		let touchPoint = onekoView.flatMap { resolveTouchBarPoint(from: event, in: $0) }
		if isOnekoEnabled, let touchPoint = touchPoint, event.type != .scrollWheel {
			onekoView?.moveToTouchPoint(touchPoint)
		}

		guard isIdleEffectEnabled else { return }
		if isIdleEffectVisible {
			let shouldWake: Bool
			if event.type == .directTouch {
				shouldWake = !event.touches(matching: .began, in: nil).isEmpty
			} else {
				shouldWake = true
			}
			if shouldWake {
				DispatchQueue.main.async { [weak self] in
					self?.wakeFromIdle(animated: true)
				}
			}
		} else {
			scheduleIdleTimerIfNeeded()
		}
	}

	private func resolveTouchBarPoint(from event: NSEvent, in targetView: NSView) -> CGPoint? {
		if event.type == .directTouch {
			let touches = event.allTouches().filter { $0.type == .direct }
			guard let touch = touches.first(where: { $0.phase == .began || $0.phase == .moved || $0.phase == .stationary }) ?? touches.first else {
				return nil
			}
			if targetView.window != nil {
				let loc = touch.location(in: targetView)
				if loc.x.isFinite && loc.y.isFinite && (loc != .zero || targetView.bounds.contains(loc)) {
					return loc
				}
			}
			let norm = touch.normalizedPosition
			if norm.x.isFinite && norm.y.isFinite && targetView.bounds.width > 0 {
				return CGPoint(x: norm.x * targetView.bounds.width, y: norm.y * targetView.bounds.height)
			}
			return nil
		}
		if let hostWindow = hostTouchBarView?.window, event.window === hostWindow {
			return targetView.convert(event.locationInWindow, from: nil)
		}
		return nil
	}

	private func isTouchBarInteractionEvent(_ event: NSEvent) -> Bool {
		if event.type == .directTouch {
			return true
		}
		if let hostWindow = hostTouchBarView?.window, event.window === hostWindow {
			return true
		}
		return false
	}

	private func installOverlayViewsIfPossible(forceGlowView: Bool = false) {
		guard let hostView = resolveHostTouchBarView() else { return }
		hostTouchBarView = hostView
		let backgroundView = findFunctionRowBackgroundView(in: hostView)
		let stackView = findTouchBarItemStackView(in: backgroundView ?? hostView)
		let containerView = stackView?.superview ?? backgroundView ?? hostView

		let style: EdgeGlowStyle = Preferences[.edgeGlowStyle]
		let color = Preferences.edgeGlowColor

		if isOnekoEnabled {
			let cat = onekoView ?? TouchBarOnekoView(frame: containerView.bounds)
			onekoView = cat
			cat.restingPositionsProvider = { [weak self, weak cat] in
				guard let self = self, let cat = cat else { return [] }
				return self.collectOnekoRestingPositionsX(in: cat)
			}
			placeSubview(cat, in: containerView, positionedAbove: stackView)
			updateOnekoPauseState()
		}

		if isIdleEffectEnabled {
			let idle = idleView ?? TouchBarIdleEffectView(frame: containerView.bounds)
			idleView = idle
			idle.onWakeInteraction = { [weak self] in
				self?.wakeFromIdle(animated: true)
			}
			idle.configure(style: style, color: color)
			placeSubview(idle, in: containerView, positionedAbove: onekoView ?? stackView)
			idle.setActive(isIdleEffectVisible && powerMonitor.isTouchBarLit, animated: false)
		}

		if isNotificationGlowEnabled || forceGlowView || isNotificationGlowActive {
			let glow = glowView ?? TouchBarEdgeGlowView(frame: containerView.bounds)
			glowView = glow
			glow.configure(style: style, color: color)
			placeSubview(glow, in: containerView, positionedAbove: idleView ?? onekoView ?? stackView)
			glow.setLit(isNotificationGlowActive && powerMonitor.isTouchBarLit, animated: false)
		}
	}

	private func placeSubview(_ view: NSView, in containerView: NSView, positionedAbove sibling: NSView?) {
		let needsAttach = view.superview !== containerView
		if needsAttach {
			view.removeFromSuperview()
			view.frame = containerView.bounds
			if let sibling = sibling, sibling.superview === containerView {
				containerView.addSubview(view, positioned: .above, relativeTo: sibling)
			} else {
				containerView.addSubview(view, positioned: .above, relativeTo: nil)
			}
		} else if containerView.subviews.last !== view && sibling == nil {
			containerView.addSubview(view, positioned: .above, relativeTo: nil)
		} else if let sibling = sibling,
				  sibling.superview === containerView,
				  let viewIndex = containerView.subviews.firstIndex(of: view),
				  let siblingIndex = containerView.subviews.firstIndex(of: sibling),
				  viewIndex < siblingIndex {
			containerView.addSubview(view, positioned: .above, relativeTo: sibling)
		}
		if view.frame != containerView.bounds {
			view.frame = containerView.bounds
		}
	}

	private func syncOverlayAppearances() {
		let style: EdgeGlowStyle = Preferences[.edgeGlowStyle]
		let color = Preferences.edgeGlowColor
		glowView?.configure(style: style, color: color)
		idleView?.configure(style: style, color: color)
	}

	private func collectOnekoRestingPositionsX(in catView: NSView) -> [CGFloat] {
		guard catView.bounds.width > 20,
			  let hostView = hostTouchBarView ?? resolveHostTouchBarView(),
			  let stackView = findTouchBarItemStackView(in: findFunctionRowBackgroundView(in: hostView) ?? hostView) else {
			return []
		}
		var occupied: [(minX: CGFloat, maxX: CGFloat)] = []
		for item in stackView.arrangedSubviews where !item.isHidden && item.bounds.width > 2 {
			let itemRect = catView.convert(item.bounds, from: item)
			guard itemRect.maxX > 0, itemRect.minX < catView.bounds.width else { continue }
			if let collection = item.recursiveSubviews.compactMap({ $0 as? NSCollectionView }).first {
				let cellBoxes: [(minX: CGFloat, maxX: CGFloat)] = collection.visibleItems().compactMap { cell in
					let view = cell.view
					guard !view.isHidden, view.bounds.width > 2 else { return nil }
					let rect = catView.convert(view.bounds, from: view)
					let left = max(itemRect.minX, rect.minX)
					let right = min(itemRect.maxX, rect.maxX)
					return right - left > 4 ? (left, right) : nil
				}
				if !cellBoxes.isEmpty {
					occupied.append(contentsOf: cellBoxes)
					continue
				}
			}
			occupied.append((max(0, itemRect.minX), min(catView.bounds.width, itemRect.maxX)))
		}
		occupied.sort { $0.minX < $1.minX }
		guard !occupied.isEmpty else { return [] }

		var anchors: [CGFloat] = []
		if occupied[0].minX >= 6 {
			anchors.append(max(6, occupied[0].minX - 5))
		}
		for idx in 0..<(occupied.count - 1) {
			let left = occupied[idx].maxX
			let right = occupied[idx + 1].minX
			let gap = right - left
			if gap >= 16 {
				anchors.append(left + 6)
				anchors.append((left + right) * 0.5)
				anchors.append(right - 6)
			} else if gap >= -3 {
				anchors.append((left + right) * 0.5)
			}
		}
		if let last = occupied.last, catView.bounds.width - last.maxX >= 6 {
			anchors.append(min(catView.bounds.width - 6, last.maxX + 5))
		}
		return anchors
	}

	private func findFunctionRowBackgroundView(in root: NSView) -> NSView? {
		guard let backgroundClass = NSClassFromString("NSFunctionRowBackgroundColorView") else {
			return nil
		}
		if object_getClass(root) === backgroundClass {
			return root
		}
		return root.recursiveSubviews.first { object_getClass($0) === backgroundClass }
	}

	private func findTouchBarItemStackView(in root: NSView) -> NSStackView? {
		if let containerClass = NSClassFromString("NSTouchBarItemContainerView"),
		   let stack = root.recursiveSubviews.compactMap({ $0 as? NSStackView }).first(where: { stack in
			   stack.arrangedSubviews.contains { $0.isKind(of: containerClass) }
		   }) {
			return stack
		}
		return root.subviews.compactMap { $0 as? NSStackView }.first
	}

	private func cancelTimers() {
		notificationHideWorkItem?.cancel()
		notificationHideWorkItem = nil
		idleTimer?.invalidate()
		idleTimer = nil
	}

	private func removeGlowViewOnly(animated: Bool) {
		guard let view = glowView else { return }
		if animated {
			view.setLit(false, animated: true)
			async(after: 0.28) { [weak self, weak view] in
				guard let self = self, let view = view else { return }
				if !self.isNotificationGlowActive && !self.isNotificationGlowEnabled {
					view.removeFromSuperview()
					if self.glowView === view {
						self.glowView = nil
					}
				}
			}
		} else {
			view.setLit(false, animated: false)
			view.removeFromSuperview()
			glowView = nil
		}
	}

	private func removeOverlayViews(animated: Bool) {
		removeGlowViewOnly(animated: animated)
		onekoView?.removeFromSuperview()
		onekoView = nil
		guard let idle = idleView else { return }
		if animated {
			idle.setActive(false, animated: true)
			async(after: 0.25) { [weak self, weak idle] in
				guard let self = self, let idle = idle else { return }
				if !self.isIdleEffectEnabled || !self.isAttached {
					idle.removeFromSuperview()
					if self.idleView === idle {
						self.idleView = nil
					}
				}
			}
		} else {
			idle.setActive(false, animated: false)
			idle.removeFromSuperview()
			idleView = nil
		}
	}

	private func resolveHostTouchBarView() -> NSView? {
		let topViews = PockTopLevelFunctionRowViews()
		guard !topViews.isEmpty else {
			return nil
		}
		if let itemViews = viewsProvider?(), !itemViews.isEmpty {
			if let matched = topViews.first(where: { candidate in
				itemViews.contains(where: { $0.isDescendant(of: candidate) })
			}) {
				return matched
			}
		}
		return topViews.last
	}
}
