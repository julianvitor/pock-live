//
//  SystemMonitorPanel.swift
//  Pock
//

import AppKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import QuartzCore

private struct GPUSnapshot {
	let utilizationPercent: Int
	let rendererPercent: Int?
	let inUseMemoryBytes: UInt64?
}

private struct BatterySnapshot {
	let percent: Int
	let isCharging: Bool
	let onACPower: Bool
	let remainingMinutes: Int?
	let adapterWatts: Int?
	let adapterVolts: Double?
	let batteryWatts: Double?
	let batteryVolts: Double?
}

private struct SystemMonitorDetails {
	let cpuPercent: Double
	let load1m: Double
	let gpu: GPUSnapshot?
	let ramUsedGB: Double
	let ramTotalGB: Double
	let ramPercent: Double
	let downBytesPerSec: Double
	let upBytesPerSec: Double
	let freeDiskGB: Double
	let thermalState: ProcessInfo.ThermalState
	let uptimeSeconds: TimeInterval
	let battery: BatterySnapshot?
}

private final class SystemMonitorDetailSampler {
	private var previousCPUTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
	private var previousNetBytes: (rx: UInt64, tx: UInt64, time: TimeInterval)?
	private var cachedFreeDiskGB: Double = 0
	private var lastDiskCheckUptime: TimeInterval = -60
	private var isQueryingDisk = false

	func reset() {
		previousCPUTicks = nil
		previousNetBytes = nil
		lastDiskCheckUptime = -60
	}

	func sample() -> SystemMonitorDetails {
		let cpu = sampleCPU()
		var load: [Double] = [0, 0, 0]
		_ = getloadavg(&load, 3)
		let ram = sampleRAM()
		let net = sampleNetworkRates()
		return SystemMonitorDetails(
			cpuPercent: cpu,
			load1m: load[0],
			gpu: sampleGPU(),
			ramUsedGB: ram.usedGB,
			ramTotalGB: ram.totalGB,
			ramPercent: ram.percent,
			downBytesPerSec: net.down,
			upBytesPerSec: net.up,
			freeDiskGB: sampleFreeDiskGB(),
			thermalState: ProcessInfo.processInfo.thermalState,
			uptimeSeconds: ProcessInfo.processInfo.systemUptime,
			battery: sampleBattery()
		)
	}

	private func sampleBattery() -> BatterySnapshot? {
		guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
			  let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
			return nil
		}
		for source in list {
			guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
				continue
			}
			let type = desc[kIOPSTypeKey as String] as? String
			guard type == nil || type == kIOPSInternalBatteryType else { continue }

