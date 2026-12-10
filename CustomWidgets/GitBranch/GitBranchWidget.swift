//
//  GitBranchWidget.swift
//  GitBranch
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import PockKit

private struct GitRepoState {
	let repoName: String
	let repoPath: String
	let branch: String
	let isDirty: Bool
	let recentBranches: [String]
}

private final class GitBranchTouchBarView: NSView {
	private static let workspaceRoots: [String] = ["Dev", "Projects", "Code", "Developer"]
	private static let litNotification = Notification.Name("io.github.pock-live.touchBarLitDidChange")

	private struct CachedQuery {
		let repoPath: String
		let activityDate: Date?
		let headRaw: String
		let state: GitRepoState
		let lastDirtyCheckUptime: TimeInterval
	}
	private static let cacheLock = NSLock()
	private static var cachedQuery: CachedQuery?

	private var state: GitRepoState?
	private var lastKnownRepoPath: String?
	private var refreshTimer: Timer?
	private var workspaceObserver: NSObjectProtocol?
	private var litObserver: NSObjectProtocol?
	private var isMonitoring = false
	private var isTouchBarLit = true
	private var copiedResetWorkItem: DispatchWorkItem?
	private var branchesHideWorkItem: DispatchWorkItem?
	private var isShowingCopiedFeedback = false
	private var isShowingBranchesList = false
	private var isRefreshing = false
	private var currentWidth: CGFloat = 112

	private let bgLayer = CALayer()
	private let iconView = NSImageView()
	private let branchLabel = NSTextField(labelWithString: "git: —")
	private let statusDot = CALayer()
	private let repoLabel = NSTextField(labelWithString: "")
	private let summaryStack = NSStackView()
	private let branchesStack = NSStackView()

	override var intrinsicContentSize: NSSize {
		return NSSize(width: currentWidth, height: 30)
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

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if window != nil {
			startMonitoring()
		}
	}

	override func layout() {
		super.layout()
		bgLayer.frame = bounds.insetBy(dx: 1, dy: 2)
		statusDot.frame = CGRect(x: bgLayer.bounds.width - 10, y: (bgLayer.bounds.height - 6) * 0.5, width: 6, height: 6)
	}

