//
//  PreferencesViewController.swift
//  Pock
//
//  Created by Pierluigi Galdi on 02/05/21.
//

import ApplicationServices
import Cocoa

class PreferencesViewController: NSViewController {

    // MARK: UI Elements
	@IBOutlet private weak var versionLabel: NSTextField!
	
	/// General
	@IBOutlet private weak var generalTitleLabel: NSTextField!
	@IBOutlet private weak var allowBlankTouchBarCheckbox: NSButton!
	@IBOutlet private weak var allowBlankTouchBarDescriptionLabel: NSTextField!
	@IBOutlet private weak var launchAtLoginCheckbox: NSButton!
	
	/// Layout Styles
	@IBOutlet private weak var layoutStyleTitleLabel: NSTextField!
	@IBOutlet private weak var layoutStyleWithControlStripButton: NSButton!
	@IBOutlet private weak var layoutStyleWithControlStripLabel: NSTextField!
	@IBOutlet private weak var layoutStyleFullWidthButton: NSButton!
	@IBOutlet private weak var layoutStyleFullWidthLabel: NSTextField!
	
	/// Double `^ control` shortcut
	@IBOutlet private weak var doubleControlTitleLabel: NSTextField!
	@IBOutlet private weak var doubleControlDescriptionLabel: NSTextField!
	@IBOutlet private weak var defaultTouchBarPresentationModeLabel: NSTextField!
	@IBOutlet private weak var defaultTouchBarPresentationModePopUp: NSPopUpButton!
	@IBOutlet private weak var defaultTouchBarPresentationModeDesc: NSTextField!
	
	/// Cursor options
	@IBOutlet private weak var cursorOptionsTitleLabel: NSTextField!
	@IBOutlet private weak var enableMouseSupportCheckbox: NSButton!
	@IBOutlet private weak var showTrackingAreaCheckbox: NSButton!
	
	/// Update sections
	@IBOutlet private weak var checkForUpdatesOnceADayCheckbox: NSButton!
	@IBOutlet private weak var checkForUpdatesNowButton: NSButton!
    @IBOutlet private weak var checkForUpdatesSpinner: NSProgressIndicator!

	/// Edge Glow
	private let edgeGlowTitleLabel = NSTextField(labelWithString: "")
	private let edgeGlowEnabledCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
	private let edgeGlowDurationLabel = NSTextField(labelWithString: "")
	private let edgeGlowDurationValueLabel = NSTextField(labelWithString: "")
	private let edgeGlowDurationStepper = NSStepper()
	private let edgeGlowTestButton = NSButton(title: "", target: nil, action: nil)
	private let edgeGlowStyleLabel = NSTextField(labelWithString: "")
	private let edgeGlowStyleSegmentedControl = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
	private let edgeGlowColorWell = NSColorWell()
	private let idleEffectEnabledCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
	private let idleDelayLabel = NSTextField(labelWithString: "")
	private let idleDelayValueLabel = NSTextField(labelWithString: "")
	private let idleDelayStepper = NSStepper()
	private let onekoCatEnabledCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
	private let accessibilityHintButton = NSButton(title: "", target: nil, action: nil)
	
	// MARK: Overrides
	
	override var title: String? {
		get {
			return "preferences.window.title".localized
		}
		set {
			view.window?.title = newValue ?? ""
		}
	}
	
	override func viewDidLoad() {
		super.viewDidLoad()
		installEdgeGlowSection()
		configureUIElements()
		localizeUIElements()
	}
	
	override func viewWillAppear() {
		super.viewWillAppear()
		updateEdgeGlowUIElements()
		NSApp.activate(ignoringOtherApps: true)
	}
	
	override func viewDidAppear() {
		super.viewDidAppear()
		shouldAskToupdate { [weak self] newVersion in
			if let self = self, let new = newVersion {
                self.checkForUpdatesNowButton.title = "preferences.updates.new-version-available.title".localized
                self.checkForUpdatesNowButton.bezelColor = .controlAccentColor
                self.showUpdateAlert(for: new)
			}
		}
	}
	
