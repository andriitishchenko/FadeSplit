import XCTest

final class AppUpdateTests: XCTestCase {
    private func answer(tag: String = "v1.2.0", name: String = "FadeSplit-1.2.0.pkg",
                        digest: String? = "sha256:AB12", scheme: String = "https") throws -> Data {
        let other: [String: Any] = ["name": "notes.txt", "digest": NSNull(), "browser_download_url": "https://example.com/n"]
        let asset: [String: Any] = ["name": name, "digest": digest as Any? ?? NSNull(),
                                    "browser_download_url": "\(scheme)://example.com/\(name)"]
        return try JSONSerialization.data(withJSONObject: ["tag_name": tag, "assets": [other, asset]])
    }

    func testReadsTheRelease() throws {
        let release = try AppRelease(github: answer())
        XCTAssertEqual(release.version, "1.2.0")
        XCTAssertEqual(release.installer.absoluteString, "https://example.com/FadeSplit-1.2.0.pkg")
        XCTAssertEqual(release.sha256, "ab12")
        XCTAssertThrowsError(try AppRelease(github: answer(digest: nil)))
        XCTAssertThrowsError(try AppRelease(github: answer(name: "Other.pkg")))
        XCTAssertThrowsError(try AppRelease(github: answer(scheme: "http")))
        XCTAssertThrowsError(try AppRelease(github: answer(tag: "v../x", name: "FadeSplit-../x.pkg")))
        XCTAssertThrowsError(try AppRelease(github: Data("{}".utf8)))
    }

    func testComparesVersionsAsNumbers() throws {
        let release = try AppRelease(github: answer(tag: "v1.10.0", name: "FadeSplit-1.10.0.pkg"))
        for old in ["1.9.9", "1.2", "1.0"] { XCTAssertTrue(release.isNewer(than: old), old) }
        for other in ["1.10.0", "1.10", "1.10.1", "2.0", "", "x"] { XCTAssertFalse(release.isNewer(than: other), other) }
    }

    func testAcceptsOnlyTheSignatureOfTheSameTeam() {
        let trusted = "signed by a developer certificate issued by Apple for distribution"
        func report(_ status: String, _ signer: String = "Developer ID Installer: Some One (TEAM123456)") -> String {
            "Package \"a.pkg\":\n   Status: \(status)\n   Certificate Chain:\n    1. \(signer)\n       Expires: 2030-01-01\n"
        }
        XCTAssertTrue(AppRelease.isSigned(report(trusted), by: "TEAM123456"))
        XCTAssertFalse(AppRelease.isSigned(report(trusted), by: "OTHER12345"))
        XCTAssertFalse(AppRelease.isSigned(report(trusted), by: ""))
        XCTAssertFalse(AppRelease.isSigned(report("signed by untrusted certificate"), by: "TEAM123456"))
        XCTAssertFalse(AppRelease.isSigned(report(trusted, "Apple Development: Some One (TEAM123456)"), by: "TEAM123456"))
    }

    func testRefusesADamagedOrUnsignedFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pkg")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        XCTAssertThrowsError(try AppRelease(github: answer()).check(file, team: "TEAM123456")) {
            XCTAssertTrue($0.localizedDescription.contains("checksum"))
        }
        let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertThrowsError(try AppRelease(github: answer(digest: digest)).check(file, team: "TEAM123456")) {
            XCTAssertTrue($0.localizedDescription.contains("not signed"))
        }
    }
}
