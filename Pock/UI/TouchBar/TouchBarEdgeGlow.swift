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

		let timer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
			self?.handleHardwareBacklightUpdate()
		}
		timer.tolerance = 0.25
		reconcileTimer = timer
		RunLoop.main.add(timer, forMode: .common)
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
		if lit && style == .rainbow {
			startRainbowAnimationIfNeeded()
		}

		let targetOpacity: Float = lit ? 1.0 : 0.0
		if animated {
			CATransaction.begin()
			CATransaction.setAnimationDuration(lit ? 0.35 : 0.25)
			CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: lit ? .easeOut : .easeIn))
			CATransaction.setCompletionBlock { [weak self] in
				guard let self = self, !self.isLit else { return }
				self.stopRainbowAnimation()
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

	private static let widgetScale: CGFloat = 0.85
	private static let horizontalEdgeInset: CGFloat = 3.5

	private let powerMonitor = TouchBarPowerMonitor()
	private var glowView: TouchBarEdgeGlowView?
	private var isAttached = false
	private var attachGeneration = 0
	private var viewsProvider: (() -> [NSView])?
	private weak var scaledStackView: NSStackView?
	private var scaledViews: [NSView] = []
	private var frameObservers: [NSObjectProtocol] = []
	private var isApplyingContentScaling = false

	private init() {
		powerMonitor.onLitStateChange = { [weak self] isLit in
			self?.handleLitStateChange(isLit)
		}
		NotificationCenter.default.addObserver(
			self,
			selector: #selector(handleSettingsDidChange),
			name: .edgeGlowSettingsDidChange,
			object: nil
		)
	}

	deinit {
		NotificationCenter.default.removeObserver(self)
		resetContentScaling()
		powerMonitor.stop()
	}

	func attach(preferringItemViews viewsProvider: @escaping () -> [NSView]) {
		self.viewsProvider = viewsProvider
		isAttached = true
		attachGeneration += 1
		let generation = attachGeneration

		guard Preferences[.edgeGlowEnabled] as Bool else {
			removeGlowView(animated: false)
			resetContentScaling()
			powerMonitor.stop()
			return
		}

		powerMonitor.start()
		[0.0, 0.05, 0.15, 0.35, 0.75].forEach { delay in
			async(after: delay) { [weak self] in
				guard let self = self,
					  self.isAttached,
					  self.attachGeneration == generation,
					  Preferences[.edgeGlowEnabled] as Bool else {
					return
				}
				self.installGlowViewIfPossible()
			}
		}
	}

	func detach() {
		isAttached = false
		attachGeneration += 1
		viewsProvider = nil
		removeGlowView(animated: false)
		resetContentScaling()
		powerMonitor.stop()
	}

	@objc private func handleSettingsDidChange() {
		guard isAttached else { return }
		if Preferences[.edgeGlowEnabled] as Bool {
			powerMonitor.start()
			installGlowViewIfPossible()
		} else {
			removeGlowView(animated: true)
			resetContentScaling()
			powerMonitor.stop()
		}
	}

	private func handleLitStateChange(_ isLit: Bool) {
		guard isAttached, Preferences[.edgeGlowEnabled] as Bool else { return }
		if isLit, glowView?.superview == nil {
			installGlowViewIfPossible()
		}
		glowView?.setLit(isLit, animated: true)
	}

	private func installGlowViewIfPossible() {
		guard let hostView = resolveHostTouchBarView() else { return }
		let backgroundView = findFunctionRowBackgroundView(in: hostView)
		let stackView = findTouchBarItemStackView(in: backgroundView ?? hostView)
		let containerView = stackView?.superview ?? backgroundView ?? hostView

		let view = glowView ?? TouchBarEdgeGlowView(frame: containerView.bounds)
		glowView = view

		let style: EdgeGlowStyle = Preferences[.edgeGlowStyle]
		view.configure(style: style, color: Preferences.edgeGlowColor)

		let wasNewlyAdded = view.superview !== containerView
		if let stackView = stackView, stackView.superview === containerView {
			if wasNewlyAdded {
				view.removeFromSuperview()
				view.frame = containerView.bounds
				containerView.addSubview(view, positioned: .below, relativeTo: stackView)
			}
		} else if wasNewlyAdded {
			view.removeFromSuperview()
			view.frame = containerView.bounds
			containerView.addSubview(view, positioned: .above, relativeTo: nil)
		} else if containerView.subviews.last !== view {
			containerView.addSubview(view, positioned: .above, relativeTo: nil)
		}
		if view.frame != containerView.bounds {
			view.frame = containerView.bounds
		}

		applyContentScaling(to: stackView)
		view.setLit(powerMonitor.isTouchBarLit, animated: wasNewlyAdded)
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

	private func applyContentScaling(to stackView: NSStackView?) {
		guard let stackView = stackView, !isApplyingContentScaling else { return }
		isApplyingContentScaling = true
		defer { isApplyingContentScaling = false }

		clearFrameObservers()
		scaledStackView = stackView
		if stackView.edgeInsets.left != Self.horizontalEdgeInset || stackView.edgeInsets.right != Self.horizontalEdgeInset {
			stackView.edgeInsets = NSEdgeInsets(top: 0, left: Self.horizontalEdgeInset, bottom: 0, right: Self.horizontalEdgeInset)
		}

		var targets: [NSView] = []
		for itemView in stackView.arrangedSubviews {
			if let scrollView = itemView.recursiveSubviews.compactMap({ $0 as? NSScrollView }).first,
			   let docStack = scrollView.documentView as? NSStackView {
				targets.append(contentsOf: docStack.arrangedSubviews)
				observeFrame(of: docStack)
			} else {
				targets.append(itemView)
			}
		}

		observeFrame(of: stackView)
		scaledViews = targets
		for target in targets {
			applyCenteredSublayerScale(Self.widgetScale, to: target)
			observeFrame(of: target)
		}
	}

	private func applyCenteredSublayerScale(_ scale: CGFloat, to view: NSView) {
		view.wantsLayer = true
		guard let layer = view.layer else { return }
		let bounds = view.bounds
		guard bounds.width > 0, bounds.height > 0 else { return }
		let tx = bounds.midX * (1 - scale)
		let ty = bounds.midY * (1 - scale)
		var transform = CATransform3DMakeTranslation(tx, ty, 0)
		transform = CATransform3DScale(transform, scale, scale, 1)
		guard !CATransform3DEqualToTransform(layer.sublayerTransform, transform) else { return }
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		layer.sublayerTransform = transform
		CATransaction.commit()
	}

	private func observeFrame(of view: NSView) {
		view.postsFrameChangedNotifications = true
		let token = NotificationCenter.default.addObserver(
			forName: NSView.frameDidChangeNotification,
			object: view,
			queue: .main
		) { [weak self] _ in
			DispatchQueue.main.async {
				guard let self = self, self.isAttached, Preferences[.edgeGlowEnabled] as Bool else { return }
				self.applyContentScaling(to: self.scaledStackView)
			}
		}
		frameObservers.append(token)
	}

	private func clearFrameObservers() {
		for token in frameObservers {
			NotificationCenter.default.removeObserver(token)
		}
		frameObservers.removeAll()
	}

	private func resetContentScaling() {
		clearFrameObservers()
		scaledStackView?.edgeInsets = .zero
		scaledStackView = nil
		for view in scaledViews {
			CATransaction.begin()
			CATransaction.setDisableActions(true)
			view.layer?.sublayerTransform = CATransform3DIdentity
			CATransaction.commit()
		}
		scaledViews.removeAll()
	}

	private func removeGlowView(animated: Bool) {
		guard let view = glowView else { return }
		if animated {
			view.setLit(false, animated: true)
			async(after: 0.28) { [weak self, weak view] in
				guard let self = self, let view = view else { return }
				if !(Preferences[.edgeGlowEnabled] as Bool) || !self.isAttached {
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

	private func resolveHostTouchBarView() -> NSView? {
		guard let topViews = NSFunctionRow._topLevelViews() as? [NSView], !topViews.isEmpty else {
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
