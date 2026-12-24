// ShellProcessRunner.swift
// OpenClip
//
// Shared subprocess executor for the shell and script runtimes. Pipes are read via GCD readability
// handlers so a stuck child cannot wedge the cooperative pool; stdin is closed up front so scripts
// always see EOF. Non-zero exits throw with stderr as the message.
import Foundation
import UniformTypeIdentifiers
#if canImport(Darwin)
import Darwin
#endif

public final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    public init(initialValue: Bool = false) {
        self.flag = initialValue
    }

    public func set() {
        lock.lock()
        defer { lock.unlock() }
        flag = true
    }

    public var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    public func markTimedOut() { set() }
    public var isTimedOut: Bool { isSet }
    public func markCancelled() { set() }
    public var isCancelled: Bool { isSet }
}

public typealias TimeoutFlag = AtomicFlag
public typealias CancellationFlag = AtomicFlag

/// Lets Task cancellation terminate the process group immediately.
final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func set(_ process: Process) {
        lock.lock()
        self.process = process
        let shouldKill = cancelled && process.isRunning
        lock.unlock()
        if shouldKill {
            terminate(process)
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            terminate(proc)
        }
    }

    private func terminate(_ process: Process) {
        ShellProcessRunner.terminateProcessGroup(process, fallbackDelay: 0.5)
    }
}

/// Drains bytes already buffered on a pipe without blocking once the EOF grace window elapses.
private func drainPipedBytesWithoutBlocking(_ handle: FileHandle) -> Data {
    var drained = Data()
    let fd = handle.fileDescriptor
    guard fd >= 0 else { return drained }
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 {
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }

    var chunkBuf = [UInt8](repeating: 0, count: 16384)
    var drainIterations = 0
    while drainIterations < 256 {
        let bytesRead = read(fd, &chunkBuf, chunkBuf.count)
        if bytesRead > 0 {
            drained.append(contentsOf: chunkBuf[0..<bytesRead])
            drainIterations += 1
        } else if bytesRead < 0 && errno == EINTR {
            continue
        } else {
            break
        }
    }
    return drained
}

private struct PipeLineBuffer {
    private var pending = Data()

    mutating func append(_ bytes: Data) -> [String] {
        guard !bytes.isEmpty else { return [] }
        var searchStart = pending.endIndex
        pending.append(bytes)
        var lineStart = pending.startIndex
        var lines: [String] = []

        while let newline = pending[searchStart...].firstIndex(of: 0x0A) {
            var lineEnd = newline
            if lineEnd > lineStart, pending[lineEnd - 1] == 0x0D {
                lineEnd -= 1
            }
            lines.append(String(decoding: pending[lineStart..<lineEnd], as: UTF8.self))
            lineStart = newline + 1
            searchStart = lineStart
        }

        pending.removeSubrange(pending.startIndex..<lineStart)
        return lines
    }

    mutating func finish() -> String? {
        guard !pending.isEmpty else { return nil }
        let line = String(decoding: pending, as: UTF8.self)
        pending.removeAll()
        return line
    }
}

