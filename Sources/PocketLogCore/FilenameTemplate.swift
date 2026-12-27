import Foundation

/// Token catalog and post-export renaming engine with collision handling and source-overwrite protection.
public enum FilenameTemplate {
    public static let defaultTemplate = "{orig}_{profile}.{ext}"
    private static let seqRegex = try? NSRegularExpression(pattern: "\\{seq(?::0(\\d+))?\\}")
    private static let forbiddenChars = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")

    public struct TokenInfo: Identifiable, Sendable {
        public let token: String
        public let description: String
        public let example: String
        public var id: String { token }
    }

    public static let supportedTokens: [TokenInfo] = [
        TokenInfo(token: "{orig}", description: "Source filename without extension", example: "CLIP_0042"),
        TokenInfo(token: "{profile}", description: "Profile tag (DLOG2 or DLOG)", example: "DLOG2"),
        TokenInfo(token: "{profile_label}", description: "Display profile label", example: "D-Log2"),
        TokenInfo(token: "{lut}", description: "LUT filename without .cube", example: "dlog2_to_rec709"),
        TokenInfo(token: "{codec}", description: "Output codec token", example: "prores422hq"),
        TokenInfo(token: "{date}", description: "Recording date (ISO 8601)", example: "2026-12-22"),
        TokenInfo(token: "{datetime}", description: "Recording date and time", example: "2026-12-22_17-30-00"),
        TokenInfo(token: "{seq:03}", description: "Zero-padded batch sequence", example: "001"),
        TokenInfo(token: "{res}", description: "Source resolution", example: "3840x2160"),
        TokenInfo(token: "{fps}", description: "Source frame rate", example: "59.94fps"),
        TokenInfo(token: "{ext}", description: "Output file extension", example: "mov")
    ]

    public struct RenderContext: Sendable {
        public let originalBaseName: String
        public let profile: LogProfile
        public let lutBaseName: String
        public let codec: OutputCodec
        public let recordingDate: Date
        public let sequenceNumber: Int
        public let resolutionToken: String
        public let fpsToken: String

        public init(
            originalBaseName: String,
            profile: LogProfile,
            lutBaseName: String,
            codec: OutputCodec,
            recordingDate: Date,
            sequenceNumber: Int,
            resolutionToken: String,
            fpsToken: String
        ) {
            self.originalBaseName = originalBaseName
            self.profile = profile
            self.lutBaseName = lutBaseName
            self.codec = codec
            self.recordingDate = recordingDate
            self.sequenceNumber = sequenceNumber
            self.resolutionToken = resolutionToken
            self.fpsToken = fpsToken
        }
    }

    /// Renders a safe single-component filename from the user's template.
    public static func render(template: String, context: RenderContext) -> String {
        let activeTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultTemplate
            : template.trimmingCharacters(in: .whitespacesAndNewlines)

        var output = activeTemplate
        output = output.replacingOccurrences(of: "{orig}", with: sanitizeComponent(context.originalBaseName))
        output = output.replacingOccurrences(of: "{profile}", with: context.profile.tokenValue)
        output = output.replacingOccurrences(of: "{profile_label}", with: context.profile.compactLabel)
        output = output.replacingOccurrences(of: "{lut}", with: sanitizeComponent(context.lutBaseName.isEmpty ? "nolut" : context.lutBaseName))
        output = output.replacingOccurrences(of: "{codec}", with: context.codec.tokenValue)
        output = output.replacingOccurrences(of: "{date}", with: CopyFormatting.iso8601Date(context.recordingDate))
        output = output.replacingOccurrences(of: "{datetime}", with: CopyFormatting.iso8601DateTimeFileToken(context.recordingDate))
        output = output.replacingOccurrences(of: "{res}", with: context.resolutionToken)
        output = output.replacingOccurrences(of: "{fps}", with: context.fpsToken)
        output = output.replacingOccurrences(of: "{ext}", with: context.codec.fileExtension)

        // Replace {seq} or {seq:0N} using cached regex
        if output.contains("{seq"), let regex = seqRegex {
            let nsRange = NSRange(output.startIndex..<output.endIndex, in: output)
            let matches = regex.matches(in: output, range: nsRange).reversed()
            for match in matches {
                var width = 3
                if match.numberOfRanges > 1,
                   let widthRange = Range(match.range(at: 1), in: output),
                   let parsed = Int(output[widthRange]), (1...8).contains(parsed) {
                    width = parsed
                }
                let formatted = String(format: "%0\(width)d", max(1, context.sequenceNumber))
                if let wholeRange = Range(match.range, in: output) {
                    output.replaceSubrange(wholeRange, with: formatted)
                }
            }
        }

        // Prevent path traversal or illegal filename characters
        output = sanitizeComponent(output)

        // Ensure extension is present if user omitted {ext}
        if !output.lowercased().hasSuffix(".\(context.codec.fileExtension.lowercased())") {
            let expectedExt = context.codec.fileExtension
            if (output as NSString).pathExtension.isEmpty {
                output += ".\(expectedExt)"
            }
        }

        return output
    }

