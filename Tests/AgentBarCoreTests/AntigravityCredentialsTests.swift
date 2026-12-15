import Foundation
import Testing
@testable import AgentBarCore

/// Token file shape copied from T3's 2026-11-30 file; values made up.
private func tokenJSON(access: String, expiry: String?) -> String {
    let expiryField = expiry.map { #","expiry":"\#($0)""# } ?? ""
    return #"{"token":{"access_token":"\#(access)","token_type":"Bearer","refresh_token":"fake-refresh"\#(expiryField),"#
        + #""expires_in":3599},"auth_method":"oauth","id_token_email":"someone@example.com"}"#
}

@Suite struct AntigravityCredentialsTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("agentbar-agy-\(UUID().uuidString)")

    private func writeToken(
        _ contents: String, in subdir: String, subpath: String = AntigravityCredentials.tokenSubpath
    ) throws {
        let file = root.appendingPathComponent(subdir).appendingPathComponent(subpath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    @Test func loadsTokenExpiryAndEmail() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "fake-access-1", expiry: "2026-11-30T18:12:28.778688+07:00"), in: "a1b2")
        let creds = try AntigravityCredentials.load(providerRoot: root)
        #expect(creds.accessToken == "fake-access-1")
        // 11:12:28.778688Z; the formatter keeps milliseconds.
        let expiry = try #require(creds.expiresAt)
        #expect(abs(expiry.timeIntervalSince1970 - 1_796_037_148.778) < 0.001)
    }

    @Test func parsesGoExpiryWithTrimmedOrNoFraction() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "trimmed", expiry: "2026-11-30T18:12:28.5+07:00"), in: "a")
        #expect(try AntigravityCredentials.load(providerRoot: root).expiresAt == Date(timeIntervalSince1970: 1_796_037_148.5))
        try writeToken(tokenJSON(access: "whole", expiry: "2026-11-30T18:12:28+07:00"), in: "a")
        #expect(try AntigravityCredentials.load(providerRoot: root).expiresAt == Date(timeIntervalSince1970: 1_796_037_148))
    }

    @Test func latestExpiryWinsAcrossProviderDirs() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "no-expiry", expiry: nil), in: "a-first")
        try writeToken(tokenJSON(access: "fresh", expiry: "2026-11-30T18:12:28.778688+07:00"), in: "b-fresh")
        try writeToken(tokenJSON(access: "older", expiry: "2026-11-30T13:40:01.25+07:00"), in: "c-older")
        try writeToken(tokenJSON(access: "bad-expiry", expiry: "tomorrow"), in: "d-bad")
        #expect(try AntigravityCredentials.load(providerRoot: root).accessToken == "fresh")
    }

    @Test func fresherUsageHomeTokenOutranksStaleACPToken() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "stale-acp", expiry: "2026-12-15T13:46:16.734721+07:00"), in: "a1b2")
        try writeToken(
            tokenJSON(access: "fresh-usage", expiry: "2026-12-15T21:27:19.384909+07:00"),
            in: "a1b2", subpath: AntigravityCredentials.usageHomeTokenSubpath)
        let creds = try AntigravityCredentials.load(providerRoot: root)
        #expect(creds.accessToken == "fresh-usage")
    }

    @Test func usageHomeTokenAloneCountsAsSignedIn() throws {
        defer { cleanUp() }
        try writeToken(
            tokenJSON(access: "usage-only", expiry: "2026-12-15T21:27:19.384909+07:00"),
            in: "a1b2", subpath: AntigravityCredentials.usageHomeTokenSubpath)
        #expect(!AntigravityCredentials.isSignedOut(providerRoot: root))
        #expect(try AntigravityCredentials.load(providerRoot: root).accessToken == "usage-only")
    }

    @Test func undatedTokenStillLoadsAndNeverExpires() throws {
        defer { cleanUp() }
        try writeToken(tokenJSON(access: "undated", expiry: nil), in: "a")
        let creds = try AntigravityCredentials.load(providerRoot: root)
        #expect(creds.expiresAt == nil)
        #expect(!creds.isExpired(now: .distantFuture))
    }

    @Test func noTokenFileIsSignedOut() throws {
        defer { cleanUp() }
        // Missing root, then a provider dir with no token file in it.
        #expect(throws: FetchError.signedOut) { try AntigravityCredentials.load(providerRoot: root) }
        #expect(AntigravityCredentials.isSignedOut(providerRoot: root))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("a1b2/antigravity-acp"), withIntermediateDirectories: true)
        #expect(throws: FetchError.signedOut) { try AntigravityCredentials.load(providerRoot: root) }
        #expect(AntigravityCredentials.isSignedOut(providerRoot: root))
    }

    @Test func unreadableTokenFilesAskToSignInAgain() throws {
        defer { cleanUp() }
        try writeToken("not json", in: "a")
        try writeToken(#"{"token":{"access_token":""},"id_token_email":"someone@example.com"}"#, in: "b")
        try writeToken(#"{"auth_method":"oauth"}"#, in: "c")
        let message = "Antigravity login unreadable — sign in to Antigravity in T3 again"
        #expect(throws: FetchError.credentialsMissing(message)) { try AntigravityCredentials.load(providerRoot: root) }
        // A broken login must reach the first refresh as an error row, not hide it.
        #expect(!AntigravityCredentials.isSignedOut(providerRoot: root))
    }

    @Test func oneReadableFileOutranksBrokenOnes() throws {
        defer { cleanUp() }
        try writeToken("not json", in: "a")
        try writeToken(tokenJSON(access: "good", expiry: "2026-11-30T18:12:28+07:00"), in: "b")
        #expect(try AntigravityCredentials.load(providerRoot: root).accessToken == "good")
    }

    @Test func expiryComparesToNow() {
        let expiry = Date(timeIntervalSince1970: 1000)
        let creds = AntigravityCredentials(accessToken: "t", expiresAt: expiry)
        #expect(creds.isExpired(now: expiry))
        #expect(!creds.isExpired(now: expiry.addingTimeInterval(-1)))
    }
}
