import Foundation
import Testing
@testable import AgentBarCore

/// Token file shape copied from T3's 2026-11-30 file; values made up.
private func tokenJSON(access: String, expiry: String?, email: String? = "someone@example.com") -> String {
    let expiryField = expiry.map { #","expiry":"\#($0)""# } ?? ""
    let emailField = email.map { #","id_token_email":"\#($0)""# } ?? ""
    return #"{"token":{"access_token":"\#(access)","token_type":"Bearer","refresh_token":"fake-refresh"\#(expiryField),"#
        + #""expires_in":3599},"auth_method":"oauth"\#(emailField)}"#
}

@Suite struct AntigravityCredentialsTests {
    let profile = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-agy-\(UUID().uuidString)")

    private func writeToken(
        _ contents: String, subpath: String = AntigravityCredentials.tokenSubpath
    ) throws {
        let file = profile.appendingPathComponent(subpath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: profile) }

    @Test func loadsTokenExpiryAndEmail() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "fake-access-1", expiry: "2026-11-30T18:12:28.778688+07:00", email: "a@example.com"))
        let creds = try AntigravityCredentials.load(profileDir: profile)
        #expect(creds.accessToken == "fake-access-1")
        #expect(creds.email == "a@example.com")
        // 11:12:28.778688Z; the formatter keeps milliseconds.
        let expiry = try #require(creds.expiresAt)
        #expect(abs(expiry.timeIntervalSince1970 - 1_796_037_148.778) < 0.001)
    }

    @Test func parsesGoExpiryWithTrimmedOrNoFraction() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "trimmed", expiry: "2026-11-30T18:12:28.5+07:00"))
        #expect(try AntigravityCredentials.load(profileDir: profile).expiresAt == Date(timeIntervalSince1970: 1_796_037_148.5))
        try writeToken(tokenJSON(access: "whole", expiry: "2026-11-30T18:12:28+07:00"))
        #expect(try AntigravityCredentials.load(profileDir: profile).expiresAt == Date(timeIntervalSince1970: 1_796_037_148))
    }

    @Test func fresherUsageHomeTokenOutranksStaleACPToken() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "stale-acp", expiry: "2026-12-15T13:46:16.734721+07:00"))
        try writeToken(
            tokenJSON(access: "fresh-usage", expiry: "2026-12-15T21:27:19.384909+07:00"),
            subpath: AntigravityCredentials.usageHomeTokenSubpath)
        let creds = try AntigravityCredentials.load(profileDir: profile)
        #expect(creds.accessToken == "fresh-usage")
    }

    @Test func fresherACPTokenOutranksUndatedOrOlderUsageHome() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "fresh-acp", expiry: "2026-12-15T21:27:19.384909+07:00"))
        try writeToken(
            tokenJSON(access: "no-expiry-usage", expiry: nil),
            subpath: AntigravityCredentials.usageHomeTokenSubpath)
        #expect(try AntigravityCredentials.load(profileDir: profile).accessToken == "fresh-acp")
    }

    @Test func usageHomeTokenAloneCountsAsSignedIn() throws {
        defer { cleanUp() }
        try writeToken(
            tokenJSON(access: "usage-only", expiry: "2026-12-15T21:27:19.384909+07:00"),
            subpath: AntigravityCredentials.usageHomeTokenSubpath)
        #expect(!AntigravityCredentials.isSignedOut(profileDir: profile))
        #expect(try AntigravityCredentials.load(profileDir: profile).accessToken == "usage-only")
    }

    @Test func directCLITokenFileLoadsForManualProfile() throws {
        defer { cleanUp() }
        try writeToken(
            tokenJSON(access: "cli-token", expiry: "2026-12-15T21:27:19.384909+07:00", email: "cli@example.com"),
            subpath: AntigravityCredentials.cliTokenSubpath)
        let creds = try AntigravityCredentials.load(profileDir: profile)
        #expect(creds.accessToken == "cli-token")
        #expect(creds.sourceURL == profile.appendingPathComponent(AntigravityCredentials.cliTokenSubpath))
        #expect(AntigravityCredentials.email(in: profile) == "cli@example.com")
    }

    @Test func unifiedTokenFileLoadsAndOutranksOlderStandardToken() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "old-std", expiry: "2026-12-15T10:00:00+07:00"))
        try writeToken(
            tokenJSON(access: "fresh-unified", expiry: "2026-12-15T21:27:19+07:00"),
            subpath: AntigravityCredentials.unifiedTokenSubpath)
        let creds = try AntigravityCredentials.load(profileDir: profile)
        #expect(creds.accessToken == "fresh-unified")
        #expect(creds.sourceURL == profile.appendingPathComponent(AntigravityCredentials.unifiedTokenSubpath))
    }

    @Test func undatedTokenStillLoadsAndNeverExpires() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "undated", expiry: nil))
        let creds = try AntigravityCredentials.load(profileDir: profile)
        #expect(creds.expiresAt == nil)
        #expect(!creds.isExpired(now: .distantFuture))
    }

    @Test func noTokenFileIsSignedOut() throws {
        defer { cleanUp() }
        // Missing dir, then a profile dir with no token file in it.
        #expect(throws: FetchError.signedOut) { try AntigravityCredentials.load(profileDir: profile) }
        #expect(AntigravityCredentials.isSignedOut(profileDir: profile))
        try FileManager.default.createDirectory(
            at: profile.appendingPathComponent("antigravity-acp"), withIntermediateDirectories: true)
        #expect(throws: FetchError.signedOut) { try AntigravityCredentials.load(profileDir: profile) }
        #expect(AntigravityCredentials.isSignedOut(profileDir: profile))
    }

    @Test func unreadableTokenFilesAskToSignInAgain() throws {
        defer { cleanUp() }
        try writeToken("not json")
        try writeToken(
            #"{"token":{"access_token":""},"id_token_email":"someone@example.com"}"#,
            subpath: AntigravityCredentials.usageHomeTokenSubpath)
        let message = "Antigravity login unreadable — sign in to Antigravity in T3 again"
        #expect(throws: FetchError.credentialsMissing(message)) { try AntigravityCredentials.load(profileDir: profile) }
        // A broken login must reach the first refresh as an error row, not hide it.
        #expect(!AntigravityCredentials.isSignedOut(profileDir: profile))
    }

    @Test func oneReadableFileOutranksBrokenOnes() throws {
        defer { cleanUp() }
        try writeToken("not json")
        try writeToken(
            tokenJSON(access: "good", expiry: "2026-11-30T18:12:28+07:00"),
            subpath: AntigravityCredentials.usageHomeTokenSubpath)
        #expect(try AntigravityCredentials.load(profileDir: profile).accessToken == "good")
    }

    @Test func expiryComparesToNow() {
        let expiry = Date(timeIntervalSince1970: 1000)
        let creds = AntigravityCredentials(accessToken: "t", expiresAt: expiry)
        #expect(creds.isExpired(now: expiry))
        #expect(!creds.isExpired(now: expiry.addingTimeInterval(-1)))
    }
}