private final class ProcessTerminationSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var terminated = false
    private var continuation: CheckedContinuation<Void, Never>?

    func signal() {
        lock.lock()
        guard !terminated else {
            lock.unlock()
            return
        }
        terminated = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if terminated {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}

/// Reads a pipe via GCD so a child (or grandchild) holding the fd open cannot block the caller.
private final class PipeAccumulator: @unchecked Sendable {
    private let handle: FileHandle
    private let onLine: (@Sendable (String) -> Void)?
    private let lock = NSLock()
    private var buffer = Data()
    private var lineBuffer = PipeLineBuffer()
    private let eofGroup = DispatchGroup()
    private var eofPending = false
    private var isFinished = false

    init(fileHandle: FileHandle, onLine: (@Sendable (String) -> Void)? = nil) {
        self.handle = fileHandle
        self.onLine = onLine
    }

    func start() {
        lock.lock()
        eofPending = true
        eofGroup.enter()
        lock.unlock()
        handle.readabilityHandler = { [weak self] fh in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard !self.isFinished else { return }
            let chunk = fh.availableData
            if chunk.isEmpty {
                self.isFinished = true
                fh.readabilityHandler = nil
                self.leaveEOFLocked()
                self.flushTrailingLineLocked()
            } else {
                self.consumeLocked(chunk)
            }
        }
    }

    /// Waits at most until `deadline` for EOF, then drains non-blockingly and closes.
    func finish(deadline: DispatchTime) {
        _ = eofGroup.wait(timeout: deadline)
        lock.lock()
        defer { lock.unlock() }
        if !isFinished {
            isFinished = true
            handle.readabilityHandler = nil
            leaveEOFLocked()
            let tail = drainPipedBytesWithoutBlocking(handle)
            if !tail.isEmpty {
                consumeLocked(tail)
            }
            flushTrailingLineLocked()
        } else {
            handle.readabilityHandler = nil
        }
        try? handle.close()
    }

    private func consumeLocked(_ bytes: Data) {
        buffer.append(bytes)
        guard let onLine else { return }
        for line in lineBuffer.append(bytes) {
            onLine(line)
        }
    }

    private func flushTrailingLineLocked() {
        guard let onLine, let line = lineBuffer.finish() else { return }
        onLine(line)
    }

    private func leaveEOFLocked() {
        guard eofPending else { return }
        eofPending = false
        eofGroup.leave()
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

/// Reference box so `ScriptJSONOutput` can contain itself via `effect`.
final class ScriptJSONEffect: Decodable {
    let value: ScriptJSONOutput
    init(from decoder: Decoder) throws {
        self.value = try ScriptJSONOutput(from: decoder)
    }
}

/// Shell stdout JSON protocol; all fields except `type` are optional.
struct ScriptJSONOutput: Decodable {
    let type: String
    let value: String?
    let message: String?
    let style: String?
    let missing: [String]?
    let reason: String?
    let effect: ScriptJSONEffect?
    let key: String?
    let modifiers: [String]?
    let name: String?
    let shortcutName: String?
    let input: String?
    let title: String?
    let body: String?
    let actions: [ScriptJSONEffect]?
    let identifier: String?
    let keepVisible: Bool?
    let html: String?
    let rtf: String?
    let path: String?
    let url: String?
    let data: String?
    let filename: String?
    let mimeType: String?
    let action: String?
    let presentation: String?
}

/// Returns nil when stdout is not JSON; an unknown `type` maps to `.success`.
public enum ShellResultMapper {
    public static func actionResult(from stdout: String, actionID: String) -> ActionResult? {
        guard let data = stdout.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ScriptJSONOutput.self, from: data) else {
            return nil
        }
        return map(decoded, actionID: actionID)
    }

    public static func detectFileResult(from stdout: String) -> ActionResult? {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else {
            return nil
        }
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.hasPrefix("file://") else {
            return nil
        }
        guard let url = parseExistingFileURL(from: trimmed) else {
            return nil
        }
        return .file(FileOutputPayload(url: url, filename: url.lastPathComponent, isTemporary: false))
    }

    public static func parseFileURL(from rawPath: String) -> URL? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed), url.isFileURL {
                return url
            }
            let stripped = String(trimmed.dropFirst("file://".count))
            let expanded = (stripped as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded)
    }

    public static func parseExistingFileURL(from rawPath: String) -> URL? {
        guard let url = parseFileURL(from: rawPath) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        return url
    }

    public static func writeTemporaryOutput(data: Data, filename: String?, mimeType: String?) -> URL? {
        let dir = Constants.outputsDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let resolvedFilename: String
        if let rawName = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            let sanitized = (rawName as NSString).lastPathComponent
            if sanitized.isEmpty || sanitized == "." || sanitized == ".." {
                let ext = extensionForMimeType(mimeType) ?? "bin"
                resolvedFilename = "output-\(UUID().uuidString).\(ext)"
            } else {
                resolvedFilename = sanitized
            }
        } else {
            let ext = extensionForMimeType(mimeType) ?? "bin"
            resolvedFilename = "output-\(UUID().uuidString).\(ext)"
        }
        let fileURL = dir.appendingPathComponent(resolvedFilename)
        guard Constants.isPathSafe(destinationURL: fileURL, baseDirectory: dir) else {
            return nil
        }
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    private static func extensionForMimeType(_ mime: String?) -> String? {
        guard let mime = mime?.lowercased() else { return nil }
        switch mime {
        case "image/png": return "png"
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/svg+xml": return "svg"
        case "application/pdf": return "pdf"
        case "application/json": return "json"
        case "text/plain": return "txt"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "video/mp4": return "mp4"
        case "application/zip": return "zip"
        case "text/markdown", "text/x-markdown": return "md"
        case "text/csv": return "csv"
        case "text/html": return "html"
        case "text/xml", "application/xml": return "xml"
        case "text/yaml", "application/yaml", "application/x-yaml": return "yaml"
        case "application/rtf", "text/rtf": return "rtf"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": return "docx"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": return "xlsx"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation": return "pptx"
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "video/quicktime": return "mov"
        case "video/webm": return "webm"
        default: return UTType(mimeType: mime)?.preferredFilenameExtension
        }
    }

    private static func resolveFileURL(from output: ScriptJSONOutput) -> URL? {
        if let base64String = output.data, let data = Data(base64Encoded: base64String) {
            return writeTemporaryOutput(data: data, filename: output.filename, mimeType: output.mimeType)
        }
        let rawPath = output.path ?? output.url ?? output.value
        guard let rawPath = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty else {
            return nil
        }
        return parseExistingFileURL(from: rawPath)
    }

    private static func mapFileOutput(_ output: ScriptJSONOutput) -> ActionResult {
        guard let targetURL = resolveFileURL(from: output) else {
            return .toast(StatusFeedback(message: String(localized: "File not found"), style: .error))
        }
        let isTemp = output.data != nil
        let payload = FileOutputPayload(
            url: targetURL,
            filename: output.filename ?? targetURL.lastPathComponent,
            mimeType: output.mimeType,
            isTemporary: isTemp
        )
        if let action = output.action?.lowercased() {
            switch action {
            case "copy", "copyfile":
                return .copyFile(targetURL)
            case "save", "savefile":
                return .saveFile(targetURL)
            default:
                return .file(payload)
            }
        }
        return .file(payload)
    }

    private static func mapModifiers(_ rawModifiers: [String]?) -> [KeyPressSpec.KeyModifier] {
        guard let rawModifiers else { return [] }
        return rawModifiers.compactMap { element in
            switch element.lowercased() {
            case "command", "cmd": return .command
            case "shift": return .shift
            case "option", "alt": return .option
            case "control", "ctrl": return .control
            default: return nil
            }
        }
    }

    private static func map(_ output: ScriptJSONOutput, actionID: String) -> ActionResult {
        switch output.type {
        case "text":
            guard let value = output.value else { return .success }
            guard let rawPresentation = output.presentation else { return .text(value) }
            return .presentedText(value, ResultPresentation(rawValue: rawPresentation) ?? .plain)
        case Constants.actionTypePaste:
            guard let value = output.value else { return .success }
            return .paste(value)
        case Constants.actionTypeCopy:
            guard let value = output.value else { return .success }
            return .copy(value)
        case Constants.actionTypePasteContent, "paste-content":
            let payload = RichPasteboardPayload(plainText: output.value, rtf: output.rtf, html: output.html)
            return .pasteContent(payload)
        case Constants.actionTypeCopyContent, "copy-content":
            let payload = RichPasteboardPayload(plainText: output.value, rtf: output.rtf, html: output.html)
            return .copyContent(payload)
        case "cut":
            return .cut(output.value ?? "")
        case Constants.actionTypeOpenURL, "url":
            guard let value = output.value, let url = URL(string: value) else { return .success }
            return .openURL(url)
        case Constants.actionTypeFile, "file":
            return mapFileOutput(output)
        case Constants.actionTypeCopyFile, "copyFile", "copy-file":
            if let targetURL = resolveFileURL(from: output) {
                return .copyFile(targetURL)
            }
            return .toast(StatusFeedback(message: String(localized: "File not found"), style: .error))
        case Constants.actionTypeSaveFile, "saveFile", "save-file":
            if let targetURL = resolveFileURL(from: output) {
                return .saveFile(targetURL)
            }
            return .toast(StatusFeedback(message: String(localized: "File not found"), style: .error))
        case "keyPress", "keypress":
            guard let key = output.key, !key.isEmpty else { return .success }
            let modifiers = mapModifiers(output.modifiers)
            return .keyPress(KeyPressSpec(key: key, modifiers: modifiers))
        case "runShortcut", "shortcut":
            guard let name = output.name ?? output.shortcutName, !name.isEmpty else { return .success }
            return .runShortcut(name: name, input: output.input ?? output.value)
        case "notify", "notification":
            let title = output.title ?? output.message ?? "OpenClip"
            let body = output.body ?? (output.title != nil ? output.message ?? "" : "")
            return .notify(title: title, body: body)
        case "shareService", "share":
            guard let identifier = output.identifier, !identifier.isEmpty else {
                return .failure(NSError(
                    domain: Constants.actionErrorDomain,
                    code: Int(Constants.actionErrorCode),
                    userInfo: [NSLocalizedDescriptionKey: "shareService requires a non-empty identifier"]
                ))
            }
            return .shareService(identifier: identifier, text: output.value ?? output.input ?? "")
        case "sequence":
            guard let actions = output.actions, !actions.isEmpty else { return .success }
            let mappedResults = actions.map { map($0.value, actionID: actionID) }
            return .sequence(mappedResults)
        case "fail", "failure", "error":
            let msg = output.message ?? output.reason ?? output.value ?? "Script reported failure"
            let err = NSError(
                domain: Constants.actionErrorDomain,
                code: Int(Constants.actionErrorCode),
                userInfo: [NSLocalizedDescriptionKey: msg]
            )
            return .failure(err)
        case "toast":
            let style: StatusFeedback.Style
            switch output.style?.lowercased() {
            case "success": style = .success
            case "error": style = .error
            default: style = .info
            }
            return .toast(StatusFeedback(message: output.message ?? "", style: style, keepVisible: output.keepVisible ?? false))
        case "configure":
            return .openConfiguration(ConfigurationRequest(
                actionID: actionID,
                reason: output.reason,
                missingOptionIDs: output.missing ?? []
            ))
        default:
            return .success
        }
    }
}

