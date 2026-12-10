//
//  SystemMonitorWidget.swift
//  SystemMonitor
//

import AppKit
import Darwin
import Foundation
import PockKit
import QuartzCore

private struct SystemSnapshot {
	let cpuPercent: Double
	let ramPercent: Double
	let ramUsedGB: Double
	let downBytesPerSec: Double
	let upBytesPerSec: Double
	let freeDiskGB: Double
	let thermalState: ProcessInfo.ThermalState
}

private final class SystemStatsSampler {
	private var previousCPUTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
	private var previousNetBytes: (rx: UInt64, tx: UInt64, time: TimeInterval)?

	func sample(includeExtendedMetrics: Bool) -> SystemSnapshot {
		let cpu = sampleCPU()
		let ram = sampleRAM()
		let net = includeExtendedMetrics ? sampleNetworkRates() : (down: 0, up: 0)
		let disk = includeExtendedMetrics ? sampleFreeDiskGB() : 0
		return SystemSnapshot(
			cpuPercent: cpu,
			ramPercent: ram.percent,
			ramUsedGB: ram.usedGB,
			downBytesPerSec: net.down,
			upBytesPerSec: net.up,
			freeDiskGB: disk,
			thermalState: ProcessInfo.processInfo.thermalState
		)
	}

	private func sampleCPU() -> Double {
		var numCPUs: natural_t = 0
		var cpuInfo: processor_info_array_t?
		var numCPUInfo: mach_msg_type_number_t = 0
		let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCPUInfo)
		guard result == KERN_SUCCESS, let cpuInfo = cpuInfo else { return 0 }
		defer {
			let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
			vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), size)
		}

		var totalUser: UInt64 = 0
		var totalSystem: UInt64 = 0
		var totalIdle: UInt64 = 0
		var totalNice: UInt64 = 0

		for i in 0..<Int(numCPUs) {
			let base = Int(CPU_STATE_MAX) * i
			totalUser += UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_USER)]))
			totalSystem += UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_SYSTEM)]))
			totalIdle += UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_IDLE)]))
			totalNice += UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_NICE)]))
		}

		let current = (user: totalUser, system: totalSystem, idle: totalIdle, nice: totalNice)
		defer { previousCPUTicks = current }
		guard let prev = previousCPUTicks else { return 0 }

		let dUser = current.user &- prev.user
		let dSys = current.system &- prev.system
		let dIdle = current.idle &- prev.idle
		let dNice = current.nice &- prev.nice
		let total = dUser &+ dSys &+ dIdle &+ dNice
		guard total > 0 else { return 0 }
		return min(100.0, max(0.0, Double(dUser &+ dSys &+ dNice) / Double(total) * 100.0))
	}

	private func sampleRAM() -> (percent: Double, usedGB: Double) {
		var stats = vm_statistics64()
		var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
		let result = withUnsafeMutablePointer(to: &stats) {
			$0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
				host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
			}
		}
		guard result == KERN_SUCCESS else { return (0, 0) }
		let pageSize = UInt64(vm_kernel_page_size)
		let active = UInt64(stats.active_count) * pageSize
		let wired = UInt64(stats.wire_count) * pageSize
		let compressed = UInt64(stats.compressor_page_count) * pageSize
		let usedBytes = active + wired + compressed
		let totalBytes = ProcessInfo.processInfo.physicalMemory
		let percent = totalBytes > 0 ? (Double(usedBytes) / Double(totalBytes)) * 100.0 : 0
		let usedGB = Double(usedBytes) / 1_073_741_824.0
		return (min(100, max(0, percent)), usedGB)
	}

	private func sampleNetworkRates() -> (down: Double, up: Double) {
		var ifaddrsPtr: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&ifaddrsPtr) == 0, let first = ifaddrsPtr else { return (0, 0) }
		defer { freeifaddrs(first) }

		var rxBytes: UInt64 = 0
		var txBytes: UInt64 = 0
		var cursor: UnsafeMutablePointer<ifaddrs>? = first
		while let ptr = cursor {
			let addr = ptr.pointee
			if let namePtr = addr.ifa_name,
			   let sa = addr.ifa_addr,
			   sa.pointee.sa_family == UInt8(AF_LINK),
			   let dataPtr = addr.ifa_data {
				let name = String(cString: namePtr)
				if name != "lo0" && (Int32(addr.ifa_flags) & IFF_UP) != 0 {
					let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
					rxBytes &+= UInt64(ifData.ifi_ibytes)
					txBytes &+= UInt64(ifData.ifi_obytes)
				}
			}
			cursor = addr.ifa_next
		}

		let now = ProcessInfo.processInfo.systemUptime
		defer { previousNetBytes = (rxBytes, txBytes, now) }
		guard let prev = previousNetBytes else { return (0, 0) }
		let dt = max(0.1, now - prev.time)
		let dRx = rxBytes >= prev.rx ? rxBytes - prev.rx : 0
		let dTx = txBytes >= prev.tx ? txBytes - prev.tx : 0
		return (Double(dRx) / dt, Double(dTx) / dt)
	}

	private func sampleFreeDiskGB() -> Double {
		let url = URL(fileURLWithPath: "/")
		guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
			  let available = values.volumeAvailableCapacityForImportantUsage else {
			return 0
		}
		return Double(available) / 1_000_000_000.0
	}
}

