/*
* Copyright (c) 2010-2023 Belledonne Communications SARL.
*
* This file is part of linphone
*
* This program is free software: you can redistribute it and/or modify
* it under the terms of the GNU General Public License as published by
* the Free Software Foundation, either version 3 of the License, or
* (at your option) any later version.
*
* This program is distributed in the hope that it will be useful,
* but WITHOUT ANY WARRANTY; without even the implied warranty of
* MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
* GNU General Public License for more details.
*
* You should have received a copy of the GNU General Public License
* along with this program. If not, see <http://www.gnu.org/licenses/>.
*/
// swiftlint:disable line_length

// Singleton instance that logs both info from the App and from the core, using the core log level. ([app] log_level parameter in linphonerc-factory-app

import UIKit
import os
import linphonesw
import linphone
#if USE_CRASHLYTICS
import Firebase
#endif

class Log: LoggingServiceDelegate {
	
	static let instance = Log()
		
	var debugEnabled = true // Todo : bind to app parameters
	var service = LoggingService.Instance
	
	let appGroupName: String = {
		Bundle.main.object(forInfoDictionaryKey: "APP_GROUP_NAME") as? String
		?? {
			fatalError("APP_GROUP_NAME not defined in Info.plist")
		}()
	}()

	private init() {
		service.domain = Bundle.main.bundleIdentifier!
		Core.setLogCollectionPath(path: Factory.Instance.getDataDir(context: nil))
		Core.enableLogCollection(state: LogCollectionState.Enabled)
		setMask()
		LoggingService.Instance.addDelegate(delegate: self)
		
	}
	
	func setMask() {
		if debugEnabled {
			LoggingService.Instance.logLevelMask = UInt(LogLevel.Fatal.rawValue + LogLevel.Error.rawValue + LogLevel.Warning.rawValue + LogLevel.Message.rawValue + LogLevel.Trace.rawValue + LogLevel.Debug.rawValue)
		} else {
			LoggingService.Instance.logLevelMask = UInt(LogLevel.Fatal.rawValue +  LogLevel.Error.rawValue +  LogLevel.Warning.rawValue)
		}
	}
	
	let levelToStrings: [Int: String] =
		[LogLevel.Debug.rawValue: "Debug"
		 , LogLevel.Trace.rawValue: "Trace"
		 , LogLevel.Message.rawValue: "Message"
		 , LogLevel.Warning.rawValue: "Warning"
		 , LogLevel.Error.rawValue: "Error"
		 , LogLevel.Fatal.rawValue: "Fatal"]
	
	let levelToOSleLogLevel: [Int: OSLogType] =
		[LogLevel.Debug.rawValue: .debug,
		 LogLevel.Trace.rawValue: .info,
		 LogLevel.Message.rawValue: .info,
		 LogLevel.Warning.rawValue: .error,
		 LogLevel.Error.rawValue: .error,
		 LogLevel.Fatal.rawValue: .fault]
	
	public class func debug(_ message: String) {
		instance.service.debug(message: message)
	}
	public class func info(_ message: String) {
		instance.service.message(message: message)
	}
	public class func warn(_ message: String) {
		instance.service.warning(message: message)
	}
	public class func error(_ message: String) {
		instance.service.error(message: message)
	}
	public class func fatal(_ message: String) {
		instance.service.fatal(message: message)
	}
	
	private func output(_ message: String, _ level: Int, _ domain: String = Bundle.main.bundleIdentifier!) {
		let log = "[\(domain)][\(levelToStrings[level] ?? "Unkown")] \(message)\n"
		appendDiag(log)
		if #available(iOS 10.0, *) {
			os_log("%{public}@", type: levelToOSleLogLevel[level] ?? .info, log)
		} else {
			NSLog(log)
		}
#if USE_CRASHLYTICS
		if FirebaseApp.app() != nil {
			Crashlytics.crashlytics().log(log)
		}
#endif
	}
		
	// MARK: - miPhone diagnostics: own rolling log file (the SDK log collection upload was sending empty bodies)
	private let diagQueue = DispatchQueue(label: "vn.tekomi.miphone.diaglog")
	static let diagFileURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("miphone-diag.log")

	private func appendDiag(_ text: String) {
		diagQueue.async {
			let url = Log.diagFileURL
			let stamp = ISO8601DateFormatter().string(from: Date())
			guard let data = "\(stamp) \(text)".data(using: .utf8) else { return }
			if !FileManager.default.fileExists(atPath: url.path) {
				FileManager.default.createFile(atPath: url.path, contents: nil)
			}
			if let h = try? FileHandle(forWritingTo: url) {
				h.seekToEndOfFile()
				h.write(data)
				let size = h.offsetInFile
				h.closeFile()
				if size > 3_000_000, let all = try? Data(contentsOf: url) {
					try? all.suffix(1_500_000).write(to: url)
				}
			}
		}
	}

	/// POST the rolling diagnostic log to the PBX log receiver.
	public class func uploadDiagLogs(reason: String) {
		instance.diagQueue.async {
			guard let body = try? Data(contentsOf: Log.diagFileURL), !body.isEmpty,
				  let url = URL(string: "https://td1.tekomi.vn/applogs/miphone") else { return }
			let info = Bundle.main.infoDictionary
			let header = "# miPhone diag upload reason=\(reason) bundle=\(Bundle.main.bundleIdentifier ?? "") version=\(info?["CFBundleShortVersionString"] ?? "")(\(info?["CFBundleVersion"] ?? "")) ios=\(UIDevice.current.systemVersion)\n"
			var req = URLRequest(url: url)
			req.httpMethod = "POST"
			req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
			var payload = Data(header.utf8)
			payload.append(body)
			URLSession.shared.uploadTask(with: req, from: payload) { _, resp, err in
				instance.service.message(message: "[miPhone-diag] log upload finished status=\((resp as? HTTPURLResponse)?.statusCode ?? -1) err=\(err?.localizedDescription ?? "none")")
			}.resume()
		}
	}

	func onLogMessageWritten(logService: LoggingService, domain: String, level: LogLevel, message: String) {
		output(message, level.rawValue, domain)
	}

	public class func stackTrace() {
		Thread.callStackSymbols.forEach { print($0) }
	}
	
	// Debug
	public class func cdlog(_ message: String) {
		info("cdes>\(message)")
	}
	public class func bmlog(_ message: String) {
		info("bmar>\(message)")
	}
	public class func qelog(_ message: String) {
		info("qarg>\(message)")
	}
		
}

// swiftlint:enable line_length
