//
//  EqualizerMusicWidget.swift
//  EqualizerMusic
//

import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import IOKit.hidsystem
import PockKit
import QuartzCore

private enum MediaCommand: UInt32 {
	case togglePlayPause = 2
	case nextTrack = 4
	case previousTrack = 5
}

private struct NowPlayingTrack {
	let title: String
	let artist: String
	let artwork: NSImage?
	let isPlaying: Bool
}

private enum MediaRemoteBridge {
	private typealias GetInfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
	private typealias IsPlayingFn = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
	private typealias SendCommandFn = @convention(c) (UInt32, AnyObject?) -> Bool

	private static let handle: UnsafeMutableRawPointer? = {
		dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)
	}()

	private static let getNowPlayingInfoFn: GetInfoFn? = {
		guard let handle = handle, let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") else { return nil }
		return unsafeBitCast(sym, to: GetInfoFn.self)
	}()

	private static let getIsPlayingFn: IsPlayingFn? = {
		guard let handle = handle, let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else { return nil }
		return unsafeBitCast(sym, to: IsPlayingFn.self)
	}()

	private static let sendCommandFn: SendCommandFn? = {
		guard let handle = handle, let sym = dlsym(handle, "MRMediaRemoteSendCommand") else { return nil }
		return unsafeBitCast(sym, to: SendCommandFn.self)
	}()

	private static var cachedArtworkData: Data?
	private static var cachedArtworkImage: NSImage?
	private static let artworkLock = NSLock()

	static func fetchNowPlaying(completion: @escaping (NowPlayingTrack?) -> Void) {
		guard let getInfo = getNowPlayingInfoFn else {
			completion(nil)
			return
		}
		getInfo(DispatchQueue.global(qos: .utility)) { info in
			let rawTitle = (info["kMRMediaRemoteNowPlayingInfoTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			let rawArtist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
			let playbackRate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue
			var artworkImage: NSImage?
			if let artData = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data {
				artworkLock.lock()
				if cachedArtworkData == artData, let existing = cachedArtworkImage {
					artworkImage = existing
				} else {
					let decoded = NSImage(data: artData)
					cachedArtworkData = artData
					cachedArtworkImage = decoded
					artworkImage = decoded
				}
				artworkLock.unlock()
			}

			let finish: (Bool) -> Void = { playing in
				let systemAudioActive = isDefaultAudioOutputRunning()
				let effectivePlaying = playing || (playbackRate ?? 0) > 0.01 || (!rawTitle.isEmpty && playbackRate == nil && systemAudioActive)
				if rawTitle.isEmpty && !systemAudioActive {
					DispatchQueue.main.async { completion(nil) }
					return
				}
				let track = NowPlayingTrack(
					title: rawTitle.isEmpty ? "Áudio em execução" : rawTitle,
					artist: rawArtist,
					artwork: artworkImage,
					isPlaying: effectivePlaying
				)
				DispatchQueue.main.async { completion(track) }
			}

			if let getPlaying = getIsPlayingFn {
				getPlaying(DispatchQueue.global(qos: .utility)) { playing in
					finish(playing)
				}
			} else {
				finish((playbackRate ?? 0) > 0.01)
			}
		}
	}

	static func send(_ command: MediaCommand) {
		if let sendCommand = sendCommandFn, sendCommand(command.rawValue, nil) {
			return
		}
		let nxKey: Int32
		switch command {
		case .togglePlayPause: nxKey = NX_KEYTYPE_PLAY
		case .nextTrack: nxKey = NX_KEYTYPE_NEXT
		case .previousTrack: nxKey = NX_KEYTYPE_PREVIOUS
		}
		postMediaKey(nxKey)
	}

	private static func postMediaKey(_ keyCode: Int32) {
		for isDown in [true, false] {
			let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0xA00 : 0xB00)
			let data1 = Int((keyCode << 16) | ((isDown ? 0xA : 0xB) << 8))
			if let event = NSEvent.otherEvent(
				with: .systemDefined,
				location: .zero,
				modifierFlags: flags,
				timestamp: ProcessInfo.processInfo.systemUptime,
				windowNumber: 0,
				context: nil,
				subtype: 8,
				data1: data1,
				data2: -1
			)?.cgEvent {
				event.post(tap: .cghidEventTap)
			}
		}
	}

	private static func isDefaultAudioOutputRunning() -> Bool {
		var deviceID = AudioDeviceID(kAudioObjectUnknown)
		var size = UInt32(MemoryLayout<AudioDeviceID>.size)
		var addr = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDefaultOutputDevice,
			mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain
		)
		let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
		guard status == noErr, deviceID != kAudioObjectUnknown else { return false }

		var isRunning: UInt32 = 0
		size = UInt32(MemoryLayout<UInt32>.size)
		var runAddr = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
			mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain
		)
		guard AudioObjectGetPropertyData(deviceID, &runAddr, 0, nil, &size, &isRunning) == noErr else {
			return false
		}
		return isRunning != 0
	}
}