/// Shared subprocess executor for script actions and CLI AI providers.
public enum ShellProcessRunner {
    private static let normalDrainGrace: TimeInterval = 2.0
    private static let abortedDrainGrace: TimeInterval = 0.2

    public struct Invocation: Sendable {
        public var executableURL: URL
        public var arguments: [String]
        /// nil inherits the current process environment; an explicit dictionary replaces it.
        public var environment: [String: String]?
        /// Text written to the subprocess's stdin (then the pipe is closed). nil leaves stdin unseeded.
        public var stdinText: String?
        /// nil runs with no watchdog; the subprocess lives until it exits or is cancelled.
        public var timeout: TimeInterval?
        /// When false, `run(_:)` returns `Output` on non-zero exit instead of throwing.
        public var throwsOnNonZeroExit: Bool

        public init(
            executableURL: URL,
            arguments: [String],
            environment: [String: String]? = [:],
            stdinText: String? = nil,
            timeout: TimeInterval? = nil,
            throwsOnNonZeroExit: Bool = true
        ) {
            self.executableURL = executableURL
            self.arguments = arguments
            self.environment = environment
            self.stdinText = stdinText
            self.timeout = timeout
            self.throwsOnNonZeroExit = throwsOnNonZeroExit
        }
    }

    public struct Output: Sendable {
        public let stdout: String
        public let stderr: String
        public let terminationStatus: Int32
    }

