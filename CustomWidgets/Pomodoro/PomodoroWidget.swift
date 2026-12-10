//
//  PomodoroWidget.swift
//  Pomodoro
//

import AppKit
import Foundation
import PockKit

private enum PomodoroPhase: Int, CaseIterable {
	case focus = 0
	case shortBreak = 1
	case longBreak = 2

	var duration: TimeInterval {
		switch self {
		case .focus: return 25 * 60
		case .shortBreak: return 5 * 60
		case .longBreak: return 15 * 60
		}
	}

	var shortTitle: String {
		switch self {
		case .focus: return "FOCO"
		case .shortBreak: return "PAUSA"
		case .longBreak: return "LONGA"
		}
	}

	var symbolName: String {
		switch self {
		case .focus: return "flame.fill"
		case .shortBreak: return "cup.and.saucer.fill"
		case .longBreak: return "leaf.fill"
		}
	}

	var accentColor: NSColor {
		switch self {
		case .focus: return NSColor(srgbRed: 1.00, green: 0.34, blue: 0.40, alpha: 1.0)
		case .shortBreak: return NSColor(srgbRed: 0.20, green: 0.84, blue: 0.48, alpha: 1.0)
		case .longBreak: return NSColor(srgbRed: 0.22, green: 0.72, blue: 1.00, alpha: 1.0)
		}
	}

	var next: PomodoroPhase {
		let all = Self.allCases
		return all[(rawValue + 1) % all.count]
	}
}

private final class PomodoroEngine {
	static let shared = PomodoroEngine()

	private enum Keys {
		static let phase = "io.github.pock-live.pomodoro.phase"
		static let isRunning = "io.github.pock-live.pomodoro.isRunning"
		static let endTimestamp = "io.github.pock-live.pomodoro.endTimestamp"
		static let pausedRemaining = "io.github.pock-live.pomodoro.pausedRemaining"
	}

	private(set) var phase: PomodoroPhase = .focus
	private(set) var isRunning = false
	private(set) var flashTicksRemaining = 0
	private var endTimestamp: TimeInterval = 0
	private var pausedRemaining: TimeInterval = PomodoroPhase.focus.duration
	private var timer: Timer?
	private let observers = NSHashTable<PomodoroTouchBarView>.weakObjects()

	var remainingSeconds: TimeInterval {
		if isRunning {
			return max(0, endTimestamp - Date().timeIntervalSinceReferenceDate)
		}
		return pausedRemaining
	}

	private init() {
		restoreState()
		syncTimerState()
	}

	func addObserver(_ view: PomodoroTouchBarView) {
		if !observers.contains(view) {
			observers.add(view)
		}
		reconcileClock()
	}

	func removeObserver(_ view: PomodoroTouchBarView) {
		observers.remove(view)
	}

	func reconcileClock() {
		if isRunning && remainingSeconds <= 0 {
			completePhase(playSound: false)
			return
		}
		syncTimerState()
	}

	func toggleStartPause() {
		flashTicksRemaining = 0
		if isRunning {
			pausedRemaining = max(1, remainingSeconds)
			isRunning = false
			endTimestamp = 0
		} else {
			let remaining = pausedRemaining > 0 ? pausedRemaining : phase.duration
			endTimestamp = Date().timeIntervalSinceReferenceDate + remaining
			isRunning = true
		}
		persistState()
		syncTimerState()
		notifyObservers()
	}

	func switchOrResetPhase() {
		flashTicksRemaining = 0
		if isRunning {
			isRunning = false
			endTimestamp = 0
			pausedRemaining = phase.duration
		} else {
			phase = phase.next
			pausedRemaining = phase.duration
		}
		persistState()
		syncTimerState()
		notifyObservers()
	}

	private func restoreState() {
		let defaults = UserDefaults.standard
		if defaults.object(forKey: Keys.phase) != nil,
		   let storedPhase = PomodoroPhase(rawValue: defaults.integer(forKey: Keys.phase)) {
			phase = storedPhase
		} else {
			phase = .focus
		}

		let storedRemaining = defaults.object(forKey: Keys.pausedRemaining) != nil
			? defaults.double(forKey: Keys.pausedRemaining)
			: phase.duration
		pausedRemaining = storedRemaining > 0 ? storedRemaining : phase.duration

		let running = defaults.bool(forKey: Keys.isRunning)
		let storedEnd = defaults.double(forKey: Keys.endTimestamp)
		if running && storedEnd > 0 {
			let remaining = storedEnd - Date().timeIntervalSinceReferenceDate
			if remaining > 0 {
				isRunning = true
				endTimestamp = storedEnd
			} else {
				isRunning = false
				endTimestamp = 0
				phase = phase == .focus ? .shortBreak : .focus
				pausedRemaining = phase.duration
				persistState()
			}
		} else {
			isRunning = false
			endTimestamp = 0
		}
	}

