//
//  ControlCentreHardwareControl.swift
//  Pock
//

import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation

internal enum ControlCentreActionKind {
	case brightnessDown
	case brightnessUp
	case volumeDown
	case volumeUp
	case volumeMute

	func execute() {
		switch self {
		case .brightnessDown:
			DisplayBrightnessController.adjust(delta: -0.0625)
		case .brightnessUp:
			DisplayBrightnessController.adjust(delta: 0.0625)
		case .volumeDown:
			SystemAudioController.adjustVolume(delta: -0.0625)
		case .volumeUp:
			SystemAudioController.adjustVolume(delta: 0.0625)
		case .volumeMute:
			SystemAudioController.toggleMute()
		}
	}

	static func resolve(segmentIndex: Int, control: NSSegmentedControl, widget: AnyObject?) -> ControlCentreActionKind? {
		if let widget = widget {
			for child in Mirror(reflecting: widget).children where child.label == "items" {
				if let items = child.value as? [Any], items.indices.contains(segmentIndex) {
					let typeName = String(describing: type(of: items[segmentIndex])).lowercased()
					if let matched = match(keyword: typeName) {
						return matched
					}
				}
			}
		}
		if let imageName = control.image(forSegment: segmentIndex)?.name()?.lowercased(),
		   let matched = match(keyword: imageName) {
			return matched
		}
		if let label = control.label(forSegment: segmentIndex)?.lowercased(),
		   let matched = match(keyword: label) {
			return matched
		}
		return nil
	}

	private static func match(keyword: String) -> ControlCentreActionKind? {
		if keyword.contains("brightnessdown") { return .brightnessDown }
		if keyword.contains("brightnessup") { return .brightnessUp }
		if keyword.contains("volumedown") { return .volumeDown }
		if keyword.contains("volumeup") { return .volumeUp }
		if keyword.contains("volumemute") || keyword.contains("mute") { return .volumeMute }
		return nil
	}
}

private enum DisplayBrightnessController {
	private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
	private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

	private static let handle: UnsafeMutableRawPointer? = {
		dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
	}()

	private static let getFn: GetBrightnessFn? = {
		guard let handle = handle, let sym = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
		return unsafeBitCast(sym, to: GetBrightnessFn.self)
	}()

	private static let setFn: SetBrightnessFn? = {
		guard let handle = handle, let sym = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
		return unsafeBitCast(sym, to: SetBrightnessFn.self)
	}()

	static func adjust(delta: Float) {
		guard let getFn = getFn, let setFn = setFn else {
			Roger.error("[ControlCentre] DisplayServices brightness functions unavailable")
			return
		}
		let displayID = CGMainDisplayID()
		var current: Float = 0.5
		guard getFn(displayID, &current) == 0 else {
			Roger.error("[ControlCentre] Failed to read display brightness")
			return
		}
		let next = min(1.0, max(0.0, current + delta))
		let status = setFn(displayID, next)
		Roger.info("[ControlCentre] Brightness \(Int((current * 100).rounded()))% -> \(Int((next * 100).rounded()))% (status=\(status))")
	}
}

private enum SystemAudioController {
	static func adjustVolume(delta: Float32) {
		guard let deviceID = defaultOutputDeviceID() else {
			adjustVolumeViaAppleScript(deltaPercent: Int((delta * 100).rounded()))
			return
		}
		guard let current = readVolume(on: deviceID) else {
			adjustVolumeViaAppleScript(deltaPercent: Int((delta * 100).rounded()))
			return
		}
		let target = min(1.0, max(0.0, current + delta))
		if delta > 0, isMuted(on: deviceID) == true {
			_ = setMuted(false, on: deviceID)
		}
		let wrote = writeVolume(target, on: deviceID)
		if !wrote {
			adjustVolumeViaAppleScript(deltaPercent: Int((delta * 100).rounded()))
			return
		}
		Roger.info("[ControlCentre] Volume \(Int((current * 100).rounded()))% -> \(Int((target * 100).rounded()))% (device=\(deviceID))")
	}

	static func toggleMute() {
		guard let deviceID = defaultOutputDeviceID(), let muted = isMuted(on: deviceID) else {
			runAppleScript("set volume output muted (not (output muted of (get volume settings)))")
			return
		}
		let nextMuted = !muted
		if setMuted(nextMuted, on: deviceID) {
			Roger.info("[ControlCentre] Mute toggled -> \(nextMuted) (device=\(deviceID))")
		} else {
			runAppleScript("set volume output muted \(nextMuted ? "true" : "false")")
		}
	}

