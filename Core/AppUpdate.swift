import CryptoKit
import Foundation

/// A release of the app on GitHub, and whether its installer may be opened.
struct AppRelease: Equatable, Sendable {
    static let latest = URL(string: "https://api.github.com/repos/andriitishchenko/FadeSplit/releases/latest")!

    let version: String
    let installer: URL
    /// Of the installer, in hex.
    let sha256: String

    /// From GitHub's answer about one release.
    init(github data: Data) throws {
        struct Answer: Decodable {
            struct Asset: Decodable {
                let name: String
                let digest: String?
                let browser_download_url: URL
            }
            let tag_name: String
            let assets: [Asset]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw SplitError("GitHub’s answer about the latest release could not be read.")
        }
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        // It becomes a file name.
        guard Self.numbers(version) != nil else { throw SplitError("The latest release has no version number.") }
        // Named by scripts/package.sh.
        guard let asset = answer.assets.first(where: { $0.name == "FadeSplit-\(version).pkg" }),
              asset.browser_download_url.scheme == "https",
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw SplitError("Release \(version) has no installer with a checksum.")
        }
        self.version = version
        installer = asset.browser_download_url
        sha256 = digest.dropFirst("sha256:".count).lowercased()
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { part in
            part.allSatisfy { ("0"..."9").contains($0) } ? Int(part) : nil
        }
        return parts.contains(nil) ? nil : parts.compactMap { $0 }
    }

    func isNewer(than installed: String) -> Bool {
        guard var new = Self.numbers(version), var old = Self.numbers(installed) else { return false }
        while new.count < old.count { new.append(0) }
        while old.count < new.count { old.append(0) }
        return old.lexicographicallyPrecedes(new)
    }

    /// Throws unless the file is the one GitHub names, signed for distribution by `team`.
    func check(_ file: URL, team: String) throws {
        let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else {
            throw SplitError("The downloaded installer is damaged: its checksum is not the one of the release.")
        }
        guard Self.isSigned(try Self.signature(of: file), by: team) else {
            throw SplitError("The downloaded installer is not signed by the developer of this app. It was not opened.")
        }
    }

    private static func signature(of file: URL) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/sbin/pkgutil")
        process.arguments = ["--check-signature", file.path(percentEncoded: false)]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let report = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus == 0 ? report : ""
    }

    /// Reads what `pkgutil --check-signature` says.
    static func isSigned(_ report: String, by team: String) -> Bool {
        let lines = report.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !team.isEmpty, let signer = lines.first(where: { $0.hasPrefix("1. ") }) else { return false }
        return lines.contains("Status: signed by a developer certificate issued by Apple for distribution")
            && signer.hasPrefix("1. Developer ID Installer: ") && signer.hasSuffix(" (\(team))")
    }
}
