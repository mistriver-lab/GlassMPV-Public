import SwiftUI

struct GoogleDriveSourceFormSection: View {
    @Binding var clientID: String
    @Binding var clientSecret: String
    @Binding var manualToken: String
    @Binding var manualRefreshToken: String
    @Binding var showSetupGuide: Bool
    let isAuthorizing: Bool
    let isVerifying: Bool
    let onStartOAuth: () -> Void

    var body: some View {
        Section {
            TextField("Google iOS OAuth Client ID (xxxxx.apps.googleusercontent.com)", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Button(action: onStartOAuth) {
                HStack(spacing: 8) {
                    if isAuthorizing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "person.badge.key.fill")
                    }
                    Text(isAuthorizing ? "正在拉起 Google 安全授权..." : "一键授权登录 Google 账号")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
            }
            .disabled(isAuthorizing || isVerifying || clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            DisclosureGroup("或手动填写访问令牌 / Refresh Token（高级）") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Access Token (如 ya29.xxx，可选)", text: $manualToken)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Refresh Token（可选，配合 Client ID 自动续期）", text: $manualRefreshToken)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client Secret（仅桌面/Web Client ID 需要，iOS 类型留空）", text: $clientSecret)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.top, 4)
            }
            .font(.caption)

            DisclosureGroup("3 步免费获取 Google iOS Client ID", isExpanded: $showSetupGuide) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. 打开 console.cloud.google.com 创建项目，并在「API 和服务 → 库」启用 Google Drive API。")
                    Text("2. 在「OAuth 同意屏幕」选外部（External）并把自己的 Gmail 加入测试用户。")
                    Text("3. 在「凭据 → 创建凭据 → OAuth 客户端 ID」选择 iOS，Bundle ID 填 com.glassmpv.player，复制生成的 Client ID 粘贴到上方即可一键登录。")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
            .font(.caption)
        } header: {
            Text("谷歌云盘鉴权 (Google Drive API v3)")
        } footer: {
            Text("支持「我的云端硬盘」「与我共享」「共享云端硬盘」原画流式直连、外挂字幕自动匹配与离线缓存。令牌加密存储在系统 Keychain 并自动刷新。")
        }
    }
}
