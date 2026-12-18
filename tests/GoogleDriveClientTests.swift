import XCTest
@testable import GlassMPV

final class GoogleDriveClientTests: XCTestCase {
    func testGoogleDriveOAuthHelpersCredentialsAndParsing() throws {
        // 1. iOS Client ID -> reversed redirect URI
        let redirect = try XCTUnwrap(GoogleDriveClient.redirectURI(forClientID: "123456-abcDEF.apps.googleusercontent.com"))
        XCTAssertEqual(redirect.callbackScheme, "com.googleusercontent.apps.123456-abcDEF")
        XCTAssertEqual(redirect.uri, "com.googleusercontent.apps.123456-abcDEF:/oauth2redirect/google")
        XCTAssertNil(GoogleDriveClient.redirectURI(forClientID: "invalid-client-id"))

        // 2. PKCE + Authorization URL + Callback parsing
        let pkce = GoogleDriveClient.generatePKCEPair()
        XCTAssertFalse(pkce.verifier.isEmpty)
        XCTAssertFalse(pkce.challenge.isEmpty)
        XCTAssertNotEqual(pkce.verifier, pkce.challenge)
        let authURL = try XCTUnwrap(GoogleDriveClient.buildAuthorizationURL(
            clientID: "123456-abcDEF.apps.googleusercontent.com",
            redirectURI: redirect.uri,
            codeChallenge: pkce.challenge,
            state: "state_xyz"
        ))
        let authStr = authURL.absoluteString
        XCTAssertTrue(authStr.contains("code_challenge_method=S256"))
        XCTAssertTrue(authStr.contains("access_type=offline"))
        XCTAssertTrue(authStr.contains("select_account"))
        XCTAssertTrue(authStr.contains("drive.readonly"))

        let callbackOK = try XCTUnwrap(URL(string: "\(redirect.uri)?code=4%2Fauth_code_123&state=state_xyz"))
        XCTAssertEqual(try GoogleDriveClient.parseOAuthCallbackURL(callbackOK, expectedState: "state_xyz"), "4/auth_code_123")
        let callbackBadState = try XCTUnwrap(URL(string: "\(redirect.uri)?code=abc&state=wrong"))
        XCTAssertThrowsError(try GoogleDriveClient.parseOAuthCallbackURL(callbackBadState, expectedState: "state_xyz"))

        // 3. Credentials JSON round-trip & raw Bearer token fallback
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let creds = GoogleDriveCredentials(
            accessToken: "ya29.test_access",
            refreshToken: "1//test_refresh",
            clientID: "123456-abcDEF.apps.googleusercontent.com",
            clientSecret: "",
            expiresAt: now.addingTimeInterval(3600)
        )
        XCTAssertTrue(creds.canRefresh)
        XCTAssertFalse(creds.needsRefresh(now: now))
        XCTAssertTrue(creds.needsRefresh(now: now.addingTimeInterval(3550)))

        let encoded = GoogleDriveClient.encodeCredentials(creds)
        let decoded = try XCTUnwrap(GoogleDriveClient.decodeCredentials(from: encoded))
        XCTAssertEqual(decoded.accessToken, "ya29.test_access")
        XCTAssertEqual(decoded.refreshToken, "1//test_refresh")
        XCTAssertEqual(decoded.clientID, "123456-abcDEF.apps.googleusercontent.com")

        let rawFallback = try XCTUnwrap(GoogleDriveClient.decodeCredentials(from: "Bearer ya29.raw_token"))
        XCTAssertEqual(rawFallback.accessToken, "ya29.raw_token")
        XCTAssertFalse(rawFallback.canRefresh)

        // 3b. Snake-case OAuth / rclone JSON import
        let rcloneJSON = "{\"access_token\":\"ya29.rclone_tok\",\"token_type\":\"Bearer\",\"refresh_token\":\"1//rclone_ref\",\"client_id\":\"cid.apps.googleusercontent.com\",\"expiry\":\"2026-12-19T00:00:00.123456Z\"}"
        let parsedRclone = try XCTUnwrap(GoogleDriveClient.decodeCredentials(from: rcloneJSON))
        XCTAssertEqual(parsedRclone.accessToken, "ya29.rclone_tok")
        XCTAssertEqual(parsedRclone.refreshToken, "1//rclone_ref")
        XCTAssertEqual(parsedRclone.clientID, "cid.apps.googleusercontent.com")
        XCTAssertTrue(parsedRclone.canRefresh)
        XCTAssertNotNil(parsedRclone.expiresAt)

        // 4. Token JSON parsing preserves existing refresh token when omitted
        let tokenJSON = Data("{\"access_token\":\"ya29.new_access\",\"expires_in\":3600,\"token_type\":\"Bearer\"}".utf8)
        let refreshed = try GoogleDriveClient.parseTokenResponseJSON(
            tokenJSON,
            clientID: "cid",
            clientSecret: "",
            existingRefreshToken: "refresh_kept_token",
            now: now
        )
        XCTAssertEqual(refreshed.accessToken, "ya29.new_access")
        XCTAssertEqual(refreshed.refreshToken, "refresh_kept_token")
        XCTAssertEqual(refreshed.expiresAt?.timeIntervalSince1970 ?? 0, now.addingTimeInterval(3600).timeIntervalSince1970, accuracy: 1.0)

        // 5. File list & Shared Drives JSON parsing
        let listDict: [String: Any] = [
            "nextPageToken": "page_2",
            "files": [
                ["id": "dir_1", "name": "4K Movies", "mimeType": "application/vnd.google-apps.folder", "parents": ["root"]],
                [
                    "id": "vid_1",
                    "name": "Demo.2160p.mkv",
                    "mimeType": "video/x-matroska",
                    "size": "2147483648",
                    "parents": ["dir_1"],
                    "thumbnailLink": "https://lh3.googleusercontent.com/thumb1",
                    "videoMediaMetadata": ["durationMillis": "5400000"]
                ],
                ["id": "sub_1", "name": "Demo.2160p.chs.ass", "mimeType": "text/plain", "size": "4096", "parents": ["dir_1"]],
                ["id": "doc_1", "name": "Notes.pdf", "mimeType": "application/pdf", "size": "1024", "parents": ["dir_1"]]
            ]
        ]
        let listJSON = try JSONSerialization.data(withJSONObject: listDict)
        let parsed = try GoogleDriveClient.parseFileListJSON(listJSON, parentId: "dir_1", accessToken: "ya29.tok")
        XCTAssertEqual(parsed.nextPageToken, "page_2")
        XCTAssertEqual(parsed.items.count, 3)
        XCTAssertTrue(parsed.items[0].isDirectory)
        XCTAssertEqual(parsed.items[0].sourceKind, .googleDrive)
        XCTAssertEqual(parsed.items[1].name, "Demo.2160p.mkv")
        XCTAssertEqual(parsed.items[1].durationSeconds ?? 0, 5400.0, accuracy: 0.1)
        XCTAssertEqual(parsed.items[1].artworkHeaders["Authorization"], "Bearer ya29.tok")
        XCTAssertTrue(parsed.items[2].isSubtitle)

        let drivesDict: [String: Any] = [
            "drives": [
                ["id": "drive_b", "name": "Team Media"],
                ["id": "drive_a", "name": "Anime 4K"]
            ]
        ]
        let drivesJSON = try JSONSerialization.data(withJSONObject: drivesDict)
        let drives = try GoogleDriveClient.parseSharedDrivesJSON(drivesJSON)
        XCTAssertEqual(drives.map(\.name), ["Anime 4K", "Team Media"])
        XCTAssertEqual(
            GoogleDriveClient.buildDownloadURL(fileId: "vid_1")?.absoluteString,
            "https://www.googleapis.com/drive/v3/files/vid_1?alt=media&supportsAllDrives=true&acknowledgeAbuse=true"
        )
    }
}
