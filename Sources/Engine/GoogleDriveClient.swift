import Foundation

// MARK: - Google Drive REST API v3 Client (Directory, Stream & Account)

enum GoogleDriveClient: Sendable {
    static let baseAPIHost = "https://www.googleapis.com"
    static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    static let driveReadonlyScope = "https://www.googleapis.com/auth/drive.readonly"

    static let rootFolderID = "root"
    static let sharedWithMeFolderID = "__google_drive_shared_with_me__"
    static let sharedDrivesFolderID = "__google_drive_shared_drives__"

    private static let folderMimeType = "application/vnd.google-apps.folder"
    private static let maxPaginationPages = 5

    // MARK: Headers & URLs

    static func requestHeaders(accessToken: String) -> [String: String] {
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return [:] }
        return [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json"
        ]
    }

    static func mediaHeaders(accessToken: String) -> [String: String] {
        let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return [:] }
        return ["Authorization": "Bearer \(token)"]
    }

    static func buildDownloadURL(fileId: String) -> URL? {
        let trimmed = fileId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let encodedID = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        return URL(string: "\(baseAPIHost)/drive/v3/files/\(encodedID)?alt=media&supportsAllDrives=true&acknowledgeAbuse=true")
    }

    static func resolveDownloadTarget(
        fileId: String,
        secret: String,
        session: URLSession = .shared
    ) async throws -> (url: URL, headers: [String: String]) {
        guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MediaSourceClientError.invalidCredentials("缺少 Google Drive 凭证，无法下载文件")
        }
        let creds = try await ensureValidCredentials(secret: secret, session: session)
        guard let url = buildDownloadURL(fileId: fileId) else {
            throw MediaSourceClientError.invalidURL("Google Drive 文件 ID 无效")
        }
        return (url, mediaHeaders(accessToken: creds.accessToken))
    }

    // MARK: Account Verification

    static func verifyAccount(
        secret: String,
        session: URLSession = .shared,
        onCredentialsRefresh: (@Sendable (String) -> Void)? = nil
    ) async throws -> (displayName: String, email: String, updatedSecret: String) {
        let creds = try await ensureValidCredentials(
            secret: secret,
            session: session,
            onCredentialsRefresh: onCredentialsRefresh
        )
        guard let url = URL(string: "\(baseAPIHost)/drive/v3/about?fields=user(displayName,emailAddress)") else {
            throw MediaSourceClientError.invalidURL("Google Drive 校验接口无效")
        }
        let (data, latestCreds) = try await performAuthenticatedGET(
            url: url,
            credentials: creds,
            serviceName: "Google Drive",
            session: session,
            onCredentialsRefresh: onCredentialsRefresh
        )
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = root["user"] as? [String: Any] else {
            throw MediaSourceClientError.parseFailed("Google Drive 账户信息解析失败")
        }
        let name = (user["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = (user["emailAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = !name.isEmpty ? name : (!email.isEmpty ? email : "谷歌云盘")
        return (displayName: resolvedName, email: email, updatedSecret: encodeCredentials(latestCreds))
    }

    // MARK: Directory Listing

    static func listDirectory(
        parentId: String,
        secret: String,
        session: URLSession = .shared,
        onCredentialsRefresh: (@Sendable (String) -> Void)? = nil
    ) async throws -> [CloudMediaItem] {
        var creds = try await ensureValidCredentials(
            secret: secret,
            session: session,
            onCredentialsRefresh: onCredentialsRefresh
        )
        let trimmedParent = parentId.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveParent = trimmedParent.isEmpty ? rootFolderID : trimmedParent

        if effectiveParent == sharedDrivesFolderID {
            return try await listSharedDrives(
                credentials: creds,
                session: session,
                onCredentialsRefresh: onCredentialsRefresh
            )
        }

        let query: String
        if effectiveParent == sharedWithMeFolderID {
            query = "sharedWithMe = true and trashed = false"
        } else {
            let escapedParent = effectiveParent.replacingOccurrences(of: "'", with: "\\'")
            query = "'\(escapedParent)' in parents and trashed = false"
        }

        var collected: [CloudMediaItem] = []
        var nextPageToken: String? = nil

        for _ in 0..<maxPaginationPages {
            guard var components = URLComponents(string: "\(baseAPIHost)/drive/v3/files") else {
                throw MediaSourceClientError.invalidURL("Google Drive 列表接口地址无效")
            }
            var queryItems: [URLQueryItem] = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "pageSize", value: "100"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true"),
                URLQueryItem(name: "orderBy", value: "folder,name_natural"),
                URLQueryItem(
                    name: "fields",
                    value: "nextPageToken,files(id,name,mimeType,size,parents,thumbnailLink,videoMediaMetadata(durationMillis,width,height))"
                )
            ]
            if let token = nextPageToken, !token.isEmpty {
                queryItems.append(URLQueryItem(name: "pageToken", value: token))
            }
            components.queryItems = queryItems
            guard let url = components.url else {
                throw MediaSourceClientError.invalidURL("Google Drive 目录查询 URL 构建失败")
            }

            let (data, latestCreds) = try await performAuthenticatedGET(
                url: url,
                credentials: creds,
                serviceName: "Google Drive",
                session: session,
                onCredentialsRefresh: onCredentialsRefresh
            )
            creds = latestCreds

            let parsed = try parseFileListJSON(
                data,
                parentId: effectiveParent,
                accessToken: creds.accessToken
            )
            collected.append(contentsOf: parsed.items)
            guard let next = parsed.nextPageToken, !next.isEmpty else { break }
            nextPageToken = next
        }

        collected.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        if effectiveParent == rootFolderID {
            let virtualFolders: [CloudMediaItem] = [
                CloudMediaItem(
                    id: sharedWithMeFolderID,
                    name: "与我共享",
                    isDirectory: true,
                    subtitle: "他人分享给我的视频与文件夹",
                    sourceKind: .googleDrive,
                    parentFolderKey: rootFolderID
                ),
                CloudMediaItem(
                    id: sharedDrivesFolderID,
                    name: "共享云端硬盘",
                    isDirectory: true,
                    subtitle: "团队与共享云盘媒体库",
                    sourceKind: .googleDrive,
                    parentFolderKey: rootFolderID
                )
            ]
            return virtualFolders + collected
        }
        return collected
    }

    private static func listSharedDrives(
        credentials: GoogleDriveCredentials,
        session: URLSession,
        onCredentialsRefresh: (@Sendable (String) -> Void)?
    ) async throws -> [CloudMediaItem] {
        guard let url = URL(string: "\(baseAPIHost)/drive/v3/drives?pageSize=100&fields=drives(id,name)") else {
            throw MediaSourceClientError.invalidURL("Google 共享云端硬盘接口无效")
        }
        let (data, _) = try await performAuthenticatedGET(
            url: url,
            credentials: credentials,
            serviceName: "Google Drive",
            session: session,
            onCredentialsRefresh: onCredentialsRefresh
        )
        return try parseSharedDrivesJSON(data)
    }

    static func parseSharedDrivesJSON(_ data: Data) throws -> [CloudMediaItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaSourceClientError.parseFailed("Google 共享云端硬盘响应格式异常")
        }
        let drives = root["drives"] as? [[String: Any]] ?? []
        return drives.compactMap { entry -> CloudMediaItem? in
            guard let id = entry["id"] as? String, !id.isEmpty,
                  let name = entry["name"] as? String, !name.isEmpty else { return nil }
            return CloudMediaItem(
                id: id,
                name: name,
                isDirectory: true,
                subtitle: "共享云端硬盘",
                sourceKind: .googleDrive,
                parentFolderKey: sharedDrivesFolderID
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func parseFileListJSON(
        _ data: Data,
        parentId: String? = nil,
        accessToken: String = ""
    ) throws -> (items: [CloudMediaItem], nextPageToken: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaSourceClientError.parseFailed("Google Drive 目录响应 JSON 格式异常")
        }
        if let errObj = root["error"] as? [String: Any],
           let message = errObj["message"] as? String {
            let code = errObj["code"] as? Int ?? 0
            if code == 401 {
                throw MediaSourceClientError.invalidCredentials("Google 登录已失效：\(message)")
            }
            throw MediaSourceClientError.serverError("Google Drive 错误：\(message)")
        }
        let files = root["files"] as? [[String: Any]] ?? []
        let nextPageToken = root["nextPageToken"] as? String
        let artworkHeaders = mediaHeaders(accessToken: accessToken)

        var items: [CloudMediaItem] = []
        items.reserveCapacity(files.count)

        for entry in files {
            guard let id = entry["id"] as? String, !id.isEmpty,
                  let name = entry["name"] as? String, !name.isEmpty else { continue }
            let mimeType = (entry["mimeType"] as? String ?? "").lowercased()
            let parents = entry["parents"] as? [String]
            let resolvedParent = parents?.first ?? parentId

            if mimeType == folderMimeType {
                items.append(
                    CloudMediaItem(
                        id: id,
                        name: name,
                        isDirectory: true,
                        subtitle: "文件夹",
                        sourceKind: .googleDrive,
                        parentFolderKey: resolvedParent
                    )
                )
                continue
            }

            let ext = (name as NSString).pathExtension.lowercased()
            let isVideo = CloudMediaItem.supportedVideoExtensions.contains(ext) || mimeType.hasPrefix("video/")
            let isSubtitle = CloudMediaItem.supportedSubtitleExtensions.contains(ext)
            guard isVideo || isSubtitle else { continue }

            let sizeBytes: Int64?
            if let sizeStr = entry["size"] as? String, let parsed = Int64(sizeStr) {
                sizeBytes = parsed
            } else if let sizeNum = entry["size"] as? NSNumber {
                sizeBytes = sizeNum.int64Value
            } else {
                sizeBytes = nil
            }

            var durationSeconds: Double?
            if let videoMeta = entry["videoMediaMetadata"] as? [String: Any] {
                if let msStr = videoMeta["durationMillis"] as? String, let ms = Double(msStr), ms > 0 {
                    durationSeconds = ms / 1000.0
                } else if let msNum = videoMeta["durationMillis"] as? NSNumber, msNum.doubleValue > 0 {
                    durationSeconds = msNum.doubleValue / 1000.0
                }
            }

            let artworkURL = (entry["thumbnailLink"] as? String).flatMap { URL(string: $0) }
            let sizeText = sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            let badgeText = isSubtitle ? "字幕 · \(ext.uppercased())" : (ext.isEmpty ? "视频" : ext.uppercased())
            let subtitleText = sizeText.isEmpty ? badgeText : "\(badgeText) · \(sizeText)"

            items.append(
                CloudMediaItem(
                    id: id,
                    name: name,
                    isDirectory: false,
                    sizeBytes: sizeBytes,
                    durationSeconds: durationSeconds,
                    fileExtension: ext,
                    subtitle: subtitleText,
                    artworkURL: artworkURL,
                    artworkHeaders: artworkURL != nil ? artworkHeaders : [:],
                    sourceKind: .googleDrive,
                    directURL: buildDownloadURL(fileId: id),
                    parentFolderKey: resolvedParent
                )
            )
        }

        return (items: items, nextPageToken: nextPageToken)
    }

    // MARK: Parent Folder Lookup & Stream Resolution

    static func fetchParentFolderID(
        fileId: String,
        secret: String,
        session: URLSession = .shared,
        onCredentialsRefresh: (@Sendable (String) -> Void)? = nil
    ) async -> String? {
        guard let creds = try? await ensureValidCredentials(
            secret: secret,
            session: session,
            onCredentialsRefresh: onCredentialsRefresh
        ) else { return nil }
        let encodedID = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(baseAPIHost)/drive/v3/files/\(encodedID)?fields=parents&supportsAllDrives=true"),
              let (data, _) = try? await performAuthenticatedGET(
                url: url,
                credentials: creds,
                serviceName: "Google Drive",
                session: session,
                onCredentialsRefresh: onCredentialsRefresh
              ),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parents = root["parents"] as? [String],
              let first = parents.first, !first.isEmpty else {
            return nil
        }
        return first
    }

    static func resolvePlaybackStream(
        item: CloudMediaItem,
        secret: String,
        session: URLSession = .shared,
        onCredentialsRefresh: (@Sendable (String) -> Void)? = nil
    ) async throws -> ResolvedPlaybackStream {
        let creds = try await ensureValidCredentials(
            secret: secret,
            session: session,
            onCredentialsRefresh: onCredentialsRefresh
        )
        guard let downloadURL = buildDownloadURL(fileId: item.id) else {
            throw MediaSourceClientError.invalidURL("Google Drive 文件 ID 无效")
        }
        return ResolvedPlaybackStream(
            url: downloadURL,
            headers: mediaHeaders(accessToken: creds.accessToken),
            title: item.name,
            qualityLabel: "原画",
            isHLS: false,
            alternatives: [],
            parentFolderKey: item.parentFolderKey
        )
    }

    static func performAuthenticatedGET(
        url: URL,
        credentials: GoogleDriveCredentials,
        serviceName: String,
        session: URLSession,
        onCredentialsRefresh: (@Sendable (String) -> Void)?
    ) async throws -> (Data, GoogleDriveCredentials) {
        var current = credentials
        var req = URLRequest(url: url, timeoutInterval: 20)
        for (k, v) in requestHeaders(accessToken: current.accessToken) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode == 401, current.canRefresh {
            current = try await refreshAccessToken(credentials: current, session: session)
            onCredentialsRefresh?(encodeCredentials(current))
            var retryReq = URLRequest(url: url, timeoutInterval: 20)
            for (k, v) in requestHeaders(accessToken: current.accessToken) {
                retryReq.setValue(v, forHTTPHeaderField: k)
            }
            let (retryData, retryResp) = try await session.data(for: retryReq)
            try validateHTTPResponse(retryResp, data: retryData, serviceName: serviceName)
            return (retryData, current)
        }
        try validateHTTPResponse(resp, data: data, serviceName: serviceName)
        return (data, current)
    }
}
