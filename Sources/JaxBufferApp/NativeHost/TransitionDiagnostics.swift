import Cocoa
import Foundation

/// Lightweight structured transition & rendering diagnostic tracer.
/// Writes microsecond-stamped visual handoff events to `~/Library/Logs/top.jaxcn.buffer/transition_trace.log`
/// (never logs user buffer content; auto-rotates at 512 KB).
@MainActor
public final class TransitionDiagnostics {
  public static let shared = TransitionDiagnostics()

  public let logURL: URL
  private let t0: CFTimeInterval
  private var enabled: Bool
  private let ioQueue = DispatchQueue(label: "top.jaxcn.jaxbuffer.transition.trace", qos: .utility)

  private init() {
    let logsDir = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/top.jaxcn.buffer", isDirectory: true)
    try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
    self.logURL = logsDir.appendingPathComponent("transition_trace.log")
    self.t0 = CACurrentMediaTime()
    self.enabled = true
    let url = self.logURL
    ioQueue.async {
      Self.rotateIfNeeded(at: url)
    }
    log("session.start", "pid=\(ProcessInfo.processInfo.processIdentifier) args=\(CommandLine.arguments.dropFirst().joined(separator: " "))")
  }

  public func resetForNewRun() {
    let url = self.logURL
    ioQueue.async {
      try? "".write(to: url, atomically: true, encoding: .utf8)
    }
    log("session.reset", "pid=\(ProcessInfo.processInfo.processIdentifier)")
  }

  public func log(_ tag: String, _ detail: String = "") {
    guard enabled else { return }
    let ms = (CACurrentMediaTime() - t0) * 1000.0
    let url = self.logURL
    ioQueue.async {
      let line = String(format: "[%8.2f ms] %-28s %@\n", ms, (tag as NSString).utf8String!, detail)
      if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
          _ = try? handle.seekToEnd()
          try? handle.write(contentsOf: data)
          try? handle.close()
        } else {
          try? data.write(to: url, options: .atomic)
        }
      }
    }
  }

  private nonisolated static func rotateIfNeeded(at url: URL) {
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
       let size = attrs[.size] as? Int, size > 512 * 1024 {
      try? FileManager.default.removeItem(at: url)
    }
  }
}