			let current = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
			let maxCap = max(1, desc[kIOPSMaxCapacityKey as String] as? Int ?? 100)
			let percent = max(0, min(100, Int((Double(current) / Double(maxCap) * 100.0).rounded())))
			let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool)
				?? ((desc[kIOPSIsChargingKey as String] as? Int ?? 0) != 0)
			let powerState = desc[kIOPSPowerSourceStateKey as String] as? String
			let onAC = (powerState == kIOPSACPowerValue)

			var remainingMinutes: Int?
			if isCharging {
				if let toFull = desc[kIOPSTimeToFullChargeKey as String] as? Int, toFull > 0 {
					remainingMinutes = toFull
				}
			} else if !onAC {
				let estimateSeconds = IOPSGetTimeRemainingEstimate()
				if estimateSeconds > 0 {
					remainingMinutes = Int((estimateSeconds / 60.0).rounded())
				} else if let toEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int, toEmpty > 0 {
					remainingMinutes = toEmpty
				}
			}
			let power = sampleBatteryPower(isOnAC: onAC)
			return BatterySnapshot(
				percent: percent,
				isCharging: isCharging,
				onACPower: onAC,
				remainingMinutes: remainingMinutes,
				adapterWatts: power.adapterWatts,
				adapterVolts: power.adapterVolts,
				batteryWatts: power.batteryWatts,
				batteryVolts: power.batteryVolts
			)
		}
		return nil
	}

	private func sampleBatteryPower(isOnAC: Bool) -> (adapterWatts: Int?, adapterVolts: Double?, batteryWatts: Double?, batteryVolts: Double?) {
		var adapterWatts: Int?
		var adapterVolts: Double?
		if isOnAC,
		   let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
			if let watts = adapter[kIOPSPowerAdapterWattsKey as String] as? Int, watts > 0 {
				adapterWatts = watts
			}
			if let mv = (adapter["AdapterVoltage"] as? NSNumber)?.doubleValue, mv > 0 {
				adapterVolts = mv / 1000.0
			}
		}

		var batteryWatts: Double?
		var batteryVolts: Double?
		let masterPort: mach_port_t
		if #available(macOS 12.0, *) {
			masterPort = kIOMainPortDefault
		} else {
			masterPort = kIOMasterPortDefault
		}
		if let matching = IOServiceMatching("AppleSmartBattery") {
			var iterator: io_iterator_t = IO_OBJECT_NULL
			if IOServiceGetMatchingServices(masterPort, matching, &iterator) == KERN_SUCCESS {
				defer { IOObjectRelease(iterator) }
				let service = IOIteratorNext(iterator)
				if service != IO_OBJECT_NULL {
					defer { IOObjectRelease(service) }
					var props: Unmanaged<CFMutableDictionary>?
					if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
					   let dict = props?.takeRetainedValue() as? [String: Any] {
						if isOnAC, let details = dict["AdapterDetails"] as? [String: Any] {
							if adapterWatts == nil, let watts = details["Watts"] as? Int, watts > 0 {
								adapterWatts = watts
							}
							if adapterVolts == nil, let mv = (details["AdapterVoltage"] as? NSNumber)?.doubleValue, mv > 0 {
								adapterVolts = mv / 1000.0
							}
						}
						if let voltageMV = (dict["Voltage"] as? NSNumber)?.int64Value, voltageMV > 0 {
							batteryVolts = Double(voltageMV) / 1000.0
							if let ampNum = (dict["InstantAmperage"] as? NSNumber) ?? (dict["Amperage"] as? NSNumber) {
								let ampsMA = Int64(bitPattern: ampNum.uint64Value)
								let watts = Double(voltageMV) * Double(abs(ampsMA)) / 1_000_000.0
								if watts.isFinite && watts >= 0.2 {
									batteryWatts = watts
								}
							}
						}
					}
				}
			}
		}
		return (adapterWatts, adapterVolts, batteryWatts, batteryVolts)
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
		let current = (totalUser, totalSystem, totalIdle, totalNice)
		defer { previousCPUTicks = current }
		guard let prev = previousCPUTicks else { return 0 }
		let dUser = current.0 &- prev.user
		let dSys = current.1 &- prev.system
		let dIdle = current.2 &- prev.idle
		let dNice = current.3 &- prev.nice
		let total = dUser &+ dSys &+ dIdle &+ dNice
		guard total > 0 else { return 0 }
		return min(100, max(0, Double(dUser &+ dSys &+ dNice) / Double(total) * 100.0))
	}

	private func sampleRAM() -> (usedGB: Double, totalGB: Double, percent: Double) {
		var stats = vm_statistics64()
		var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
		let result = withUnsafeMutablePointer(to: &stats) {
			$0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
				host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
			}
		}
		let totalBytes = ProcessInfo.processInfo.physicalMemory
		let totalGB = Double(totalBytes) / 1_073_741_824.0
		guard result == KERN_SUCCESS, totalBytes > 0 else { return (0, totalGB, 0) }
		let pageSize = UInt64(vm_kernel_page_size)
		let usedBytes = (UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * pageSize
		let usedGB = Double(usedBytes) / 1_073_741_824.0
		let percent = min(100, max(0, Double(usedBytes) / Double(totalBytes) * 100.0))
		return (usedGB, totalGB, percent)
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
			   let dataPtr = addr.ifa_data,
			   String(cString: namePtr) != "lo0",
			   (Int32(addr.ifa_flags) & IFF_UP) != 0 {
				let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
				rxBytes &+= UInt64(ifData.ifi_ibytes)
				txBytes &+= UInt64(ifData.ifi_obytes)
			}
			cursor = addr.ifa_next
		}
		let now = ProcessInfo.processInfo.systemUptime
		defer { previousNetBytes = (rxBytes, txBytes, now) }
		guard let prev = previousNetBytes else { return (0, 0) }
		let dt = max(0.1, now - prev.time)
		return (
			rxBytes >= prev.rx ? Double(rxBytes - prev.rx) / dt : 0,
			txBytes >= prev.tx ? Double(txBytes - prev.tx) / dt : 0
		)
	}

	private func sampleGPU() -> GPUSnapshot? {
		let masterPort: mach_port_t
		if #available(macOS 12.0, *) {
			masterPort = kIOMainPortDefault
		} else {
			masterPort = kIOMasterPortDefault
		}
		guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
		var iterator: io_iterator_t = IO_OBJECT_NULL
		guard IOServiceGetMatchingServices(masterPort, matching, &iterator) == KERN_SUCCESS else {
			return nil
		}
		defer { IOObjectRelease(iterator) }

		var best: GPUSnapshot?
		var service = IOIteratorNext(iterator)
		while service != IO_OBJECT_NULL {
			defer {
				IOObjectRelease(service)
				service = IOIteratorNext(iterator)
			}
			var props: Unmanaged<CFMutableDictionary>?
			guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
				  let dict = props?.takeRetainedValue() as? [String: Any],
				  let stats = dict["PerformanceStatistics"] as? [String: Any] else {
				continue
			}

			let deviceUtil = (stats["Device Utilization %"] as? NSNumber)?.intValue
				?? (stats["GPU Activity(%)"] as? NSNumber)?.intValue
			let rendererUtil = (stats["Renderer Utilization %"] as? NSNumber)?.intValue
			let tilerUtil = (stats["Tiler Utilization %"] as? NSNumber)?.intValue
			let utilization = max(0, min(100, deviceUtil ?? max(rendererUtil ?? 0, tilerUtil ?? 0)))
			let memoryBytes = (stats["In use system memory"] as? NSNumber)?.uint64Value
				?? (stats["VRAM,totalMB"] as? NSNumber).map { $0.uint64Value * 1_048_576 }

			let snap = GPUSnapshot(
				utilizationPercent: utilization,
				rendererPercent: rendererUtil,
				inUseMemoryBytes: memoryBytes
			)
			if best == nil || snap.utilizationPercent > best!.utilizationPercent {
				best = snap
			}
		}
		return best
	}

	private func sampleFreeDiskGB() -> Double {
		let now = ProcessInfo.processInfo.systemUptime
		if now - lastDiskCheckUptime >= 30.0 && !isQueryingDisk {
			isQueryingDisk = true
			lastDiskCheckUptime = now
			DispatchQueue.global(qos: .utility).async { [weak self] in
				let url = URL(fileURLWithPath: "/")
				let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
				let gb = values?.volumeAvailableCapacityForImportantUsage.map { Double($0) / 1_000_000_000.0 }
				DispatchQueue.main.async {
					guard let self = self else { return }
					if let gb = gb {
						self.cachedFreeDiskGB = gb
					}
					self.isQueryingDisk = false
				}
			}
		}
		if cachedFreeDiskGB > 0 {
			return cachedFreeDiskGB
		}
		var fs = statfs()
		if statfs("/", &fs) == 0 {
			return Double(UInt64(fs.f_bavail) &* UInt64(fs.f_bsize)) / 1_000_000_000.0
		}
		return 0
	}
}