	private static func defaultOutputDeviceID() -> AudioDeviceID? {
		var deviceID = AudioDeviceID(kAudioObjectUnknown)
		var size = UInt32(MemoryLayout<AudioDeviceID>.size)
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDefaultOutputDevice,
			mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain
		)
		let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
		guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
		return deviceID
	}

	private static func readVolume(on deviceID: AudioDeviceID) -> Float32? {
		var virtualAddress = AudioObjectPropertyAddress(
			mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
			mScope: kAudioObjectPropertyScopeOutput,
			mElement: kAudioObjectPropertyElementMain
		)
		if AudioObjectHasProperty(deviceID, &virtualAddress) {
			var vol: Float32 = 0
			var size = UInt32(MemoryLayout<Float32>.size)
			if AudioObjectGetPropertyData(deviceID, &virtualAddress, 0, nil, &size, &vol) == noErr {
				return vol
			}
		}
		for element: UInt32 in [0, 1, 2] {
			var address = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyVolumeScalar,
				mScope: kAudioObjectPropertyScopeOutput,
				mElement: element
			)
			guard AudioObjectHasProperty(deviceID, &address) else { continue }
			var vol: Float32 = 0
			var size = UInt32(MemoryLayout<Float32>.size)
			if AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &vol) == noErr {
				return vol
			}
		}
		return nil
	}

	private static func writeVolume(_ value: Float32, on deviceID: AudioDeviceID) -> Bool {
		var mutableValue = value
		let size = UInt32(MemoryLayout<Float32>.size)

		var virtualAddress = AudioObjectPropertyAddress(
			mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
			mScope: kAudioObjectPropertyScopeOutput,
			mElement: kAudioObjectPropertyElementMain
		)
		if AudioObjectHasProperty(deviceID, &virtualAddress) {
			var settable: DarwinBoolean = false
			if AudioObjectIsPropertySettable(deviceID, &virtualAddress, &settable) == noErr, settable.boolValue,
			   AudioObjectSetPropertyData(deviceID, &virtualAddress, 0, nil, size, &mutableValue) == noErr {
				return true
			}
		}

		var succeeded = false
		for element: UInt32 in [0, 1, 2] {
			var address = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyVolumeScalar,
				mScope: kAudioObjectPropertyScopeOutput,
				mElement: element
			)
			guard AudioObjectHasProperty(deviceID, &address) else { continue }
			var settable: DarwinBoolean = false
			guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr, settable.boolValue else {
				continue
			}
			if AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &mutableValue) == noErr {
				succeeded = true
				if element == 0 { break }
			}
		}
		return succeeded
	}

	private static func isMuted(on deviceID: AudioDeviceID) -> Bool? {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyMute,
			mScope: kAudioObjectPropertyScopeOutput,
			mElement: kAudioObjectPropertyElementMain
		)
		guard AudioObjectHasProperty(deviceID, &address) else { return nil }
		var muted: UInt32 = 0
		var size = UInt32(MemoryLayout<UInt32>.size)
		guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted) == noErr else { return nil }
		return muted != 0
	}

	private static func setMuted(_ muted: Bool, on deviceID: AudioDeviceID) -> Bool {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyMute,
			mScope: kAudioObjectPropertyScopeOutput,
			mElement: kAudioObjectPropertyElementMain
		)
		guard AudioObjectHasProperty(deviceID, &address) else { return false }
		var settable: DarwinBoolean = false
		guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr, settable.boolValue else {
			return false
		}
		var value: UInt32 = muted ? 1 : 0
		let size = UInt32(MemoryLayout<UInt32>.size)
		return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
	}

	private static func adjustVolumeViaAppleScript(deltaPercent: Int) {
		let script = """
		set volSettings to get volume settings
		set curVol to output volume of volSettings
		set nextVol to curVol + (\(deltaPercent))
		if nextVol > 100 then set nextVol to 100
		if nextVol < 0 then set nextVol to 0
		set volume output volume nextVol
		"""
		runAppleScript(script)
	}

	private static func runAppleScript(_ source: String) {
		DispatchQueue.global(qos: .userInitiated).async {
			var error: NSDictionary?
			NSAppleScript(source: source)?.executeAndReturnError(&error)
			if let error = error {
				Roger.error("[ControlCentre] AppleScript fallback error: \(error)")
			}
		}
	}
}
