import SwiftUI

enum GoogleDriveLoginMode: String, CaseIterable, Identifiable {
    case quickPlayground = "快捷登录"
    case oauthOneTap = "OAuth 一键"
    case manualImport = "手动 / JSON"

    var id: Self { self }
}

struct GoogleDriveSourceFormSection: View {
    @Environment(\.openURL) private var openURL

    @Binding var loginMode: GoogleDriveLoginMode
    @Binding var clientID: String
    @Binding var clientSecret: String
    @Binding var manualToken: String
    @Binding var manualRefreshToken: String
    @Binding var showSetupGuide: Bool
    let isAuthorizing: Bool
    let isVerifying: Bool
    let onStartOAuth: () -> Void
    let onPasteAndVerifyToken: () -> Void

    private var hasClientID: Bool {
        !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Section {
            Picker("登录方式", selection: $loginMode) {
                ForEach(GoogleDriveLoginMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch loginMode {
            case .quickPlayground:
                quickPlaygroundContent
            case .oauthOneTap:
                oauthOneTapContent
            case .manualImport:
                manualImportContent
            }
        } header: {
            Text("谷歌云盘鉴权 (Google Drive API v3)")
        } footer: {
            Text(footerDescription)
        }
    }

    @ViewBuilder
    private var quickPlaygroundContent: some View {
        Button {
            openURL(GoogleDriveClient.oauthPlaygroundURL)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "safari.fill")
                Text("1. 打开 Google 官方授权页（可切号）")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
        }

        VStack(alignment: .leading, spacing: 4) {
            Text("免建 Google Cloud 项目 · 30 秒完成登录：")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Text("① 网页中点蓝色「Authorize APIs」并选择/切换你的 Google 账号；")
            Text("② 跳转后点「Exchange authorization code for tokens」；")
            Text("③ 复制生成的 Access token（或整段 JSON），返回点下方按钮即可登录。")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.vertical, 2)

        Button(action: onPasteAndVerifyToken) {
            HStack(spacing: 8) {
                if isVerifying {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "doc.on.clipboard.fill")
                }
                Text(isVerifying ? "正在验证令牌..." : "2. 粘贴剪贴板令牌并立即登录")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
        }
        .disabled(isAuthorizing || isVerifying)

        TextField("或直接粘贴 Access Token (ya29.xxx) / JSON", text: $manualToken)
            .font(.system(.caption, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    @ViewBuilder
    private var oauthOneTapContent: some View {
        TextField("Google iOS OAuth Client ID (xxxxx.apps.googleusercontent.com)", text: $clientID)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

        Button(action: onStartOAuth) {
            HStack(spacing: 8) {
                if isAuthorizing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: hasClientID ? "person.badge.key.fill" : "exclamationmark.circle.fill")
                }
                Text(
                    isAuthorizing
                        ? "正在拉起 Google 账号选择器..."
                        : (hasClientID ? "一键授权登录 / 切换 Google 账号" : "一键授权登录（需先填上方 Client ID）")
                )
                .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(hasClientID ? .white : .orange)
        }
        .disabled(isAuthorizing || isVerifying)

        DisclosureGroup("3 步免费获取 Google iOS Client ID（一次配置永久记住）", isExpanded: $showSetupGuide) {
            VStack(alignment: .leading, spacing: 6) {
                Text("1. 打开 console.cloud.google.com 创建项目，并在「API 和服务 → 库」启用 Google Drive API。")
                Text("2. 在「OAuth 同意屏幕」选外部（External），把需要切换的 Gmail 都加入「测试用户」。")
                Text("3. 在「凭据 → 创建凭据 → OAuth 客户端 ID」选择 iOS，Bundle ID 填 com.glassmpv.player，复制生成的 Client ID 粘贴到上方即可一键登录与切号。")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.top, 4)
        }
        .font(.caption)
    }

    @ViewBuilder
    private var manualImportContent: some View {
        TextField("Access Token (ya29.xxx) 或 rclone/OAuth JSON", text: $manualToken)
            .font(.system(.caption, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        TextField("Refresh Token（可选，配合 Client ID 自动续期）", text: $manualRefreshToken)
            .font(.system(.caption, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        TextField("Client ID（可选，自动续期时需要）", text: $clientID)
            .font(.system(.caption, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        SecureField("Client Secret（仅桌面/Web Client ID 需要，iOS 留空）", text: $clientSecret)
            .font(.system(.caption, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private var footerDescription: String {
        switch loginMode {
        case .quickPlayground:
            return "免建 Google Cloud 项目即可立即体验；如需长期免重新登录自动续期，可切换至「OAuth 一键」。支持在云盘页面顶部随时切换多个 Google 账号。"
        case .oauthOneTap:
            return "支持「我的云端硬盘」「与我共享」「共享云端硬盘」原画流式直连、外挂字幕自动匹配与离线缓存。Client ID 会自动记住，每次登录可自由切换账号。"
        case .manualImport:
            return "支持直接粘贴 ya29.xxx 访问令牌、Google OAuth JSON 或 rclone token JSON；提供 Refresh Token + Client ID 时会自动刷新续期。"
        }
    }
}

struct CloudAccountSwitcherMenu: View {
    let currentAccount: MediaSourceAccount
    let sameKindAccounts: [MediaSourceAccount]
    let onSelectAccount: (MediaSourceAccount) -> Void
    let onAddAccount: () -> Void

    var body: some View {
        Menu {
            Section("切换\(currentAccount.kind.shortBadge)账号") {
                ForEach(sameKindAccounts) { acc in
                    Button {
                        if acc.id != currentAccount.id { onSelectAccount(acc) }
                    } label: {
                        let label = acc.username.isEmpty ? acc.name : "\(acc.name) (\(acc.username))"
                        if acc.id == currentAccount.id {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
            }
            Divider()
            Button(action: onAddAccount) {
                Label("登录 / 切换新账号", systemImage: "person.badge.plus")
            }
        } label: {
            Image(systemName: "person.crop.circle")
        }
        .accessibilityLabel("切换账号")
    }
}

enum GoogleDriveFormHelper {
    static func mergeManualCredentials(
        rawTokenInput: String,
        refreshToken: String,
        clientID: String,
        clientSecret: String
    ) -> GoogleDriveCredentials {
        let token = rawTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let ref = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cid = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        var creds = GoogleDriveClient.decodeCredentials(from: token) ?? GoogleDriveCredentials()
        if !ref.isEmpty { creds.refreshToken = ref }
        if !cid.isEmpty { creds.clientID = cid }
        if !sec.isEmpty { creds.clientSecret = sec }
        if creds.accessToken.isEmpty && creds.canRefresh { creds.expiresAt = Date.distantPast }
        return creds
    }

    static func existingAccountID(forEmail email: String, in accounts: [MediaSourceAccount]) -> UUID? {
        let norm = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !norm.isEmpty else { return nil }
        return accounts.first {
            $0.kind == .googleDrive && $0.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == norm
        }?.id
    }
}
