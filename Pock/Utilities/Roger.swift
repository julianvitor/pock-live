//
//  Roger.swift
//  Pock
//
//  Created by Pierluigi Galdi on 10/03/21.
//

import Foundation

/// Override Swift's `print(_:)` function
public func print(_ data: Any) {
	#if DEBUG
	Swift.print(data)
	#else
	if Roger.shouldEchoToStdout {
		Swift.print(data)
	}
	#endif
}

/// Lightweight and performance-driven logging class with local rotating file output
public class Roger {

    private static var pipeForSTDOUT = Pipe()
    private static var pipeForSTDERR = Pipe()
    fileprivate static var shouldEchoToStdout = false

    private static let maxLogFileSize: UInt64 = 2 * 1024 * 1024
    private static let logQueue = DispatchQueue(label: "io.github.pock-live.file-logger", qos: .utility)
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    public static var logDirectoryURL: URL {
        let baseLogsURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return baseLogsURL
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("pock-live", isDirectory: true)
    }

    public static var logFileURL: URL {
        return logDirectoryURL.appendingPathComponent("pock-live.log", isDirectory: false)
    }

    private static var archivedLogFileURL: URL {
        return logDirectoryURL.appendingPathComponent("pock-live.1.log", isDirectory: false)
    }

    public static func listenForSTDOUTEvents(_ handler: @escaping (String) -> Void) {
        shouldEchoToStdout = true
        setvbuf(stdout, nil, _IONBF, 0)
        dup2(pipeForSTDOUT.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        pipeForSTDOUT.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            let str = String(data: data, encoding: .utf8) ?? "[stdout]: <Invalid-utf8 data of size: \(data.count)>\n"
            async { [str] in
                handler(str)
            }
        }
    }

    public static func listenForSTDERREvents(_ handler: @escaping (String) -> Void) {
        setvbuf(stdout, nil, _IONBF, 0)
        dup2(pipeForSTDERR.fileHandleForWriting.fileDescriptor, STDERR_FILENO)
        pipeForSTDERR.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            let str = String(data: data, encoding: .utf8) ?? "[stderr]: <Invalid-utf8 data of size: \(data.count)>\n"
            async { [str] in
                handler(str)
            }
        }
    }

	/// Log levels
	public enum Level: String, CaseIterable {
		case debug = "[💬]"
		case info = "[ℹ️]"
		case error = "[⛔]"
	}

	/// Allowed levels
	public static var allowedLevels: [Level] = Level.allCases

	/// Helpers
	private class func fileName(at path: String) -> String {
		let components = path.components(separatedBy: "/")
		return components.isEmpty ? "" : components.last!
	}

	private static func appendToLogFile(_ line: String) {
		let timestamped = "\(timestampFormatter.string(from: Date())) \(line)\n"
		guard let data = timestamped.data(using: .utf8) else {
			return
		}
		logQueue.async {
			let fileManager = FileManager.default
			let directoryURL = logDirectoryURL
			let fileURL = logFileURL
			do {
				if !fileManager.fileExists(atPath: directoryURL.path) {
					try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: nil)
				}
				if fileManager.fileExists(atPath: fileURL.path),
				   let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
				   let fileSize = attrs[.size] as? UInt64,
				   fileSize >= maxLogFileSize {
					let backupURL = archivedLogFileURL
					try? fileManager.removeItem(at: backupURL)
					try? fileManager.moveItem(at: fileURL, to: backupURL)
				}
				if !fileManager.fileExists(atPath: fileURL.path) {
					fileManager.createFile(atPath: fileURL.path, contents: nil, attributes: nil)
				}
				let handle = try FileHandle(forWritingTo: fileURL)
				defer {
					if #available(macOS 10.15, *) {
						try? handle.close()
					} else {
						handle.closeFile()
					}
				}
				if #available(macOS 10.15.4, *) {
					try handle.seekToEnd()
					try handle.write(contentsOf: data)
				} else {
					handle.seekToEndOfFile()
					handle.write(data)
				}
			} catch {
				// Ignore local file logging errors so UI flow is never impacted.
			}
		}
	}

	/// Base
	private static func _baseLogString(level: Level, file: String = #file, function: String = #function, line: Int = #line, _ data: Any?) {
		guard allowedLevels.contains(level) else {
			return
		}
		let base = "\(level.rawValue)[\(fileName(at: file))][\(function)]:\(line)"
		let formatted = data.map { "\(base) -> \($0)" } ?? "\(base) -> `null`"
		print(formatted)
		appendToLogFile(formatted)
	}

	/// Log debug message (💬)
	public static func debug(_ data: Any?, file: String = #file, function: String = #function, line: Int = #line) {
		_baseLogString(level: .debug, file: file, function: function, line: line, data)
	}

	/// Log info message (ℹ️)
	public static func info(_ data: Any?, file: String = #file, function: String = #function, line: Int = #line) {
		_baseLogString(level: .info, file: file, function: function, line: line, data)
	}

	/// Log error message (⛔)
	public static func error(_ data: Any?, file: String = #file, function: String = #function, line: Int = #line) {
		_baseLogString(level: .error, file: file, function: function, line: line, data)
	}

}
