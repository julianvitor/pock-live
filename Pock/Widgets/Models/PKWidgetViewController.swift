//
//  PKWidgetViewController.swift
//  Pock
//
//  Created by Pierluigi Galdi on 11/03/21.
//

import AppKit
import PockKit

internal class PKWidgetViewController: NSViewController {
	
	/// Data
	private weak var widgetItem: PKWidgetTouchBarItem!
	private var widgetIdentifier: String!
	
	/// Initialiser
	convenience init(item: PKWidgetTouchBarItem) {
		self.init()
		widgetIdentifier = item.identifier.rawValue
		widgetItem = item
		view = item.widget?.view ?? NSView(frame: .zero)
	}
	
	deinit {
		Roger.debug("[\(widgetIdentifier ?? "Unknown")][viewController] - deinit")
	}
	
	/// Overrides
	override func viewWillAppear() {
		super.viewWillAppear()
		widgetItem?.widget?.viewWillAppear?()
	}
	
	override func viewDidAppear() {
		super.viewDidAppear()
		widgetItem?.widget?.viewDidAppear?()
		if widgetIdentifier == "com.pigigaldi.pock.Status" {
			[0.0, 0.15, 0.5].forEach { delay in
				async(after: delay) { [weak self] in
					self?.attachStatusTapRecognizersIfNeeded()
				}
			}
		}
	}

	private func attachStatusTapRecognizersIfNeeded() {
		guard widgetIdentifier == "com.pigigaldi.pock.Status",
			  let stackView = (view as? NSStackView) ?? view.findViews(subclassOf: NSStackView.self).first else {
			return
		}
		for itemView in stackView.arrangedSubviews {
			guard !itemView.gestureRecognizers.contains(where: { $0 is StatusMenuClickGestureRecognizer }),
				  let menu = detectStatusMenu(for: itemView) else {
				continue
			}
			let directRecognizer = StatusMenuClickGestureRecognizer(menu: menu, target: self, action: #selector(handleStatusMenuTap(_:)))
			directRecognizer.allowedTouchTypes = .direct
			itemView.addGestureRecognizer(directRecognizer)

			let mouseRecognizer = StatusMenuClickGestureRecognizer(menu: menu, target: self, action: #selector(handleStatusMenuTap(_:)))
			itemView.addGestureRecognizer(mouseRecognizer)
		}
	}

	private func detectStatusMenu(for itemView: NSView) -> SystemStatusMenu? {
		for child in Mirror(reflecting: itemView).children {
			if child.label == "item" {
				let typeName = String(describing: type(of: child.value))
				if typeName.contains("SWifiItem") { return .wifi }
				if typeName.contains("SPowerItem") { return .battery }
			}
		}
		let labels = itemView.findViews(subclassOf: NSTextField.self)
		let images = itemView.findViews(subclassOf: NSImageView.self)
		if labels.contains(where: { $0.stringValue.contains("%") }) {
			return .battery
		}
		if images.count == 1 && labels.isEmpty {
			return .wifi
		}
		return nil
	}

	@objc private func handleStatusMenuTap(_ recognizer: StatusMenuClickGestureRecognizer) {
		guard recognizer.state == .ended else { return }
		recognizer.menu.open()
	}
	
	override func viewWillDisappear() {
		super.viewWillDisappear()
		widgetItem?.widget?.viewWillDisappear?()
	}
	
	override func viewDidDisappear() {
		super.viewDidDisappear()
		widgetItem?.widget?.viewDidDisappear?()
	}
	
}

private final class StatusMenuClickGestureRecognizer: NSClickGestureRecognizer {
	let menu: SystemStatusMenu

	init(menu: SystemStatusMenu, target: Any?, action: Selector?) {
		self.menu = menu
		super.init(target: target, action: action)
	}

	required init?(coder: NSCoder) {
		return nil
	}
}
