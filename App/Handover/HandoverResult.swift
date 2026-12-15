import Darwin
import Foundation

/// The App's answer to the launcher (contract section 5, point 4), written to
/// `<launcher data>/handover/result.json`.
struct HandoverResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        /// Step 1 is finished: the launcher may move itself to the Trash.
        case done
        /// Step 1 failed; `error` says why.
        case failed
        /// The player closed the App before signing in.
        case cancelled
    }

    /// The stable error codes the App answers with (contract section 7).
    enum ErrorCode: String, Codable, Sendable {
        case exportInvalid = "export_invalid"
        case signInFailed = "sign_in_failed"
        /// The App could not write its own data for the step (its copy of the export), such as on a
        /// full disk.
        case saveFailed = "save_failed"
    }

    struct Failure: Codable, Equatable, Sendable {
        var code: ErrorCode
        var message: String
    }

    var format = 1
    var step = AzuraExport.appStep
    var status: Status
    var appVersion: String
    var signedIn: Bool
    var skippedSettings: [String]
    var error: Failure?

    static func done(appVersion: String, signedIn: Bool, skippedSettings: [String]) -> HandoverResult {
        HandoverResult(status: .done, appVersion: appVersion, signedIn: signedIn, skippedSettings: skippedSettings)
    }

    static func failed(_ code: ErrorCode, _ message: String, appVersion: String, skippedSettings: [String] = []) -> HandoverResult {
        HandoverResult(status: .failed, appVersion: appVersion, signedIn: false, skippedSettings: skippedSettings,
                       error: Failure(code: code, message: message))
    }

    static func cancelled(appVersion: String, skippedSettings: [String]) -> HandoverResult {
        HandoverResult(status: .cancelled, appVersion: appVersion, signedIn: false, skippedSettings: skippedSettings)
    }

    private enum CodingKeys: String, CodingKey {
        case format, step, status, appVersion = "app_version", signedIn = "signed_in"
        case skippedSettings = "skipped_settings", error
    }

    init(status: Status, appVersion: String, signedIn: Bool, skippedSettings: [String], error: Failure? = nil) {
        self.status = status
        self.appVersion = appVersion
        self.signedIn = signedIn
        self.skippedSettings = skippedSettings
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(Int.self, forKey: .format)
        step = try container.decode(String.self, forKey: .step)
        status = try container.decode(Status.self, forKey: .status)
        appVersion = try container.decode(String.self, forKey: .appVersion)
        signedIn = try container.decode(Bool.self, forKey: .signedIn)
        skippedSettings = try container.decodeIfPresent([String].self, forKey: .skippedSettings) ?? []
        error = try container.decodeIfPresent(Failure.self, forKey: .error)
    }

    /// Writes every key, `error` as `null` when there is none, as the contract shows it.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encode(step, forKey: .step)
        try container.encode(status, forKey: .status)
        try container.encode(appVersion, forKey: .appVersion)
        try container.encode(signedIn, forKey: .signedIn)
        try container.encode(skippedSettings, forKey: .skippedSettings)
        if let error {
            try container.encode(error, forKey: .error)
        } else {
            try container.encodeNil(forKey: .error)
        }
    }

    /// The file's bytes: sorted keys, so the same result always reads the same.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Writes a file atomically: the bytes go to a temporary file beside it, which is then renamed over
/// the target. A reader (the launcher, polling) sees the old file or the new one, never half of one.
enum AtomicFile {
    struct WriteError: Error, CustomStringConvertible {
        let description: String
    }

    /// Writes `data` to `url` with `mode`. The folder must exist: the hand-over never creates folders
    /// in the launcher's data.
    static func write(_ data: Data, to url: URL, mode: mode_t = 0o600) throws(WriteError) {
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard descriptor >= 0 else {
            throw WriteError(description: "Could not create \(temporary.path): \(String(cString: strerror(errno)))")
        }
        var failure: String?
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    failure = String(cString: strerror(errno))
                    return
                }
                offset += written
            }
        }
        if failure == nil, fsync(descriptor) != 0 { failure = String(cString: strerror(errno)) }
        close(descriptor)
        if failure == nil, rename(temporary.path, url.path) != 0 { failure = String(cString: strerror(errno)) }
        if let failure {
            unlink(temporary.path)
            throw WriteError(description: "Could not write \(url.path): \(failure)")
        }
    }
}