private final class CPUSparklineView: NSView {
	private static let maxSamples = 8
	private var samples: [Double] = Array(repeating: 0, count: maxSamples)
	private var barLayers: [CALayer] = []

	override init(frame frameRect: NSRect) {
		super.init(frame: frameRect)
		wantsLayer = true
		for _ in 0..<Self.maxSamples {
			let bar = CALayer()
			bar.cornerRadius = 0.5
			layer?.addSublayer(bar)
			barLayers.append(bar)
		}
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func layout() {
		super.layout()
		redrawBars()
	}

	func push(_ cpuPercent: Double) {
		samples.removeFirst()
		samples.append(max(0, min(100, cpuPercent)))
		redrawBars()
	}

	private func redrawBars() {
		let barWidth: CGFloat = 1.4
		let spacing: CGFloat = 0.8
		let maxHeight = max(6, bounds.height - 8)
		let baseY: CGFloat = 4

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		for idx in 0..<barLayers.count {
			let value = samples[idx]
			let color: NSColor
			if value >= 80 {
				color = NSColor(srgbRed: 1.0, green: 0.30, blue: 0.34, alpha: 1.0)
			} else if value >= 50 {
				color = NSColor(srgbRed: 1.0, green: 0.76, blue: 0.22, alpha: 1.0)
			} else {
				color = NSColor(srgbRed: 0.22, green: 0.86, blue: 0.54, alpha: 1.0)
			}
			let height = max(2, maxHeight * CGFloat(value / 100.0))
			barLayers[idx].backgroundColor = color.cgColor
			barLayers[idx].frame = CGRect(
				x: CGFloat(idx) * (barWidth + spacing),
				y: baseY,
				width: barWidth,
				height: height
			)
		}
		CATransaction.commit()
	}
}

private final class SystemMonitorTouchBarView: NSView {
	private static let litNotification = Notification.Name("io.github.pock-live.touchBarLitDidChange")

	private let sampler = SystemStatsSampler()
	private var timer: Timer?
	private var litObserver: NSObjectProtocol?
	private var isMonitoring = false
	private var isTouchBarLit = true
	private var showNetworkMode = false
	private var lastPrimaryText = ""
	private var lastSecondaryText = ""
	private var lastThermalState: ProcessInfo.ThermalState?

	private let bgLayer = CALayer()
	private let thermalDot = CALayer()
	private let sparklineView = CPUSparklineView(frame: NSRect(x: 0, y: 0, width: 17, height: 24))
	private let primaryLabel = NSTextField(labelWithString: "CPU 0%")
	private let secondaryLabel = NSTextField(labelWithString: "RAM 0%")