internal final class SystemMonitorPanel: NSObject {
	static let openNotification = Notification.Name("io.github.pock-live.openSystemMonitorPanel")
	private static let panelIdentifier = NSTouchBarItem.Identifier("io.github.pock-live.system-monitor.panel")
	private static let closeIdentifier = NSTouchBarItem.Identifier("io.github.pock-live.system-monitor.close")
	static let itemIdentifiers: [NSTouchBarItem.Identifier] = [.flexibleSpace, panelIdentifier, .flexibleSpace, closeIdentifier]

	private let onClose: () -> Void
	private let sampler = SystemMonitorDetailSampler()
	private var timer: Timer?
	private var isOpen = false
	private var cpuSamples: [Double] = Array(repeating: 0, count: 14)

	private let row = NSStackView()
	private let sparkBarsView = PanelSparklineView(barCount: 14)
	private let cpuTitle = NSTextField(labelWithString: "CPU 0%")
	private let cpuSub = NSTextField(labelWithString: "Load 0.00")
	private let gpuTitle = NSTextField(labelWithString: "GPU 0%")
	private let gpuSub = NSTextField(labelWithString: "0M VRAM")
	private let ramTitle = NSTextField(labelWithString: "RAM 0%")
	private let ramSub = NSTextField(labelWithString: "0.0 / 0G")
	private let netTitle = NSTextField(labelWithString: "↓ 0K/s")
	private let netSub = NSTextField(labelWithString: "↑ 0K/s")
	private let diskTitle = NSTextField(labelWithString: "SSD 0G")
	private let diskSub = NSTextField(labelWithString: "Normal")
	private let batIconView = NSImageView()
	private let batTitle = NSTextField(labelWithString: "BAT --%")
	private let batSub = NSTextField(labelWithString: "--")
	private let activityButton = NSButton()
	private lazy var closeButton = makeCloseButton()