	func startMonitoring() {
		isMonitoring = true
		if workspaceObserver == nil {
			workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
				forName: NSWorkspace.didActivateApplicationNotification,
				object: nil,
				queue: .main
			) { [weak self] _ in
				guard let self = self, self.isMonitoring, self.isTouchBarLit else { return }
				self.refreshNow()
			}
		}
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
					self.scheduleRefreshTimerIfNeeded()
					self.refreshNow()
				} else {
					self.refreshTimer?.invalidate()
					self.refreshTimer = nil
				}
			}
		}
		guard isTouchBarLit else { return }
		scheduleRefreshTimerIfNeeded()
		refreshNow()
	}

	private func scheduleRefreshTimerIfNeeded() {
		guard refreshTimer == nil else { return }
		let timer = Timer(timeInterval: 4.0, repeats: true) { [weak self] _ in
			self?.refreshNow()
		}
		timer.tolerance = 1.2
		RunLoop.main.add(timer, forMode: .common)
		refreshTimer = timer
	}

	func stopMonitoring() {
		isMonitoring = false
		refreshTimer?.invalidate()
		refreshTimer = nil
		if let observer = workspaceObserver {
			NSWorkspace.shared.notificationCenter.removeObserver(observer)
			workspaceObserver = nil
		}
		if let observer = litObserver {
			NotificationCenter.default.removeObserver(observer)
			litObserver = nil
		}
		copiedResetWorkItem?.cancel()
		copiedResetWorkItem = nil
		branchesHideWorkItem?.cancel()
		branchesHideWorkItem = nil
	}

	private func setupUI() {
		wantsLayer = true
		bgLayer.cornerRadius = 6.5
		bgLayer.backgroundColor = NSColor(white: 0.14, alpha: 1.0).cgColor
		bgLayer.borderWidth = 0.75
		bgLayer.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
		layer?.addSublayer(bgLayer)

		statusDot.cornerRadius = 3
		statusDot.backgroundColor = NSColor.clear.cgColor
		bgLayer.addSublayer(statusDot)

		iconView.imageScaling = .scaleProportionallyDown
		iconView.translatesAutoresizingMaskIntoConstraints = false
		if #available(macOS 11.0, *) {
			iconView.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Git")
		}
		iconView.contentTintColor = NSColor(srgbRed: 0.96, green: 0.50, blue: 0.22, alpha: 1.0)

		branchLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
		branchLabel.textColor = .white
		branchLabel.lineBreakMode = .byTruncatingMiddle
		branchLabel.maximumNumberOfLines = 1
		branchLabel.translatesAutoresizingMaskIntoConstraints = false

		repoLabel.font = NSFont.systemFont(ofSize: 8.5, weight: .regular)
		repoLabel.textColor = NSColor.white.withAlphaComponent(0.62)
		repoLabel.lineBreakMode = .byTruncatingTail
		repoLabel.maximumNumberOfLines = 1
		repoLabel.translatesAutoresizingMaskIntoConstraints = false

		summaryStack.addArrangedSubview(repoLabel)
		summaryStack.addArrangedSubview(branchLabel)
		summaryStack.orientation = .vertical
		summaryStack.alignment = .leading
		summaryStack.spacing = -1.5
		summaryStack.translatesAutoresizingMaskIntoConstraints = false

		branchesStack.orientation = .horizontal
		branchesStack.alignment = .centerY
		branchesStack.spacing = 4
		branchesStack.isHidden = true
		branchesStack.translatesAutoresizingMaskIntoConstraints = false

		addSubview(iconView)
		addSubview(summaryStack)
		addSubview(branchesStack)

		NSLayoutConstraint.activate([
			iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
			iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
			iconView.widthAnchor.constraint(equalToConstant: 13),
			iconView.heightAnchor.constraint(equalToConstant: 13),

			summaryStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
			summaryStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -15),
			summaryStack.centerYAnchor.constraint(equalTo: centerYAnchor),

			branchesStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
			branchesStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
			branchesStack.centerYAnchor.constraint(equalTo: centerYAnchor),
			branchesStack.heightAnchor.constraint(equalToConstant: 24)
		])

		let directTap = NSClickGestureRecognizer(target: self, action: #selector(handleTap))
		directTap.allowedTouchTypes = .direct
		addGestureRecognizer(directTap)
		addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleTap)))
	}

	@objc private func handleTap() {
		guard !isShowingBranchesList else {
			hideBranchesList()
			return
		}
		guard let current = state else {
			refreshNow()
			return
		}
		showBranchesTemporarily(current)
		refreshNow()
	}

	private func showBranchesTemporarily(_ current: GitRepoState) {
		branchesHideWorkItem?.cancel()
		isShowingBranchesList = true
		rebuildBranchButtons(for: current)
		updateLabels()

		let work = DispatchWorkItem { [weak self] in
			self?.hideBranchesList()
		}
		branchesHideWorkItem = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: work)
	}

	private func hideBranchesList() {
		branchesHideWorkItem?.cancel()
		branchesHideWorkItem = nil
		guard isShowingBranchesList else { return }
		isShowingBranchesList = false
		updateLabels()
	}

	private func rebuildBranchButtons(for current: GitRepoState) {
		for arranged in branchesStack.arrangedSubviews {
			branchesStack.removeArrangedSubview(arranged)
			arranged.removeFromSuperview()
		}

		for branchName in current.recentBranches.prefix(3) {
			let isActive = branchName == current.branch
			let button = NSButton(title: branchName, target: self, action: #selector(handleSelectBranchPill(_:)))
			button.toolTip = branchName
			button.setAccessibilityLabel(branchName)
			button.isBordered = false
			button.bezelStyle = .regularSquare
			button.wantsLayer = true
			button.layer?.cornerRadius = 5
			button.layer?.backgroundColor = (isActive
				? NSColor(srgbRed: 0.96, green: 0.50, blue: 0.22, alpha: 0.35)
				: NSColor.white.withAlphaComponent(0.12)).cgColor
			button.layer?.borderWidth = isActive ? 0.8 : 0.0
			button.layer?.borderColor = NSColor(srgbRed: 0.96, green: 0.50, blue: 0.22, alpha: 0.85).cgColor
			let color: NSColor = isActive ? .white : NSColor.white.withAlphaComponent(0.82)
			let font = NSFont.systemFont(ofSize: 9.5, weight: isActive ? .semibold : .regular)
			let displayTitle = branchName.count > 12 ? String(branchName.prefix(11)) + "…" : branchName
			button.attributedTitle = NSAttributedString(
				string: " \(displayTitle) ",
				attributes: [.font: font, .foregroundColor: color]
			)
			button.translatesAutoresizingMaskIntoConstraints = false
			button.heightAnchor.constraint(equalToConstant: 20).isActive = true

			let direct = NSClickGestureRecognizer(target: self, action: #selector(handleSelectBranchPill(_:)))
			direct.allowedTouchTypes = .direct
			button.addGestureRecognizer(direct)
			branchesStack.addArrangedSubview(button)
		}
	}

	@objc private func handleSelectBranchPill(_ sender: Any?) {
		let button: NSButton?
		if let btn = sender as? NSButton {
			button = btn
		} else if let recognizer = sender as? NSGestureRecognizer, let btn = recognizer.view as? NSButton {
			button = btn
		} else {
			button = nil
		}
		guard let branchName = button?.toolTip, !branchName.isEmpty else {
			hideBranchesList()
			return
		}
		NSPasteboard.general.clearContents()
		NSPasteboard.general.setString(branchName, forType: .string)

		hideBranchesList()
		copiedResetWorkItem?.cancel()
		isShowingCopiedFeedback = true
		updateLabels()

		let work = DispatchWorkItem { [weak self] in
			self?.isShowingCopiedFeedback = false
			self?.updateLabels()
		}
		copiedResetWorkItem = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
	}

	private func refreshNow() {
		guard !isRefreshing else { return }
		isRefreshing = true
		let frontmostApp = NSWorkspace.shared.frontmostApplication
		let frontPID = frontmostApp?.processIdentifier
		let fallbackPath = lastKnownRepoPath

		DispatchQueue.global(qos: .utility).async { [weak self] in
			let resolved = Self.resolveRepoState(frontmostPID: frontPID, fallbackRepoPath: fallbackPath)
			DispatchQueue.main.async {
				guard let self = self else { return }
				self.isRefreshing = false
				if let resolved = resolved {
					self.lastKnownRepoPath = resolved.repoPath
				}
				self.state = resolved
				self.updateLabels()
			}
		}
	}

	private func updateLabels() {
		summaryStack.isHidden = isShowingBranchesList
		branchesStack.isHidden = !isShowingBranchesList
		statusDot.isHidden = isShowingBranchesList

		if isShowingBranchesList, let current = state {
			rebuildBranchButtons(for: current)
			let desiredWidth = min(max(118, ceil(branchesStack.fittingSize.width) + 34), 255)
			if abs(currentWidth - desiredWidth) > 2 {
				currentWidth = desiredWidth
				invalidateIntrinsicContentSize()
			}
			return
		}

		if let current = state {
			repoLabel.stringValue = current.repoName
			if isShowingCopiedFeedback {
				branchLabel.stringValue = "Copiado ✓"
				branchLabel.textColor = NSColor(srgbRed: 0.25, green: 0.90, blue: 0.55, alpha: 1.0)
			} else {
				branchLabel.stringValue = current.branch
				branchLabel.textColor = .white
			}
			statusDot.backgroundColor = (current.isDirty
				? NSColor(srgbRed: 1.00, green: 0.72, blue: 0.22, alpha: 1.0)
				: NSColor(srgbRed: 0.24, green: 0.84, blue: 0.48, alpha: 1.0)).cgColor
		} else {
			repoLabel.stringValue = "git"
			branchLabel.stringValue = "sem repo"
			branchLabel.textColor = NSColor.white.withAlphaComponent(0.65)
			statusDot.backgroundColor = NSColor.clear.cgColor
		}

		let textWidth = max(
			branchLabel.attributedStringValue.size().width,
			repoLabel.attributedStringValue.size().width
		)
		let desiredWidth = min(max(84, ceil(textWidth) + 42), 166)
		if abs(currentWidth - desiredWidth) > 2 {
			currentWidth = desiredWidth
			invalidateIntrinsicContentSize()
		}
	}

	private static func resolveRepoState(frontmostPID: pid_t?, fallbackRepoPath: String?) -> GitRepoState? {
		if let pid = frontmostPID,
		   let activeRepo = findRepoForApp(pid: pid),
		   let gitState = queryGit(at: activeRepo) {
			return gitState
		}
		let mostRecent = findMostRecentWorkspaceRepo()
		if let fallbackRepoPath = fallbackRepoPath,
		   let fallbackDate = repoActivityDate(at: fallbackRepoPath),
		   mostRecent?.date == nil || fallbackDate >= mostRecent!.date,
		   let gitState = queryGit(at: fallbackRepoPath) {
			return gitState
		}
		if let recent = mostRecent?.path,
		   let gitState = queryGit(at: recent) {
			return gitState
		}
		if let fallbackRepoPath = fallbackRepoPath,
		   let gitState = queryGit(at: fallbackRepoPath) {
			return gitState
		}
		return nil
	}

	private static func findRepoForApp(pid: pid_t) -> String? {
		var candidateStrings: [String] = []

		if AXIsProcessTrusted() {
			let appElement = AXUIElementCreateApplication(pid)
			var windowRef: CFTypeRef?
			if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
			   let win = windowRef {
				let axWin = win as! AXUIElement
				for attr in [kAXDocumentAttribute, kAXTitleAttribute] {
					var val: CFTypeRef?
					if AXUIElementCopyAttributeValue(axWin, attr as CFString, &val) == .success,
					   let str = val as? String {
						candidateStrings.append(str)
					}
				}
			}
		}

		if let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
			for info in windowList {
				guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
					  ownerPID == pid else { continue }
				if let name = info[kCGWindowName as String] as? String, !name.isEmpty {
					candidateStrings.append(name)
				}
			}
		}

		for text in candidateStrings {
			if let direct = extractGitRootFromText(text) {
				return direct
			}
		}

		let repos = discoverWorkspaceRepos()
		let lowerTexts = candidateStrings.map { $0.lowercased() }
		for repo in repos {
			let name = URL(fileURLWithPath: repo).lastPathComponent.lowercased()
			guard name.count >= 2 else { continue }
			if lowerTexts.contains(where: { $0.contains(name) }) {
				return repo
			}
		}
		return nil
	}

	private static func extractGitRootFromText(_ raw: String) -> String? {
		let cleaned = raw.replacingOccurrences(of: "file://", with: "")
		let home = FileManager.default.homeDirectoryForCurrentUser.path
		let tokens = cleaned.components(separatedBy: CharacterSet(charactersIn: " \t|—[]()\"'"))
		for token in tokens {
			var path = token
			if path.hasPrefix("~/") {
				path = home + String(path.dropFirst())
			}
			guard path.hasPrefix("/") else { continue }
			if let root = ascendingGitRoot(startingAt: path) {
				return root
			}
		}
		return nil
	}

	private static func ascendingGitRoot(startingAt path: String) -> String? {
		let fm = FileManager.default
		var url = URL(fileURLWithPath: path)
		var isDir: ObjCBool = false
		if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
			url.deleteLastPathComponent()
		}
		for _ in 0..<8 {
			if fm.fileExists(atPath: url.appendingPathComponent(".git").path) {
				return url.path
			}
			let parent = url.deletingLastPathComponent()
			if parent.path == url.path { break }
			url = parent
		}
		return nil
	}

	private static func discoverWorkspaceRepos() -> [String] {
		let fm = FileManager.default
		let home = fm.homeDirectoryForCurrentUser
		var found: [String] = []
		for folder in workspaceRoots {
			let root = home.appendingPathComponent(folder, isDirectory: true)
			guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
				continue
			}
			for child in children.prefix(40) {
				if fm.fileExists(atPath: child.appendingPathComponent(".git").path) {
					found.append(child.path)
				}
			}
		}
		return found.sorted { lhs, rhs in
			let lDate = repoActivityDate(at: lhs) ?? .distantPast
			let rDate = repoActivityDate(at: rhs) ?? .distantPast
			return lDate > rDate
		}
	}

	private static func repoActivityDate(at repoPath: String) -> Date? {
		let fm = FileManager.default
		let gitDir = URL(fileURLWithPath: repoPath).appendingPathComponent(".git")
		let candidates = [
			gitDir.appendingPathComponent("HEAD"),
			gitDir.appendingPathComponent("index")
		]
		var latest: Date?
		for url in candidates {
			guard let attrs = try? fm.attributesOfItem(atPath: url.path),
				  let modDate = attrs[.modificationDate] as? Date else {
				continue
			}
			if latest == nil || modDate > latest! {
				latest = modDate
			}
		}
		return latest
	}

	private static func findMostRecentWorkspaceRepo() -> (path: String, date: Date)? {
		var best: (path: String, date: Date)?
		for repo in discoverWorkspaceRepos() {
			guard let modDate = repoActivityDate(at: repo) else {
				continue
			}
			if best == nil || modDate > best!.date {
				best = (repo, modDate)
			}
		}
		return best
	}

	private static func queryGit(at repoPath: String) -> GitRepoState? {
		let gitDir = URL(fileURLWithPath: repoPath).appendingPathComponent(".git")
		let headRaw = (try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8))?
			.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let activity = repoActivityDate(at: repoPath)
		let now = ProcessInfo.processInfo.systemUptime

		cacheLock.lock()
		let cached = cachedQuery
		cacheLock.unlock()

		if let cached = cached,
		   cached.repoPath == repoPath,
		   cached.headRaw == headRaw,
		   cached.activityDate == activity {
			// Skip all git subprocesses if no .git change happened and dirty status was checked recently.
			if now - cached.lastDirtyCheckUptime < 15.0 {
				return cached.state
			}
			let status = runGit(args: ["-C", repoPath, "status", "--porcelain", "--untracked-files=no"]) ?? ""
			let isDirty = !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
			let updated = GitRepoState(
				repoName: cached.state.repoName,
				repoPath: repoPath,
				branch: cached.state.branch,
				isDirty: isDirty,
				recentBranches: cached.state.recentBranches
			)
			cacheLock.lock()
			cachedQuery = CachedQuery(
				repoPath: repoPath,
				activityDate: activity,
				headRaw: headRaw,
				state: updated,
				lastDirtyCheckUptime: now
			)
			cacheLock.unlock()
			return updated
		}

		let parsedBranch: String?
		if headRaw.hasPrefix("ref: refs/heads/") {
			parsedBranch = String(headRaw.dropFirst("ref: refs/heads/".count))
		} else {
			parsedBranch = runGit(args: ["-C", repoPath, "rev-parse", "--abbrev-ref", "HEAD"])?.trimmingCharacters(in: .whitespacesAndNewlines)
		}
		guard let branch = parsedBranch, !branch.isEmpty else {
			return nil
		}
		let status = runGit(args: ["-C", repoPath, "status", "--porcelain", "--untracked-files=no"]) ?? ""
		let isDirty = !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		let rawBranches = runGit(args: [
			"-C", repoPath,
			"for-each-ref", "--sort=-committerdate", "--count=6", "--format=%(refname:short)", "refs/heads"
		]) ?? ""
		var branches = [branch]
		for item in rawBranches.components(separatedBy: .newlines) {
			let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
			if !trimmed.isEmpty && !branches.contains(trimmed) {
				branches.append(trimmed)
			}
			if branches.count >= 3 { break }
		}
		let repoName = URL(fileURLWithPath: repoPath).lastPathComponent
		let fresh = GitRepoState(repoName: repoName, repoPath: repoPath, branch: branch, isDirty: isDirty, recentBranches: branches)
		cacheLock.lock()
		cachedQuery = CachedQuery(
			repoPath: repoPath,
			activityDate: activity,
			headRaw: headRaw,
			state: fresh,
			lastDirtyCheckUptime: now
		)
		cacheLock.unlock()
		return fresh
	}

	private static func runGit(args: [String]) -> String? {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
		process.arguments = args
		let pipe = Pipe()
		process.standardOutput = pipe
		process.standardError = Pipe()
		do {
			try process.run()
		} catch {
			return nil
		}
		let data = pipe.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		guard process.terminationStatus == 0 else { return nil }
		return String(data: data, encoding: .utf8)
	}
}

public class GitBranchWidget: NSObject, PKWidget {
	public static var identifier: String { "io.github.pock-live.widget.GitBranch" }
	public var customizationLabel: String = "Git Branch"
	public var view: NSView!

	private var gitView: GitBranchTouchBarView?

	public required override init() {
		super.init()
		let contentView = GitBranchTouchBarView(frame: NSRect(x: 0, y: 0, width: 112, height: 30))
		self.gitView = contentView
		self.view = contentView
	}

	public func viewWillAppear() {
		gitView?.startMonitoring()
	}

	public func viewDidDisappear() {
		gitView?.stopMonitoring()
	}
}