	override var intrinsicContentSize: NSSize {
		return NSSize(width: 78, height: 30)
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
		thermalDot.frame = CGRect(x: 4, y: (bgLayer.bounds.height - 4.5) * 0.5, width: 4.5, height: 4.5)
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
					self.scheduleTimerIfNeeded()
					self.poll()
				} else {
					self.timer?.invalidate()
					self.timer = nil
				}
			}
		}
		guard isTouchBarLit else { return }
		scheduleTimerIfNeeded()
		poll()
	}

	private func scheduleTimerIfNeeded() {
		guard timer == nil else { return }
		let created = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
			self?.poll()
		}
		created.tolerance = 0.6
		RunLoop.main.add(created, forMode: .common)
		timer = created
	}

	func stopMonitoring() {
		isMonitoring = false
		timer?.invalidate()
		timer = nil
		if let observer = litObserver {
			NotificationCenter.default.removeObserver(observer)
			litObserver = nil
		}
	}

	private func setupUI() {
		wantsLayer = true
		bgLayer.cornerRadius = 6.5
		bgLayer.backgroundColor = NSColor(white: 0.14, alpha: 1.0).cgColor
		bgLayer.borderWidth = 0.75
		bgLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
		layer?.addSublayer(bgLayer)

		thermalDot.cornerRadius = 2.25
		thermalDot.backgroundColor = NSColor.systemGreen.cgColor
		bgLayer.addSublayer(thermalDot)

		sparklineView.translatesAutoresizingMaskIntoConstraints = false

		primaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
		primaryLabel.textColor = .white
		primaryLabel.translatesAutoresizingMaskIntoConstraints = false

		secondaryLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .regular)
		secondaryLabel.textColor = NSColor.white.withAlphaComponent(0.75)
		secondaryLabel.translatesAutoresizingMaskIntoConstraints = false

		let textStack = NSStackView(views: [primaryLabel, secondaryLabel])
		textStack.orientation = .vertical
		textStack.alignment = .leading
		textStack.spacing = -1.5
		textStack.translatesAutoresizingMaskIntoConstraints = false

		addSubview(sparklineView)
		addSubview(textStack)

		NSLayoutConstraint.activate([
			sparklineView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
			sparklineView.centerYAnchor.constraint(equalTo: centerYAnchor),
			sparklineView.widthAnchor.constraint(equalToConstant: 17),
			sparklineView.heightAnchor.constraint(equalToConstant: 24),

			textStack.leadingAnchor.constraint(equalTo: sparklineView.trailingAnchor, constant: 3),
			textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -5),
			textStack.centerYAnchor.constraint(equalTo: centerYAnchor)
		])

		let directTap = NSClickGestureRecognizer(target: self, action: #selector(openDetailsPanel))
		directTap.allowedTouchTypes = .direct
		addGestureRecognizer(directTap)
		addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(openDetailsPanel)))
	}

	@objc private func openDetailsPanel() {
		NotificationCenter.default.post(name: Notification.Name("io.github.pock-live.openSystemMonitorPanel"), object: nil)
	}

	private func poll() {
		let snap = sampler.sample(includeExtendedMetrics: showNetworkMode)
		sparklineView.push(snap.cpuPercent)

		if lastThermalState != snap.thermalState {
			lastThermalState = snap.thermalState
			let thermalColor: NSColor
			switch snap.thermalState {
			case .nominal: thermalColor = NSColor(srgbRed: 0.22, green: 0.86, blue: 0.54, alpha: 1.0)
			case .fair: thermalColor = NSColor(srgbRed: 1.0, green: 0.80, blue: 0.22, alpha: 1.0)
			case .serious: thermalColor = NSColor(srgbRed: 1.0, green: 0.52, blue: 0.16, alpha: 1.0)
			case .critical: thermalColor = NSColor(srgbRed: 1.0, green: 0.24, blue: 0.28, alpha: 1.0)
			@unknown default: thermalColor = .systemGreen
			}
			thermalDot.backgroundColor = thermalColor.cgColor
		}

		let primary: String
		let secondary: String
		if showNetworkMode {
			primary = "↓\(formatRate(snap.downBytesPerSec)) ↑\(formatRate(snap.upBytesPerSec))"
			secondary = String(format: "SSD %.0fG", snap.freeDiskGB)
		} else {
			primary = String(format: "CPU %2.0f%%", snap.cpuPercent)
			secondary = String(format: "RAM %.0f%%", snap.ramPercent)
		}
		if lastPrimaryText != primary {
			lastPrimaryText = primary
			primaryLabel.stringValue = primary
		}
		if lastSecondaryText != secondary {
			lastSecondaryText = secondary
			secondaryLabel.stringValue = secondary
		}
	}

	private func formatRate(_ bytesPerSec: Double) -> String {
		if bytesPerSec >= 1_048_576 {
			return String(format: "%.1fM", bytesPerSec / 1_048_576)
		}
		if bytesPerSec >= 1024 {
			return String(format: "%.0fK", bytesPerSec / 1024)
		}
		return "0K"
	}
}

public class SystemMonitorWidget: NSObject, PKWidget {
	public static var identifier: String { "io.github.pock-live.widget.SystemMonitor" }
	public var customizationLabel: String = "System Monitor"
	public var view: NSView!

	private var monitorView: SystemMonitorTouchBarView?

	public required override init() {
		super.init()
		let contentView = SystemMonitorTouchBarView(frame: NSRect(x: 0, y: 0, width: 78, height: 30))
		self.monitorView = contentView
		self.view = contentView
	}

	public func viewWillAppear() {
		monitorView?.startMonitoring()
	}

	public func viewDidDisappear() {
		monitorView?.stopMonitoring()
	}
}