    public enum CollisionResolution: Sendable, Equatable {
        case writeTo(URL)
        case skip(reason: String)
    }

    /// Resolves output URL collisions and enforces the strict non-overwrite rule for source files.
    public static func resolveDestination(
        directory: URL,
        fileName: String,
        sourceURL: URL,
        policy: CollisionPolicy,
        reservedPaths: Set<String> = [],
        now: Date = Date()
    ) -> CollisionResolution {
        let fm = FileManager.default
        let canonicalSource = sourceURL.resolvingSymlinksInPath().standardizedFileURL.path
        var candidate = directory.appendingPathComponent(fileName)

        func isOccupied(_ url: URL) -> Bool {
            let normalized = url.resolvingSymlinksInPath().standardizedFileURL.path
            return normalized == canonicalSource
                || fm.fileExists(atPath: url.path)
                || reservedPaths.contains(normalized)
        }

        if !isOccupied(candidate) {
            return .writeTo(candidate)
        }

        let isSourceCollision = candidate.resolvingSymlinksInPath().standardizedFileURL.path == canonicalSource
        if isSourceCollision && policy == .skip {
            return .skip(reason: "Destination matches the source file; skipped to protect your original clip.")
        }

        let ext = candidate.pathExtension
        let stem = candidate.deletingPathExtension().lastPathComponent

        switch policy {
        case .skip:
            return .skip(reason: "A file named \"\(fileName)\" already exists at the destination.")

        case .appendTimestamp:
            let stamp = CopyFormatting.iso8601DateTimeFileToken(now)
            var attempt = 0
            while attempt < 999 {
                let suffix = attempt == 0 ? "_\(stamp)" : "_\(stamp)_\(attempt)"
                let name = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
                candidate = directory.appendingPathComponent(name)
                if !isOccupied(candidate) {
                    return .writeTo(candidate)
                }
                attempt += 1
            }
            return .skip(reason: "Couldn't generate a unique timestamped filename for \"\(fileName)\".")

        case .appendNumber:
            var index = 1
            while index < 10_000 {
                let name = ext.isEmpty ? "\(stem)_\(index)" : "\(stem)_\(index).\(ext)"
                candidate = directory.appendingPathComponent(name)
                if !isOccupied(candidate) {
                    return .writeTo(candidate)
                }
                index += 1
            }
            return .skip(reason: "Couldn't generate a unique numbered filename for \"\(fileName)\".")
        }
    }

    /// Validates whether a template contains obvious issues.
    public static func validate(template: String) -> String? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Enter a filename template (for example, {orig}_{profile}.{ext})."
        }
        if trimmed.contains("/") || trimmed.contains("\\") {
            return "Keep folder separators out of filename templates."
        }
        if !trimmed.contains("{orig}") && !trimmed.contains("{seq") {
            return "Include {orig} or {seq:03} so batch outputs don't collide."
        }
        return nil
    }

    private static func sanitizeComponent(_ raw: String) -> String {
        let strippedControl = String(raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
        var cleaned = strippedControl
            .components(separatedBy: forbiddenChars)
            .joined(separator: "_")
            .replacingOccurrences(of: "..", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "clip" : cleaned
    }
}