	override func viewWillDisappear() {
		super.viewWillDisappear()
		edgeGlowColorWell.deactivate()
		if NSColorPanel.shared.isVisible {
			NSColorPanel.shared.orderOut(nil)
		}
		NSApp.deactivate()
	}
	
	deinit {
		Roger.debug("[Preferences][ViewController] - deinit")
	}
	
	// MARK: Configure UI Elements
	private func configureUIElements() {
		/// Checkboxes
		allowBlankTouchBarCheckbox.state = Preferences[.allowBlankTouchBar] == true ? .on : .off
		launchAtLoginCheckbox.state  = Preferences[.launchAtLogin] == true ? .on : .off
		enableMouseSupportCheckbox.state = Preferences[.mouseSupportEnabled] == true ? .on : .off
		showTrackingAreaCheckbox.state = Preferences[.showTrackingArea] == true ? .on : .off
		showTrackingAreaCheckbox.isEnabled = Preferences[.mouseSupportEnabled] == true
		checkForUpdatesOnceADayCheckbox.state = Preferences[.checkForUpdatesOnceADay] == true ? .on : .off
        checkForUpdatesSpinner.stopAnimation(nil)
        checkForUpdatesNowButton.bezelColor = .windowFrameColor
		/// Layout Style
		updateLayoutStyleUIElements()
		/// Default Touch Bar Presentation Mode
		updateDefaultPresentationModePopUpButton()
		/// Edge Glow
		updateEdgeGlowUIElements()
		/// Build info
		versionLabel.stringValue = Updater.fullAppVersion
	}
	
	private func localizeUIElements() {
		generalTitleLabel.stringValue = "preferences.general.title".localized
		allowBlankTouchBarCheckbox.title = "preferences.general.allow-blank-touchbar.title".localized
		allowBlankTouchBarDescriptionLabel.stringValue = "preferences.general.allow-blank-touchbar.desc".localized
		launchAtLoginCheckbox.title = "preferences.general.launch-at-login".localized
		
		layoutStyleTitleLabel.stringValue = "preferences.layout.title".localized
		
		doubleControlTitleLabel.stringValue = "preferences.double-control.title".localized
		doubleControlDescriptionLabel.stringValue = "preferences.double-control.desc".localized
		defaultTouchBarPresentationModeLabel.stringValue = "preferences.default-touchbar.shows".localized
		defaultTouchBarPresentationModeDesc.stringValue = "preferences.default-touchbar.desc".localized
		
		cursorOptionsTitleLabel.stringValue = "preferences.cursor-options.title".localized
		enableMouseSupportCheckbox.title = "preferences.cursor-options.enable-mouse-support".localized
		showTrackingAreaCheckbox.title = "preferences.cursor-options.show-tracking-area".localized

		edgeGlowTitleLabel.stringValue = "preferences.edge-glow.title".localized
		edgeGlowEnabledCheckbox.title = "preferences.edge-glow.enable".localized
		edgeGlowDurationLabel.stringValue = "preferences.edge-glow.duration".localized
		edgeGlowTestButton.title = "preferences.edge-glow.test".localized
		edgeGlowStyleLabel.stringValue = "preferences.edge-glow.style".localized
		edgeGlowStyleSegmentedControl.setLabel(EdgeGlowStyle.solid.title, forSegment: 0)
		edgeGlowStyleSegmentedControl.setLabel(EdgeGlowStyle.rainbow.title, forSegment: 1)
		idleEffectEnabledCheckbox.title = "preferences.edge-glow.idle.enable".localized
		idleDelayLabel.stringValue = "preferences.edge-glow.idle.delay".localized
		onekoCatEnabledCheckbox.title = "preferences.edge-glow.oneko.enable".localized
		accessibilityHintButton.title = "preferences.edge-glow.accessibility.hint".localized
		
		checkForUpdatesOnceADayCheckbox.title = "preferences.updates.check-for-updates-once-a-day".localized
		checkForUpdatesNowButton.title = "general.action.check-for-updates".localized
	}