	private func persistState() {
		let defaults = UserDefaults.standard
		defaults.set(phase.rawValue, forKey: Keys.phase)
		defaults.set(isRunning, forKey: Keys.isRunning)
		defaults.set(endTimestamp, forKey: Keys.endTimestamp)
		defaults.set(pausedRemaining, forKey: Keys.pausedRemaining)
	}

	private var timerInterval: TimeInterval = 0

	private func syncTimerState() {
		let needsTick = isRunning || flashTicksRemaining > 0
		guard needsTick else {
			timer?.invalidate()
			timer = nil
			timerInterval = 0
			return
		}
		let desiredInterval: TimeInterval = flashTicksRemaining > 0 ? 0.5 : 1.0
		if timer != nil && timerInterval == desiredInterval {
			return
		}
		timer?.invalidate()
		timerInterval = desiredInterval
		let created = Timer(timeInterval: desiredInterval, repeats: true) { [weak self] _ in
			self?.tick()
		}
		created.tolerance = desiredInterval * 0.15
		RunLoop.main.add(created, forMode: .common)
		timer = created
	}

	private func tick() {
		if isRunning && remainingSeconds <= 0 {
			completePhase(playSound: true)
			return
		}
		if flashTicksRemaining > 0 {
			flashTicksRemaining -= 1
			if flashTicksRemaining == 0 && !isRunning {
				syncTimerState()
			}
		}
		notifyObservers()
	}

	private func completePhase(playSound: Bool) {
		isRunning = false
		endTimestamp = 0
		if playSound {
			flashTicksRemaining = 8
			NSSound(named: "Glass")?.play()
		}
		phase = phase == .focus ? .shortBreak : .focus
		pausedRemaining = phase.duration
		persistState()
		syncTimerState()
		notifyObservers()
	}

	private func notifyObservers() {
		for view in observers.allObjects {
			view.refreshFromEngine()
		}
	}
}

private final class PomodoroTouchBarView: NSView {
	private let engine = PomodoroEngine.shared

	private var lastRenderedKey: String = ""

	private let capsuleLayer = CALayer()
	private let progressLayer = CALayer()
	private let mainArea = NSView()
	private let cycleButton = NSButton()
	private let iconView = NSImageView()
	private let phaseLabel = NSTextField(labelWithString: "")
	private let timeLabel = NSTextField(labelWithString: "")

	override var intrinsicContentSize: NSSize {
		return NSSize(width: 82, height: 30)
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setupUI()
		engine.addObserver(self)
		refreshFromEngine()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setupUI()
		engine.addObserver(self)
		refreshFromEngine()
	}

	deinit {
		engine.removeObserver(self)
	}

	override func layout() {
		super.layout()
		let capsuleRect = bounds.insetBy(dx: 1, dy: 2)
		capsuleLayer.frame = capsuleRect
		mainArea.frame = NSRect(x: 0, y: 0, width: max(48, bounds.width - 19), height: bounds.height)
		cycleButton.frame = NSRect(x: bounds.width - 19, y: 2, width: 18, height: 26)
		updateProgressGeometry()
	}

	func handleWillAppear() {
		engine.addObserver(self)
		engine.reconcileClock()
		refreshFromEngine()
	}

	func handleDidDisappear() {
		// Timer stays owned by PomodoroEngine.shared so counting continues uninterrupted.
	}

	func refreshFromEngine() {
		let phase = engine.phase
		let remaining = engine.remainingSeconds
		let running = engine.isRunning
		let flashTicks = engine.flashTicksRemaining

		let totalSeconds = Int(ceil(remaining))
		let renderKey = "\(phase.rawValue)|\(totalSeconds)|\(running)|\(flashTicks)"
		guard lastRenderedKey != renderKey else { return }
		lastRenderedKey = renderKey

		let minutes = totalSeconds / 60
		let seconds = totalSeconds % 60
		timeLabel.stringValue = String(format: "%02d:%02d", minutes, seconds)

		let stateSuffix = running ? "" : " · II"
		phaseLabel.stringValue = phase.shortTitle + stateSuffix

		if #available(macOS 11.0, *) {
			iconView.image = NSImage(systemSymbolName: phase.symbolName, accessibilityDescription: phase.shortTitle)
		}
		iconView.contentTintColor = phase.accentColor