private final class EqualizerBarsView: NSView {
	private static let barCount = 7
	private static let barColors: [NSColor] = [
		NSColor(srgbRed: 0.12, green: 0.88, blue: 0.62, alpha: 1.0),
		NSColor(srgbRed: 0.08, green: 0.84, blue: 0.86, alpha: 1.0),
		NSColor(srgbRed: 0.24, green: 0.66, blue: 1.00, alpha: 1.0),
		NSColor(srgbRed: 0.56, green: 0.44, blue: 1.00, alpha: 1.0),
		NSColor(srgbRed: 0.86, green: 0.34, blue: 0.92, alpha: 1.0),
		NSColor(srgbRed: 1.00, green: 0.36, blue: 0.56, alpha: 1.0),
		NSColor(srgbRed: 1.00, green: 0.58, blue: 0.24, alpha: 1.0)
	]

	private var barLayers: [CALayer] = []
	private var phases: [CGFloat] = (0..<barCount).map { CGFloat($0) * 0.85 }
	private var animTimer: Timer?
	private var isAnimating = false

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setupBars()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setupBars()
	}

	deinit {
		stop()
	}

	override func layout() {
		super.layout()
		layoutBars(animated: false)
	}

	func setPlaying(_ playing: Bool) {
		guard isAnimating != playing else { return }
		isAnimating = playing
		if playing {
			guard animTimer == nil else { return }
			let timer = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in
				self?.tick()
			}
			timer.tolerance = 0.025
			RunLoop.main.add(timer, forMode: .common)
			animTimer = timer
		} else {
			stop()
			layoutBars(animated: true)
		}
	}

	func stop() {
		animTimer?.invalidate()
		animTimer = nil
	}

	private func setupBars() {
		wantsLayer = true
		for idx in 0..<Self.barCount {
			let bar = CALayer()
			bar.backgroundColor = Self.barColors[idx % Self.barColors.count].cgColor
			bar.cornerRadius = 1.0
			layer?.addSublayer(bar)
			barLayers.append(bar)
		}
	}

	private func tick() {
		for idx in 0..<Self.barCount {
			phases[idx] += CGFloat.random(in: 0.45...0.95)
		}
		layoutBars(animated: true)
	}

	private func layoutBars(animated: Bool) {
		let barWidth: CGFloat = 2.2
		let spacing: CGFloat = 1.6
		let maxHeight = max(6, bounds.height - 8)
		let startX: CGFloat = 1
		let baseY: CGFloat = 4

		CATransaction.begin()
		CATransaction.setAnimationDuration(animated ? 0.125 : 0.0)
		CATransaction.setDisableActions(!animated)
		for idx in 0..<barLayers.count {
			let heightFraction: CGFloat
			if isAnimating {
				let wave = (sin(phases[idx]) + 1.0) * 0.5
				let jitter = CGFloat.random(in: 0.15...1.0)
				heightFraction = 0.22 + 0.78 * (0.6 * wave + 0.4 * jitter)
			} else {
				heightFraction = 0.18
			}
			let height = max(3, maxHeight * heightFraction)
			barLayers[idx].frame = CGRect(
				x: startX + CGFloat(idx) * (barWidth + spacing),
				y: baseY,
				width: barWidth,
				height: height
			)
		}
		CATransaction.commit()
	}
}

private final class EqualizerMusicTouchBarView: NSView {
	private static let litNotification = Notification.Name("io.github.pock-live.touchBarLitDidChange")

	private var track: NowPlayingTrack?
	private var pollTimer: Timer?
	private var litObserver: NSObjectProtocol?
	private var mediaObservers: [NSObjectProtocol] = []
	private var isMonitoring = false
	private var isTouchBarLit = true
	private var lastUIKey: String = ""
	private var lastArtworkRef: NSImage?

	private let bgLayer = CALayer()
	private let prevButton = NSButton()
	private let nextButton = NSButton()
	private let centerArea = NSView()
	private let artworkView = NSImageView()
	private let equalizerView = EqualizerBarsView(frame: NSRect(x: 0, y: 0, width: 28, height: 26))
	private let titleLabel = NSTextField(labelWithString: "Sem mídia")
	private let subtitleLabel = NSTextField(labelWithString: "Toque ⏯")