	private func installEdgeGlowSection() {
		guard let cursorSection = cursorOptionsTitleLabel.superview,
			  let mainStack = cursorSection.superview as? NSStackView else {
			return
		}
		edgeGlowTitleLabel.font = cursorOptionsTitleLabel.font
		edgeGlowTitleLabel.textColor = cursorOptionsTitleLabel.textColor

		edgeGlowEnabledCheckbox.target = self
		edgeGlowEnabledCheckbox.action = #selector(didChangeEdgeGlowEnabled(_:))

		edgeGlowDurationLabel.font = defaultTouchBarPresentationModeLabel.font
		edgeGlowDurationValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: .regular)
		edgeGlowDurationStepper.minValue = 1
		edgeGlowDurationStepper.maxValue = 60
		edgeGlowDurationStepper.increment = 1
		edgeGlowDurationStepper.valueWraps = false
		edgeGlowDurationStepper.target = self
		edgeGlowDurationStepper.action = #selector(didChangeEdgeGlowDuration(_:))

		edgeGlowTestButton.bezelStyle = .rounded
		edgeGlowTestButton.target = self
		edgeGlowTestButton.action = #selector(didClickTestEdgeGlow(_:))

		let durationRow = NSStackView(views: [edgeGlowDurationLabel, edgeGlowDurationValueLabel, edgeGlowDurationStepper, edgeGlowTestButton])
		durationRow.orientation = .horizontal
		durationRow.alignment = .centerY
		durationRow.spacing = 8

		edgeGlowStyleLabel.font = defaultTouchBarPresentationModeLabel.font
		edgeGlowStyleLabel.textColor = .labelColor

		edgeGlowStyleSegmentedControl.target = self
		edgeGlowStyleSegmentedControl.action = #selector(didChangeEdgeGlowStyle(_:))

		edgeGlowColorWell.target = self
		edgeGlowColorWell.action = #selector(didChangeEdgeGlowColor(_:))
		NSLayoutConstraint.activate([
			edgeGlowColorWell.widthAnchor.constraint(equalToConstant: 44),
			edgeGlowColorWell.heightAnchor.constraint(equalToConstant: 22)
		])

		let styleRow = NSStackView(views: [edgeGlowStyleLabel, edgeGlowStyleSegmentedControl, edgeGlowColorWell])
		styleRow.orientation = .horizontal
		styleRow.alignment = .centerY
		styleRow.spacing = 10

		idleEffectEnabledCheckbox.target = self
		idleEffectEnabledCheckbox.action = #selector(didChangeIdleEffectEnabled(_:))