    public struct CaptureResult: Sendable {
        public let stdout: String
        public let stderr: String
        public let terminationStatus: Int32
        public let timedOut: Bool
    }

    public static func terminateProcessGroup(_ process: Process, fallbackDelay: TimeInterval = 0.5) {
        let pid = process.processIdentifier
        guard pid > 0 else { return }

        // Snapshot descendants before terminate(): orphans reparent to launchd and are lost.
        let descendants = descendantSnapshots(of: pid)

        process.terminate()
        if getpgid(pid) == pid {
            kill(-pid, SIGTERM)
        }
        for snapshot in descendants {
            guard isProcessPresent(snapshot.pid),
                  processStartTime(pid: snapshot.pid) == snapshot.startTime else { continue }
            kill(snapshot.pid, SIGTERM)
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + fallbackDelay) {
            if process.isRunning, process.processIdentifier == pid {
                process.terminate()
                if getpgid(pid) == pid {
                    kill(-pid, SIGKILL)
                } else {
                    kill(pid, SIGKILL)
                }
            }
            for snapshot in descendants {
                guard isProcessPresent(snapshot.pid),
                      processStartTime(pid: snapshot.pid) == snapshot.startTime else { continue }
                kill(snapshot.pid, SIGKILL)
            }
        }
    }