	private(set) lazy var templateItems = makeItems()

	init(onClose: @escaping () -> Void) {
		self.onClose = onClose
		super.init()
	}

	deinit {
		timer?.invalidate()
	}

	func start() {
		guard !isOpen else { return }
		isOpen = true
		sampler.reset()
		refresh()
		let created = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
			self?.refresh()
		}
		created.tolerance = 0.3
		RunLoop.main.add(created, forMode: .common)
		timer = created
	}

	func stop() {
		guard isOpen else { return }
		isOpen = false
		timer?.invalidate()
		timer = nil
	}

	private func makeItems() -> Set<NSTouchBarItem> {
		let cpuCard = makeStatCard(leadingView: sparkBarsView, leadingWidth: 24, top: cpuTitle, bottom: cpuSub, accent: .systemGreen)
		let gpuCard = makeStatCard(leadingWidth: 12, symbol: "square.3.layers.3d", top: gpuTitle, bottom: gpuSub, accent: .systemPurple)
		let ramCard = makeStatCard(leadingWidth: 12, symbol: "memorychip", top: ramTitle, bottom: ramSub, accent: .systemBlue)
		let netCard = makeStatCard(leadingWidth: 12, symbol: "arrow.up.arrow.down", top: netTitle, bottom: netSub, accent: .systemTeal)
		let diskCard = makeStatCard(leadingWidth: 12, symbol: "internaldrive", top: diskTitle, bottom: diskSub, accent: .systemOrange)
		batIconView.imageScaling = .scaleProportionallyDown
		let batCard = makeStatCard(leadingView: batIconView, leadingWidth: 14, top: batTitle, bottom: batSub, accent: .systemGreen)

		configureActivityButton()

		row.orientation = .horizontal
		row.alignment = .centerY
		row.spacing = 4
		for view in [cpuCard, gpuCard, ramCard, netCard, diskCard, batCard, activityButton] {
			row.addArrangedSubview(view)
		}

		let item = NSCustomTouchBarItem(identifier: Self.panelIdentifier)
		item.view = row
		let closeItem = NSCustomTouchBarItem(identifier: Self.closeIdentifier)
		closeItem.view = closeButton
		return [item, closeItem]
	}

	private func makeStatCard(
		leadingView: NSView? = nil,
		leadingWidth: CGFloat = 14,
		symbol: String? = nil,
		top: NSTextField,
		bottom: NSTextField,
		accent: NSColor
	) -> NSView {
		let card = NSView()
		card.wantsLayer = true
		card.layer?.cornerRadius = 6
		card.layer?.backgroundColor = NSColor(white: 0.16, alpha: 1.0).cgColor
		card.translatesAutoresizingMaskIntoConstraints = false
		card.heightAnchor.constraint(equalToConstant: 28).isActive = true

		top.font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .semibold)
		top.textColor = .white
		top.lineBreakMode = .byTruncatingTail
		bottom.font = NSFont.monospacedDigitSystemFont(ofSize: 8.0, weight: .regular)
		bottom.textColor = NSColor.white.withAlphaComponent(0.72)
		bottom.lineBreakMode = .byTruncatingTail

		let textStack = NSStackView(views: [top, bottom])
		textStack.orientation = .vertical
		textStack.alignment = .leading
		textStack.spacing = -1.5
		textStack.translatesAutoresizingMaskIntoConstraints = false

		let leftView: NSView
		if let custom = leadingView {
			leftView = custom
		} else {
			let iconView = NSImageView()
			iconView.imageScaling = .scaleProportionallyDown
			if #available(macOS 11, *), let img = NSImage(systemSymbolName: symbol ?? "circle", accessibilityDescription: nil) {
				iconView.image = img.withSymbolConfiguration(.init(pointSize: 11, weight: .medium)) ?? img
			}
			iconView.contentTintColor = accent
			leftView = iconView
		}
		leftView.translatesAutoresizingMaskIntoConstraints = false

		card.addSubview(leftView)
		card.addSubview(textStack)
		NSLayoutConstraint.activate([
			leftView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 5),
			leftView.centerYAnchor.constraint(equalTo: card.centerYAnchor),
			leftView.widthAnchor.constraint(equalToConstant: leadingWidth),
			leftView.heightAnchor.constraint(equalToConstant: 20),

			textStack.leadingAnchor.constraint(equalTo: leftView.trailingAnchor, constant: 4),
			textStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -5),
			textStack.centerYAnchor.constraint(equalTo: card.centerYAnchor)
		])
		return card
	}

	private func configureActivityButton() {
		activityButton.title = ""
		activityButton.bezelStyle = .rounded
		activityButton.toolTip = "Activity Monitor"
		activityButton.target = self
		activityButton.action = #selector(openActivityMonitor)
		if #available(macOS 11, *), let img = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Activity Monitor") {
			activityButton.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) ?? img
		}
		activityButton.imagePosition = .imageOnly
		activityButton.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			activityButton.widthAnchor.constraint(equalToConstant: 30),
			activityButton.heightAnchor.constraint(equalToConstant: 30)
		])
	}

	private func makeCloseButton() -> NSButton {
		let button = NSButton(frame: NSRect(x: 0, y: 0, width: 42, height: 30))
		button.title = ""
		button.bezelStyle = .rounded
		button.imagePosition = .imageOnly
		button.target = self
		button.action = #selector(closePanel)
		button.setContentHuggingPriority(.required, for: .horizontal)
		if #available(macOS 11, *), let img = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close") {
			button.image = img.withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? img
		} else {
			button.image = NSImage(named: NSImage.stopProgressTemplateName)
		}
		let label = "Close".localized
		button.setAccessibilityLabel(label)
		button.toolTip = label
		button.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			button.widthAnchor.constraint(equalToConstant: 42),
			button.heightAnchor.constraint(equalToConstant: 30)
		])
		return button
	}

	@objc private func openActivityMonitor() {
		let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
		NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
	}

	@objc private func closePanel() {
		stop()
		onClose()
	}

	private func refresh() {
		guard isOpen else { return }
		let snap = sampler.sample()
		cpuSamples.removeFirst()
		cpuSamples.append(snap.cpuPercent)
		sparkBarsView.update(samples: cpuSamples)

		cpuTitle.stringValue = String(format: "CPU %2.0f%%", snap.cpuPercent)
		cpuSub.stringValue = String(format: "Load %.2f", snap.load1m)

		if let gpu = snap.gpu {
			gpuTitle.stringValue = String(format: "GPU %2d%%", gpu.utilizationPercent)
			if let bytes = gpu.inUseMemoryBytes, bytes > 0 {
				gpuSub.stringValue = "\(formatMemoryBytes(bytes)) VRAM"
			} else if let renderer = gpu.rendererPercent {
				gpuSub.stringValue = "Ren \(renderer)%"
			} else {
				gpuSub.stringValue = "Ativa"
			}
		} else {
			gpuTitle.stringValue = "GPU --%"
			gpuSub.stringValue = "N/A"
		}

		ramTitle.stringValue = String(format: "RAM %2.0f%%", snap.ramPercent)
		ramSub.stringValue = String(format: "%.1f/%.0fG", snap.ramUsedGB, snap.ramTotalGB)

		netTitle.stringValue = "↓ \(formatRate(snap.downBytesPerSec))"
		netSub.stringValue = "↑ \(formatRate(snap.upBytesPerSec))"

		diskTitle.stringValue = String(format: "SSD %.0fG", snap.freeDiskGB)
		diskSub.stringValue = "\(thermalText(snap.thermalState)) · \(formatUptime(snap.uptimeSeconds))"
		diskSub.textColor = thermalColor(snap.thermalState)

		updateBatteryCard(snap.battery)
	}

	private func updateBatteryCard(_ battery: BatterySnapshot?) {
		guard let bat = battery else {
			batTitle.stringValue = "BAT N/A"
			batSub.stringValue = "AC"
			batSub.textColor = NSColor.white.withAlphaComponent(0.72)
			setBatterySymbol(names: ["powerplug.fill", "bolt.fill"], color: .systemGreen)
			return
		}

		if bat.onACPower, let adapterWatts = bat.adapterWatts, adapterWatts > 0 {
			if let volts = bat.adapterVolts {
				batTitle.stringValue = "BAT \(bat.percent)% · \(adapterWatts)W \(formatAdapterVolts(volts))"
			} else {
				batTitle.stringValue = "BAT \(bat.percent)% · \(adapterWatts)W"
			}
		} else if bat.isCharging, let chargeWatts = bat.batteryWatts {
			if let volts = bat.batteryVolts {
				batTitle.stringValue = "BAT \(bat.percent)% · \(formatWatts(chargeWatts)) \(String(format: "%.1fV", volts))"
			} else {
				batTitle.stringValue = "BAT \(bat.percent)% · \(formatWatts(chargeWatts))"
			}
		} else {
			batTitle.stringValue = bat.isCharging ? "BAT \(bat.percent)% ⚡" : "BAT \(bat.percent)%"
		}

		let color: NSColor
		if bat.isCharging || bat.percent >= 50 {
			color = NSColor(srgbRed: 0.38, green: 0.90, blue: 0.58, alpha: 1.0)
		} else if bat.percent >= 20 {
			color = NSColor(srgbRed: 1.00, green: 0.82, blue: 0.28, alpha: 1.0)
		} else {
			color = NSColor(srgbRed: 1.00, green: 0.30, blue: 0.34, alpha: 1.0)
		}

		let symbolNames: [String]
		if bat.isCharging {
			symbolNames = ["battery.100.bolt", "bolt.fill"]
		} else if bat.percent >= 88 {
			symbolNames = ["battery.100"]
		} else if bat.percent >= 63 {
			symbolNames = ["battery.75", "battery.100"]
		} else if bat.percent >= 38 {
			symbolNames = ["battery.50", "battery.100"]
		} else if bat.percent >= 13 {
			symbolNames = ["battery.25", "battery.100"]
		} else {
			symbolNames = ["battery.0", "battery.100"]
		}
		setBatterySymbol(names: symbolNames, color: color)

		if bat.isCharging {
			if let mins = bat.remainingMinutes, let chargeWatts = bat.batteryWatts {
				batSub.stringValue = "\(formatMinutes(mins)) · +\(formatWatts(chargeWatts))"
			} else if let mins = bat.remainingMinutes {
				batSub.stringValue = "\(formatMinutes(mins)) p/ 100%"
			} else if let chargeWatts = bat.batteryWatts {
				batSub.stringValue = "Carreg. +\(formatWatts(chargeWatts))"
			} else {
				batSub.stringValue = "Carregando"
			}
			batSub.textColor = color
		} else if bat.onACPower {
			let base = bat.percent >= 99 ? "Carregada" : "Na tomada"
			batSub.stringValue = bat.batteryVolts.map { "\(base) · \(String(format: "%.1fV", $0))" } ?? base
			batSub.textColor = NSColor.white.withAlphaComponent(0.72)
		} else if let mins = bat.remainingMinutes {
			batSub.stringValue = bat.batteryVolts.map { "\(formatMinutes(mins)) · \(String(format: "%.1fV", $0))" } ?? "\(formatMinutes(mins)) rest."
			batSub.textColor = color
		} else {
			batSub.stringValue = bat.batteryVolts.map { "Bateria · \(String(format: "%.1fV", $0))" } ?? "Calculando..."
			batSub.textColor = NSColor.white.withAlphaComponent(0.72)
		}
	}

	private func formatAdapterVolts(_ volts: Double) -> String {
		if abs(volts - volts.rounded()) < 0.05 {
			return String(format: "%.0fV", volts.rounded())
		}
		return String(format: "%.1fV", volts)
	}

	private func formatWatts(_ watts: Double) -> String {
		return watts >= 10 ? String(format: "%.0fW", watts) : String(format: "%.1fW", watts)
	}

	private func setBatterySymbol(names: [String], color: NSColor) {
		if #available(macOS 11, *) {
			for name in names {
				if let img = NSImage(systemSymbolName: name, accessibilityDescription: "Battery") {
					batIconView.image = img.withSymbolConfiguration(.init(pointSize: 11, weight: .medium)) ?? img
					break
				}
			}
		}
		batIconView.contentTintColor = color
	}

	private func formatMemoryBytes(_ bytes: UInt64) -> String {
		if bytes >= 1_073_741_824 {
			return String(format: "%.1fG", Double(bytes) / 1_073_741_824.0)
		}
		return String(format: "%.0fM", Double(bytes) / 1_048_576.0)
	}

	private func formatMinutes(_ totalMinutes: Int) -> String {
		let mins = max(0, totalMinutes)
		let hours = mins / 60
		let rem = mins % 60
		return hours > 0 ? "\(hours)h\(String(format: "%02d", rem))m" : "\(rem)m"
	}

	private func formatRate(_ bytesPerSec: Double) -> String {
		if bytesPerSec >= 1_048_576 {
			return String(format: "%.1fM/s", bytesPerSec / 1_048_576)
		}
		if bytesPerSec >= 1024 {
			return String(format: "%.0fK/s", bytesPerSec / 1024)
		}
		return "0K/s"
	}

	private func formatUptime(_ seconds: TimeInterval) -> String {
		let totalMinutes = max(0, Int(seconds) / 60)
		let hours = totalMinutes / 60
		let minutes = totalMinutes % 60
		return hours > 0 ? "\(hours)h\(String(format: "%02d", minutes))m" : "\(minutes)m"
	}

	private func thermalText(_ state: ProcessInfo.ThermalState) -> String {
		switch state {
		case .nominal: return "Normal"
		case .fair: return "Morno"
		case .serious: return "Quente"
		case .critical: return "Crítico"
		@unknown default: return "Normal"
		}
	}

	private func thermalColor(_ state: ProcessInfo.ThermalState) -> NSColor {
		switch state {
		case .nominal: return NSColor(srgbRed: 0.38, green: 0.90, blue: 0.58, alpha: 1.0)
		case .fair: return NSColor(srgbRed: 1.00, green: 0.82, blue: 0.28, alpha: 1.0)
		case .serious: return NSColor(srgbRed: 1.00, green: 0.56, blue: 0.22, alpha: 1.0)
		case .critical: return NSColor(srgbRed: 1.00, green: 0.30, blue: 0.34, alpha: 1.0)
		@unknown default: return NSColor.white.withAlphaComponent(0.72)
		}
	}
}