		idleDelayLabel.font = defaultTouchBarPresentationModeLabel.font
		idleDelayValueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: .regular)
		idleDelayStepper.minValue = 3
		idleDelayStepper.maxValue = 120
		idleDelayStepper.increment = 1
		idleDelayStepper.valueWraps = false
		idleDelayStepper.target = self
		idleDelayStepper.action = #selector(didChangeIdleDelay(_:))

		let idleDelayRow = NSStackView(views: [idleDelayLabel, idleDelayValueLabel, idleDelayStepper])
		idleDelayRow.orientation = .horizontal
		idleDelayRow.alignment = .centerY
		idleDelayRow.spacing = 8

		accessibilityHintButton.bezelStyle = .inline
		accessibilityHintButton.controlSize = .small
		accessibilityHintButton.contentTintColor = .linkColor
		accessibilityHintButton.target = self
		accessibilityHintButton.action = #selector(didClickAccessibilityHint(_:))

		onekoCatEnabledCheckbox.target = self
		onekoCatEnabledCheckbox.action = #selector(didChangeOnekoCatEnabled(_:))

		let sectionStack = NSStackView(views: [
			edgeGlowTitleLabel,
			edgeGlowEnabledCheckbox,
			durationRow,
			accessibilityHintButton,
			idleEffectEnabledCheckbox,
			idleDelayRow,
			styleRow,
			onekoCatEnabledCheckbox
		])
		sectionStack.orientation = .vertical
		sectionStack.alignment = .leading
		sectionStack.spacing = 6

		let separator = NSBox()
		separator.boxType = .separator
		separator.setContentHuggingPriority(.init(750), for: .vertical)
		separator.widthAnchor.constraint(equalToConstant: 305).isActive = true

		mainStack.addArrangedSubview(separator)
		mainStack.addArrangedSubview(sectionStack)
		sectionStack.trailingAnchor.constraint(equalTo: mainStack.trailingAnchor).isActive = true
	}

	private func updateEdgeGlowUIElements() {
		let isGlowEnabled: Bool = Preferences[.edgeGlowEnabled]
		let isIdleEnabled: Bool = Preferences[.touchBarIdleEffectEnabled]
		let isAnyEffectEnabled = isGlowEnabled || isIdleEnabled
		let style: EdgeGlowStyle = Preferences[.edgeGlowStyle]

		edgeGlowEnabledCheckbox.state = isGlowEnabled ? .on : .off
		let duration = Int(Preferences.edgeGlowNotificationDuration.rounded())
		edgeGlowDurationStepper.integerValue = duration
		edgeGlowDurationStepper.isEnabled = isGlowEnabled
		edgeGlowDurationValueLabel.stringValue = "\(duration) s"
		edgeGlowDurationLabel.textColor = isGlowEnabled ? .labelColor : .disabledControlTextColor
		edgeGlowDurationValueLabel.textColor = isGlowEnabled ? .labelColor : .disabledControlTextColor
		edgeGlowTestButton.isEnabled = isGlowEnabled

		idleEffectEnabledCheckbox.state = isIdleEnabled ? .on : .off
		let delay = Int(Preferences.touchBarIdleDelay.rounded())
		idleDelayStepper.integerValue = delay
		idleDelayStepper.isEnabled = isIdleEnabled
		idleDelayValueLabel.stringValue = "\(delay) s"
		idleDelayLabel.textColor = isIdleEnabled ? .labelColor : .disabledControlTextColor
		idleDelayValueLabel.textColor = isIdleEnabled ? .labelColor : .disabledControlTextColor

		edgeGlowStyleSegmentedControl.selectedSegment = style == .solid ? 0 : 1
		edgeGlowStyleSegmentedControl.isEnabled = isAnyEffectEnabled
		edgeGlowStyleLabel.textColor = isAnyEffectEnabled ? .labelColor : .disabledControlTextColor
		edgeGlowColorWell.color = Preferences.edgeGlowColor
		let isColorActive = isAnyEffectEnabled && style == .solid
		edgeGlowColorWell.isEnabled = isColorActive
		edgeGlowColorWell.alphaValue = isColorActive ? 1.0 : 0.4
		if !isColorActive {
			edgeGlowColorWell.deactivate()
		}

		onekoCatEnabledCheckbox.state = (Preferences[.onekoCatEnabled] as Bool) ? .on : .off
		accessibilityHintButton.isHidden = !isGlowEnabled || AXIsProcessTrusted()
	}

	@objc private func didChangeOnekoCatEnabled(_ sender: NSButton) {
		Preferences[.onekoCatEnabled] = sender.state == .on
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}

	@objc private func didChangeEdgeGlowEnabled(_ sender: NSButton) {
		Preferences[.edgeGlowEnabled] = sender.state == .on
		updateEdgeGlowUIElements()
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}

	@objc private func didChangeEdgeGlowDuration(_ sender: NSStepper) {
		Preferences.edgeGlowNotificationDuration = Double(sender.integerValue)
		updateEdgeGlowUIElements()
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}

	@objc private func didClickTestEdgeGlow(_ sender: NSButton) {
		NotificationCenter.default.post(name: .edgeGlowTestRequested, object: nil)
	}

	@objc private func didChangeIdleEffectEnabled(_ sender: NSButton) {
		Preferences[.touchBarIdleEffectEnabled] = sender.state == .on
		updateEdgeGlowUIElements()
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}

	@objc private func didChangeIdleDelay(_ sender: NSStepper) {
		Preferences.touchBarIdleDelay = Double(sender.integerValue)
		updateEdgeGlowUIElements()
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}

	@objc private func didClickAccessibilityHint(_ sender: NSButton) {
		if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
			NSWorkspace.shared.open(url)
		}
	}

	@objc private func didChangeEdgeGlowStyle(_ sender: NSSegmentedControl) {
		let style: EdgeGlowStyle = sender.selectedSegment == 0 ? .solid : .rainbow
		Preferences[.edgeGlowStyle] = style.rawValue
		updateEdgeGlowUIElements()
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}

	@objc private func didChangeEdgeGlowColor(_ sender: NSColorWell) {
		Preferences.edgeGlowColor = sender.color
		NotificationCenter.default.post(name: .edgeGlowSettingsDidChange, object: nil)
	}
	
	private func updateDefaultPresentationModePopUpButton() {
		let mode: PresentationMode = Preferences[.userDefinedPresentationMode]
		defaultTouchBarPresentationModePopUp.removeAllItems()
		defaultTouchBarPresentationModePopUp.addItems(withTitles: PresentationMode.allCases.compactMap({ $0.title }))
		defaultTouchBarPresentationModePopUp.selectItem(withTitle: mode.title)
	}
	
	private func updateLayoutStyleUIElements() {
		func resizeButton(_ button: NSButton, minify: Bool) {
			if let constraint = button.constraints.first(where: { $0.identifier == "layout-style.option.width" }) {
				NSAnimationContext.runAnimationGroup { context in
					context.duration = 0.2725
					context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
					constraint.animator().constant = minify ? 140 : 280
					button.superview?.animator().alphaValue = minify ? 0.525 : 1.0
				}
			}
		}
		let style: LayoutStyle = Preferences[.layoutStyle]
		switch style {
		case .withControlStrip:
			resizeButton(layoutStyleWithControlStripButton, minify: false)
			resizeButton(layoutStyleFullWidthButton, minify: true)
		case .fullWidth:
			resizeButton(layoutStyleWithControlStripButton, minify: true)
			resizeButton(layoutStyleFullWidthButton, minify: false)
		}
	}
	
	// MARK: Actions
	
	@IBAction private func didChangeLayoutStyle(for button: NSButton) {
		let style: LayoutStyle
		switch button {
		case layoutStyleWithControlStripButton:
			style = .withControlStrip
		case layoutStyleFullWidthButton:
			style = .fullWidth
		default:
			return
		}
		guard Preferences[.layoutStyle] != style else {
			return
		}
		Preferences[.layoutStyle] = style.rawValue
		updateLayoutStyleUIElements()
		async(after: 0.4) {
			NotificationCenter.default.post(name: .shouldReloadPock, object: nil)
		}
	}
	
	@IBAction private func didChangeDefaultTouchBarPresentationMode(_ button: NSPopUpButton) {
		let presentationMode = PresentationMode.allCases.without(.undefined)[defaultTouchBarPresentationModePopUp.indexOfSelectedItem]
		if Preferences[.userDefinedPresentationMode] as PresentationMode != presentationMode {
			Preferences[.userDefinedPresentationMode] = presentationMode.rawValue
			if AppController.shared.pockTouchBarController?.isVisible == nil || false {
				TouchBarHelper.setPresentationMode(to: presentationMode)
			}
		}
	}
	
	@IBAction private func didChangePreferencesOption(for button: NSButton) {
		let key: Preferences.Keys
		var shouldReloadPock: Bool = true
		let newValue = button.state == .on
		switch button {
		case allowBlankTouchBarCheckbox:
			key = .allowBlankTouchBar
		
		case launchAtLoginCheckbox:
			key = .launchAtLogin
			shouldReloadPock = false
		
		case enableMouseSupportCheckbox:
			key = .mouseSupportEnabled
			showTrackingAreaCheckbox.isEnabled = newValue
		
		case showTrackingAreaCheckbox:
			key = .showTrackingArea
		
		case checkForUpdatesOnceADayCheckbox:
			key = .checkForUpdatesOnceADay
			shouldReloadPock = false
			
		default:
			return
		}
		Preferences[key] = newValue
		if shouldReloadPock {
			async {
				NotificationCenter.default.post(name: .shouldReloadPock, object: nil)
			}
		}
		if button == checkForUpdatesOnceADayCheckbox {
			async {
				NotificationCenter.default.post(name: .shouldEnableAutomaticUpdates, object: nil)
			}
		}
	}
	
	// MARK: Core-update stuff
	
	private func shouldAskToupdate(_ completion: @escaping (Version?) -> Void) {
		AppController.shared.fetchLatestVersions { [completion] in
			let currentVersion = Updater.fullAppVersion
            if let core = Updater.cachedLatestReleases?.core, core.name.isGreatherThan(currentVersion) {
				completion(core)
			} else {
				completion(nil)
			}
		}
	}
	
	@IBAction private func checkForUpdates(_ sender: NSButton) {
        checkForUpdatesSpinner.startAnimation(nil)
		checkForUpdatesNowButton.isEnabled = false
		checkForUpdatesNowButton.title = "general.action.checking".localized
        async(after: 1) { [weak self] in
            self?.shouldAskToupdate { [weak self] newVersion in
                guard let self = self else {
                    return
                }
                let newVersionAvailable = newVersion != nil
                self.checkForUpdatesNowButton.title = newVersionAvailable ? "preferences.updates.new-version-available.title".localized : "general.action.check-for-updates".localized
                self.checkForUpdatesNowButton.bezelColor = newVersionAvailable ? .controlAccentColor : .windowFrameColor
                self.checkForUpdatesNowButton.isEnabled = true
                self.checkForUpdatesSpinner.stopAnimation(nil)
                self.showUpdateAlert(for: newVersion)
            }
        }
	}
	
	private func showUpdateAlert(for version: Version?) {
		let currentVersion = Updater.fullAppVersion
		if let newVersion = version {
			self.showAlert(
				title: "preferences.updates.new-version-available.title".localized,
				message: "preferences.updates.new-version-available.message".localized(currentVersion, newVersion.name),
				buttons: ["general.action.update".localized, "general.action.later".localized],
				completion: { response in
					switch response {
					case .alertFirstButtonReturn:
						async {
							AppController.shared.openWebsite(newVersion.link)
						}
					default:
						return
					}
				}
			)
		} else {
			self.showAlert(
				title: "preferences.updates.already-on-latest-version.title".localized(currentVersion),
				message: "preferences.updates.already-on-latest-version.message".localized
			)
		}
	}
	
	private func showAlert(title: String, message: String, buttons: [String] = [], completion: ((NSApplication.ModalResponse) -> Void)? = nil) {
		async { [weak self] in
			guard let window = self?.view.window else {
				return
			}
			let alert = NSAlert()
			alert.alertStyle = NSAlert.Style.informational
			alert.messageText = title
			alert.informativeText = message
			for buttonTitle in buttons {
				alert.addButton(withTitle: buttonTitle)
			}
			alert.beginSheetModal(for: window, completionHandler: completion)
		}
	}
	
}