    private struct ProcessStartTime: Equatable, Sendable {
        let sec: UInt64
        let usec: UInt64
    }

    private struct DescendantSnapshot: Sendable {
        let pid: pid_t
        let startTime: ProcessStartTime
    }

    private static func descendantSnapshots(of root: pid_t) -> [DescendantSnapshot] {
        descendantProcessIDs(of: root).compactMap { child in
            guard let startTime = processStartTime(pid: child) else { return nil }
            return DescendantSnapshot(pid: child, startTime: startTime)
        }
    }

    private static func descendantProcessIDs(of root: pid_t) -> [pid_t] {
        let selfPid = getpid()
        var ids: [pid_t] = []
        var queue: [pid_t] = [root]
        var seen: Set<pid_t> = [root]
        var index = 0
        while index < queue.count {
            let parent = queue[index]
            index += 1
            for child in childProcessIDs(of: parent) {
                guard child > 1, child != selfPid, !seen.contains(child) else { continue }
                seen.insert(child)
                ids.append(child)
                queue.append(child)
            }
        }
        return ids
    }

    /// Direct children only, keeping the walk inside our subtree. Buffer keeps slack since the count can grow.
    private static func childProcessIDs(of parent: pid_t) -> [pid_t] {
        var capacity = Int(proc_listchildpids(parent, nil, 0))
        if capacity <= 0 {
            capacity = 8
        }
        capacity += 16
        var pids = [pid_t](repeating: 0, count: capacity)
        let written = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listchildpids(
                parent,
                buffer.baseAddress,
                Int32(buffer.count * MemoryLayout<pid_t>.stride)
            )
        }
        guard written > 0 else { return [] }
        return pids.prefix(Int(written)).filter { $0 > 0 }
    }

    private static func processStartTime(pid: pid_t) -> ProcessStartTime? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard result == size else { return nil }
        return ProcessStartTime(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    private static func isProcessPresent(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Runs to completion or timeout without throwing. Launch failures return exit code 1 with stderr.
    public static func capture(_ invocation: Invocation) -> CaptureResult {
        let process = makeProcess(for: invocation)
        let stdOutPipe = Pipe()
        let stdErrPipe = Pipe()
        let stdInPipe = Pipe()
        process.standardOutput = stdOutPipe
        process.standardError = stdErrPipe
        process.standardInput = stdInPipe

        let outReader = PipeAccumulator(fileHandle: stdOutPipe.fileHandleForReading)
        let errReader = PipeAccumulator(fileHandle: stdErrPipe.fileHandleForReading)
        outReader.start()
        errReader.start()

        let exitedSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitedSemaphore.signal() }

        do {
            try process.run()
        } catch {
            finishPipes(stdout: outReader, stderr: errReader, grace: 0)
            try? stdInPipe.fileHandleForWriting.close()
            try? stdOutPipe.fileHandleForWriting.close()
            try? stdErrPipe.fileHandleForWriting.close()
            return CaptureResult(stdout: "", stderr: error.localizedDescription, terminationStatus: 1, timedOut: false)
        }

        let timeoutFlag = TimeoutFlag()
        let watchdog: DispatchSourceTimer?
        if let budget = invocation.timeout, invocation.stdinText != nil {
            watchdog = startWatchdog(timeout: max(0, budget), process: process, timeoutFlag: timeoutFlag)
        } else {
            watchdog = nil
        }
        defer { watchdog?.cancel() }

        writeAndCloseStdin(invocation.stdinText, to: stdInPipe.fileHandleForWriting)

        let waitResult: DispatchTimeoutResult
        if let budget = invocation.timeout {
            waitResult = exitedSemaphore.wait(timeout: .now() + max(0, budget))
        } else {
            exitedSemaphore.wait()
            waitResult = .success
        }

        let exited: Bool
        if waitResult == .timedOut {
            if !timeoutFlag.isTimedOut {
                timeoutFlag.markTimedOut()
                terminateProcessGroup(process, fallbackDelay: 0.5)
            }
            exited = false
        } else {
            exited = !timeoutFlag.isTimedOut
        }
        watchdog?.cancel()

        finishPipes(stdout: outReader, stderr: errReader, grace: exited ? normalDrainGrace : abortedDrainGrace)
        let stdout = String(data: outReader.data, encoding: .utf8) ?? ""
        let stderr = String(data: errReader.data, encoding: .utf8) ?? ""
        if !exited {
            return CaptureResult(stdout: stdout, stderr: stderr, terminationStatus: 1, timedOut: true)
        }
        return CaptureResult(stdout: stdout, stderr: stderr, terminationStatus: process.terminationStatus, timedOut: false)
    }

    /// Streams each stdout line while capturing stdout/stderr. Returns non-zero exit codes without throwing.
    public static func stream(
        _ invocation: Invocation,
        onStdoutLine: @escaping @Sendable (String) -> Void
    ) async throws -> Output {
        try await executeAsync(invocation, onStdoutLine: onStdoutLine)
    }

    /// Runs to completion or timeout. Throws on timeout and task cancellation, and on non-zero exit unless `throwsOnNonZeroExit` is false.
    public static func run(_ invocation: Invocation) async throws -> Output {
        let output = try await executeAsync(invocation, onStdoutLine: nil)
        if invocation.throwsOnNonZeroExit, output.terminationStatus != 0 {
            let errMsg = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Script exited with code \(output.terminationStatus)"
                : output.stderr
            throw NSError(
                domain: Constants.actionErrorDomain,
                code: Int(output.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: errMsg]
            )
        }
        return output
    }

    private static func makeProcess(for invocation: Invocation) -> Process {
        let process = Process()
        process.executableURL = invocation.executableURL
        process.arguments = invocation.arguments
        if let environment = invocation.environment {
            process.environment = environment
        }
        return process
    }

    private static func writeAndCloseStdin(_ text: String?, to handle: FileHandle) {
        if let textData = text?.data(using: .utf8) {
            try? handle.write(contentsOf: textData)
        }
        try? handle.close()
    }

    private static func startWatchdog(
        timeout: TimeInterval,
        process: Process,
        timeoutFlag: TimeoutFlag
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + timeout, leeway: .milliseconds(50))
        timer.setEventHandler { [weak process] in
            guard let process, process.isRunning else { return }
            timeoutFlag.markTimedOut()
            terminateProcessGroup(process, fallbackDelay: 0.5)
        }
        timer.resume()
        return timer
    }

    private static func finishPipes(
        stdout: PipeAccumulator,
        stderr: PipeAccumulator,
        grace: TimeInterval
    ) {
        let deadline = DispatchTime.now() + max(0, grace)
        stdout.finish(deadline: deadline)
        stderr.finish(deadline: deadline)
    }

    private static func executeAsync(
        _ invocation: Invocation,
        onStdoutLine: (@Sendable (String) -> Void)?
    ) async throws -> Output {
        try Task.checkCancellation()

        let processBox = ProcessBox()

        return try await withTaskCancellationHandler {
            try await Task.detached {
                if processBox.isCancelled {
                    throw CancellationError()
                }

                let process = makeProcess(for: invocation)

                let stdOutPipe = Pipe()
                process.standardOutput = stdOutPipe
                let stdErrPipe = Pipe()
                process.standardError = stdErrPipe
                let stdInPipe = Pipe()
                process.standardInput = stdInPipe

                let outReader = PipeAccumulator(fileHandle: stdOutPipe.fileHandleForReading, onLine: onStdoutLine)
                let errReader = PipeAccumulator(fileHandle: stdErrPipe.fileHandleForReading)
                let termination = ProcessTerminationSignal()
                process.terminationHandler = { _ in termination.signal() }
                outReader.start()
                errReader.start()

                var watchdog: DispatchSourceTimer?
                var didFinishPipes = false
                defer {
                    watchdog?.cancel()
                    if !didFinishPipes {
                        finishPipes(stdout: outReader, stderr: errReader, grace: 0)
                        try? stdInPipe.fileHandleForWriting.close()
                        try? stdOutPipe.fileHandleForWriting.close()
                        try? stdErrPipe.fileHandleForWriting.close()
                    }
                }

                try process.run()
                processBox.set(process)

                if processBox.isCancelled {
                    await termination.wait()
                    didFinishPipes = true
                    finishPipes(stdout: outReader, stderr: errReader, grace: abortedDrainGrace)
                    throw CancellationError()
                }

                // Armed before stdin write so a child that never reads stdin is still killed on budget.
                let timeoutFlag = TimeoutFlag()
                if let budget = invocation.timeout {
                    watchdog = startWatchdog(timeout: budget, process: process, timeoutFlag: timeoutFlag)
                }

                writeAndCloseStdin(invocation.stdinText, to: stdInPipe.fileHandleForWriting)

                await termination.wait()
                watchdog?.cancel()
                watchdog = nil

                let wasTimedOut = timeoutFlag.isTimedOut
                let grace = (processBox.isCancelled || wasTimedOut) ? abortedDrainGrace : normalDrainGrace
                didFinishPipes = true
                // Drain before reading buffers: terminationHandler can fire before readabilityHandler finishes.
                finishPipes(stdout: outReader, stderr: errReader, grace: grace)

                if processBox.isCancelled {
                    throw CancellationError()
                }

                if wasTimedOut, let budget = invocation.timeout {
                    throw NSError(
                        domain: Constants.actionErrorDomain,
                        code: Int(Constants.actionErrorCode) + 1,
                        userInfo: [NSLocalizedDescriptionKey: "Script timed out after \(Int(budget)) seconds"]
                    )
                }

                return Output(
                    stdout: onStdoutLine == nil
                        ? (String(data: outReader.data, encoding: .utf8) ?? "")
                        : String(decoding: outReader.data, as: UTF8.self),
                    stderr: String(data: errReader.data, encoding: .utf8) ?? "",
                    terminationStatus: process.terminationStatus
                )
            }.value
        } onCancel: {
            processBox.cancel()
        }
    }
}