	override var intrinsicContentSize: NSSize {
		return NSSize(width: 196, height: 30)
	}

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		setupUI()
	}

	required init?(coder: NSCoder) {
		super.init(coder: coder)
		setupUI()
	}

	deinit {
		stopMonitoring()
	}

	override func layout() {
		super.layout()
		bgLayer.frame = bounds.insetBy(dx: 1, dy: 2)
		prevButton.frame = NSRect(x: 3, y: 2, width: 20, height: 26)
		nextButton.frame = NSRect(x: bounds.width - 23, y: 2, width: 20, height: 26)
		centerArea.frame = NSRect(x: 23, y: 0, width: max(60, bounds.width - 46), height: bounds.height)
	}

	func startMonitoring() {
		isMonitoring = true
		if litObserver == nil {
			litObserver = NotificationCenter.default.addObserver(
				forName: Self.litNotification,
				object: nil,
				queue: .main
			) { [weak self] note in
				guard let self = self else { return }
				let lit = (note.userInfo?["isLit"] as? Bool) ?? true
				guard self.isTouchBarLit != lit else { return }
				self.isTouchBarLit = lit
				if lit && self.isMonitoring {
					self.schedulePollTimerIfNeeded()
					self.pollNowPlaying()
				} else {
					self.pollTimer?.invalidate()
					self.pollTimer = nil
					self.equalizerView.setPlaying(false)
				}
			}
		}
		if mediaObservers.isEmpty {
			let dnc = DistributedNotificationCenter.default()
			for name in [NSNotification.Name("com.apple.Music.playerInfo"), NSNotification.Name("com.spotify.client.PlaybackStateChanged")] {
				let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
					guard let self = self, self.isMonitoring, self.isTouchBarLit else { return }
					self.pollNowPlaying()
				}
				mediaObservers.append(obs)
			}
		}
		guard isTouchBarLit else { return }
		schedulePollTimerIfNeeded()
		pollNowPlaying()
	}

	private func schedulePollTimerIfNeeded() {
		guard pollTimer == nil else { return }
		let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
			self?.pollNowPlaying()
		}
		timer.tolerance = 0.75
		RunLoop.main.add(timer, forMode: .common)
		pollTimer = timer
	}

	func stopMonitoring() {
		isMonitoring = false
		pollTimer?.invalidate()
		pollTimer = nil
		if let observer = litObserver {
			NotificationCenter.default.removeObserver(observer)
			litObserver = nil
		}
		for obs in mediaObservers {
			DistributedNotificationCenter.default().removeObserver(obs)
		}
		mediaObservers.removeAll()
		equalizerView.setPlaying(false)
	}

	private func setupUI() {
		wantsLayer = true
		bgLayer.cornerRadius = 6.5
		bgLayer.backgroundColor = NSColor(white: 0.14, alpha: 1.0).cgColor
		bgLayer.borderWidth = 0.75
		bgLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
		layer?.addSublayer(bgLayer)

		configureNavButton(prevButton, symbol: "backward.fill", action: #selector(handlePrev))
		configureNavButton(nextButton, symbol: "forward.fill", action: #selector(handleNext))
		addSubview(prevButton)
		addSubview(nextButton)

		artworkView.imageScaling = .scaleProportionallyUpOrDown
		artworkView.wantsLayer = true
		artworkView.layer?.cornerRadius = 4
		artworkView.layer?.masksToBounds = true
		artworkView.translatesAutoresizingMaskIntoConstraints = false

		equalizerView.translatesAutoresizingMaskIntoConstraints = false

		titleLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
		titleLabel.textColor = .white
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.maximumNumberOfLines = 1
		titleLabel.translatesAutoresizingMaskIntoConstraints = false

		subtitleLabel.font = NSFont.systemFont(ofSize: 8.5, weight: .regular)
		subtitleLabel.textColor = NSColor.white.withAlphaComponent(0.65)
		subtitleLabel.lineBreakMode = .byTruncatingTail
		subtitleLabel.maximumNumberOfLines = 1
		subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

		let textStack = NSStackView(views: [titleLabel, subtitleLabel])
		textStack.orientation = .vertical
		textStack.alignment = .leading
		textStack.spacing = -1.5
		textStack.translatesAutoresizingMaskIntoConstraints = false

		centerArea.addSubview(artworkView)
		centerArea.addSubview(equalizerView)
		centerArea.addSubview(textStack)
		addSubview(centerArea)

		NSLayoutConstraint.activate([
			artworkView.leadingAnchor.constraint(equalTo: centerArea.leadingAnchor, constant: 2),
			artworkView.centerYAnchor.constraint(equalTo: centerArea.centerYAnchor),
			artworkView.widthAnchor.constraint(equalToConstant: 20),
			artworkView.heightAnchor.constraint(equalToConstant: 20),

			equalizerView.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 5),
			equalizerView.centerYAnchor.constraint(equalTo: centerArea.centerYAnchor),
			equalizerView.widthAnchor.constraint(equalToConstant: 27),
			equalizerView.heightAnchor.constraint(equalToConstant: 24),

			textStack.leadingAnchor.constraint(equalTo: equalizerView.trailingAnchor, constant: 5),
			textStack.trailingAnchor.constraint(lessThanOrEqualTo: centerArea.trailingAnchor, constant: -2),
			textStack.centerYAnchor.constraint(equalTo: centerArea.centerYAnchor)
		])

		let directTap = NSClickGestureRecognizer(target: self, action: #selector(handlePlayPause))
		directTap.allowedTouchTypes = .direct
		centerArea.addGestureRecognizer(directTap)
		centerArea.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handlePlayPause)))

		updateUI()
	}

	private func configureNavButton(_ button: NSButton, symbol: String, action: Selector) {
		button.isBordered = false
		button.bezelStyle = .regularSquare
		button.title = ""
		if #available(macOS 11.0, *) {
			button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
		}
		button.contentTintColor = NSColor.white.withAlphaComponent(0.78)
		button.target = self
		button.action = action
		let direct = NSClickGestureRecognizer(target: self, action: action)
		direct.allowedTouchTypes = .direct
		button.addGestureRecognizer(direct)
	}

	@objc private func handlePlayPause() {
		MediaRemoteBridge.send(.togglePlayPause)
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
			self?.pollNowPlaying()
		}
	}

	@objc private func handlePrev() {
		MediaRemoteBridge.send(.previousTrack)
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
			self?.pollNowPlaying()
		}
	}

	@objc private func handleNext() {
		MediaRemoteBridge.send(.nextTrack)
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
			self?.pollNowPlaying()
		}
	}

	private func pollNowPlaying() {
		MediaRemoteBridge.fetchNowPlaying { [weak self] fetched in
			self?.track = fetched
			self?.updateUI()
		}
	}

	private func updateUI() {
		let active = isTouchBarLit && isMonitoring
		guard let track = track else {
			let key = "empty|\(active)"
			guard lastUIKey != key else { return }
			lastUIKey = key
			lastArtworkRef = nil
			titleLabel.stringValue = "YouTube / Mídia"
			subtitleLabel.stringValue = "Toque para ⏯"
			if #available(macOS 11.0, *) {
				artworkView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Música")
			}
			artworkView.contentTintColor = NSColor(srgbRed: 1.0, green: 0.28, blue: 0.42, alpha: 1.0)
			equalizerView.setPlaying(false)
			bgLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
			return
		}

		let effectivePlaying = track.isPlaying && active
		let key = "\(track.title)|\(track.artist)|\(effectivePlaying)|\(track.artwork != nil)"
		let artworkChanged = track.artwork !== lastArtworkRef
		guard lastUIKey != key || artworkChanged else { return }
		lastUIKey = key
		lastArtworkRef = track.artwork

		titleLabel.stringValue = track.title
		subtitleLabel.stringValue = track.artist.isEmpty ? (track.isPlaying ? "Tocando agora" : "Pausado") : track.artist
		if let art = track.artwork {
			artworkView.image = art
			artworkView.contentTintColor = nil
		} else if #available(macOS 11.0, *) {
			artworkView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Música")
			artworkView.contentTintColor = NSColor(srgbRed: 1.0, green: 0.28, blue: 0.42, alpha: 1.0)
		}
		equalizerView.setPlaying(effectivePlaying)
		bgLayer.borderColor = (track.isPlaying
			? NSColor(srgbRed: 0.20, green: 0.86, blue: 0.62, alpha: 0.60)
			: NSColor.white.withAlphaComponent(0.14)).cgColor
	}
}

public class EqualizerMusicWidget: NSObject, PKWidget {
	public static var identifier: String { "io.github.pock-live.widget.EqualizerMusic" }
	public var customizationLabel: String = "Equalizer Music"
	public var view: NSView!

	private var musicView: EqualizerMusicTouchBarView?

	public required override init() {
		super.init()
		let contentView = EqualizerMusicTouchBarView(frame: NSRect(x: 0, y: 0, width: 196, height: 30))
		self.musicView = contentView
		self.view = contentView
	}

	public func viewWillAppear() {
		musicView?.startMonitoring()
	}

	public func viewDidDisappear() {
		musicView?.stopMonitoring()
	}
}