private final class PanelSparklineView: NSView {
	private var barLayers: [CALayer] = []
	private var samples: [Double]

	init(barCount: Int) {
		self.samples = Array(repeating: 0, count: barCount)
		super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 20))
		wantsLayer = true
		for _ in 0..<barCount {
			let bar = CALayer()
			bar.cornerRadius = 0.6
			layer?.addSublayer(bar)
			barLayers.append(bar)
		}
	}

	required init?(coder: NSCoder) {
		return nil
	}

	override func layout() {
		super.layout()
		redraw()
	}

	func update(samples: [Double]) {
		self.samples = samples
		redraw()
	}

	private func redraw() {
		let barWidth: CGFloat = 1.2
		let spacing: CGFloat = 0.5
		let maxHeight = max(4, bounds.height - 2)
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		for idx in 0..<min(barLayers.count, samples.count) {
			let value = max(0, min(100, samples[idx]))
			let color: NSColor = value >= 80
				? NSColor(srgbRed: 1.0, green: 0.30, blue: 0.34, alpha: 1.0)
				: (value >= 50
					? NSColor(srgbRed: 1.0, green: 0.78, blue: 0.22, alpha: 1.0)
					: NSColor(srgbRed: 0.24, green: 0.88, blue: 0.54, alpha: 1.0))
			barLayers[idx].backgroundColor = color.cgColor
			barLayers[idx].frame = CGRect(
				x: CGFloat(idx) * (barWidth + spacing),
				y: 1,
				width: barWidth,
				height: max(2, maxHeight * CGFloat(value / 100.0))
			)
		}
		CATransaction.commit()
	}
}