		if flashTicks > 0 && flashTicks % 2 == 1 {
			capsuleLayer.backgroundColor = phase.accentColor.withAlphaComponent(0.55).cgColor
		} else {
			capsuleLayer.backgroundColor = NSColor(white: 0.14, alpha: 1.0).cgColor
		}
		capsuleLayer.borderColor = (running ? phase.accentColor.withAlphaComponent(0.75) : NSColor.white.withAlphaComponent(0.14)).cgColor
		updateProgressGeometry()
	}

	private func setupUI() {
		wantsLayer = true
		layer?.masksToBounds = false

		capsuleLayer.cornerRadius = 6.5
		capsuleLayer.masksToBounds = true
		capsuleLayer.backgroundColor = NSColor(white: 0.14, alpha: 1.0).cgColor
		capsuleLayer.borderWidth = 0.75
		capsuleLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

		progressLayer.cornerRadius = 0
		capsuleLayer.addSublayer(progressLayer)
		layer?.addSublayer(capsuleLayer)

		iconView.imageScaling = .scaleProportionallyDown
		iconView.translatesAutoresizingMaskIntoConstraints = false

		phaseLabel.font = NSFont.systemFont(ofSize: 7.5, weight: .bold)
		phaseLabel.textColor = NSColor.white.withAlphaComponent(0.68)
		phaseLabel.translatesAutoresizingMaskIntoConstraints = false

		timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
		timeLabel.textColor = .white
		timeLabel.translatesAutoresizingMaskIntoConstraints = false

		let textStack = NSStackView(views: [phaseLabel, timeLabel])
		textStack.orientation = .vertical
		textStack.alignment = .leading
		textStack.spacing = -2
		textStack.translatesAutoresizingMaskIntoConstraints = false

		mainArea.addSubview(iconView)
		mainArea.addSubview(textStack)
		addSubview(mainArea)

		NSLayoutConstraint.activate([
			iconView.leadingAnchor.constraint(equalTo: mainArea.leadingAnchor, constant: 5),
			iconView.centerYAnchor.constraint(equalTo: mainArea.centerYAnchor),
			iconView.widthAnchor.constraint(equalToConstant: 12),
			iconView.heightAnchor.constraint(equalToConstant: 12),

			textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 3),
			textStack.centerYAnchor.constraint(equalTo: mainArea.centerYAnchor)
		])

		let directTap = NSClickGestureRecognizer(target: self, action: #selector(toggleStartPause))
		directTap.allowedTouchTypes = .direct
		mainArea.addGestureRecognizer(directTap)
		mainArea.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleStartPause)))

		cycleButton.isBordered = false
		cycleButton.bezelStyle = .regularSquare
		cycleButton.title = ""
		if #available(macOS 11.0, *) {
			cycleButton.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Switch Pomodoro mode")
		}
		cycleButton.contentTintColor = NSColor.white.withAlphaComponent(0.72)
		cycleButton.target = self
		cycleButton.action = #selector(switchOrResetPhase)
		let cycleDirect = NSClickGestureRecognizer(target: self, action: #selector(switchOrResetPhase))
		cycleDirect.allowedTouchTypes = .direct
		cycleButton.addGestureRecognizer(cycleDirect)
		addSubview(cycleButton)
	}

	@objc private func toggleStartPause() {
		engine.toggleStartPause()
	}

	@objc private func switchOrResetPhase() {
		engine.switchOrResetPhase()
	}

	private func updateProgressGeometry() {
		let phase = engine.phase
		let total = max(1, phase.duration)
		let elapsedFraction = max(0, min(1, 1.0 - (engine.remainingSeconds / total)))
		let fullWidth = capsuleLayer.bounds.width
		let barHeight = capsuleLayer.bounds.height

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		progressLayer.backgroundColor = phase.accentColor.withAlphaComponent(engine.isRunning ? 0.28 : 0.16).cgColor
		progressLayer.frame = CGRect(x: 0, y: 0, width: fullWidth * CGFloat(elapsedFraction), height: barHeight)
		CATransaction.commit()
	}
}

public class PomodoroWidget: NSObject, PKWidget {
	public static var identifier: String { "io.github.pock-live.widget.Pomodoro" }
	public var customizationLabel: String = "Pomodoro"
	public var view: NSView!

	private var pomodoroView: PomodoroTouchBarView?

	public required override init() {
		super.init()
		let contentView = PomodoroTouchBarView(frame: NSRect(x: 0, y: 0, width: 82, height: 30))
		self.pomodoroView = contentView
		self.view = contentView
	}

	public func viewWillAppear() {
		pomodoroView?.handleWillAppear()
	}

	public func viewDidDisappear() {
		pomodoroView?.handleDidDisappear()
	}
}
