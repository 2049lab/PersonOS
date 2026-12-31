import AppKit
import SwiftUI

struct SnapshotField: View {
    let label: String
    @Binding var text: String
    var secure = false
    @State private var manual = false
    @State private var pasteFailed = false
    @FocusState private var editing: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous)
        VStack(alignment: .leading, spacing: POS.posSpace4) {
            Text(label).font(.posControl.weight(.medium)).foregroundStyle(Color.hint)
                .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            HStack(spacing: POS.posSpace8) {
                if secure {
                    secret
                } else {
                    TextField("", text: $text).accessibilityLabel(label).focused($editing)
                }
            }
            .textFieldStyle(.plain).font(.posReading)
            .padding(.horizontal, POS.posSpace12).frame(height: POS.posSpace40)
            .background(editing ? POS.posSurfacePaper : POS.posSurfaceSubtle, in: shape)
            .overlay(shape.strokeBorder(editing ? POS.posLineFocus : POS.posLineLight).allowsHitTesting(false))
            if pasteFailed {
                Text(String(localized: "剪贴板中没有可粘贴的文本。")).font(.posControl).foregroundStyle(POS.posTextDanger)
            }
        }
    }

    // Only enter macOS secure keyboard input when the user explicitly chooses to type.
    @ViewBuilder private var secret: some View {
        if manual {
            SecureField("", text: $text).accessibilityLabel(label).focused($editing)
                .onAppear { editing = true }
                .onChange(of: editing) { _, focused in if !focused { manual = false } }
                .onSubmit { manual = false }
            Button(String(localized: "完成")) { manual = false }
                .buttonStyle(.plain).font(.posControl).foregroundStyle(Color.iris)
        } else {
            Button {
                pasteFailed = false
                manual = true
            } label: {
                Text(text.isEmpty ? String(localized: "手动输入") : "••••••••")
                    .foregroundStyle(text.isEmpty ? Color.hint : Color.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(String(localized: "编辑\(label)"))
            Button(String(localized: "粘贴"), action: paste)
                .buttonStyle(.plain).font(.posControl).foregroundStyle(Color.iris)
                .accessibilityLabel(String(localized: "粘贴\(label)"))
        }
    }

    private func paste() {
        guard let value = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { pasteFailed = true; return }
        pasteFailed = false
        text = value
    }
}

extension SnapshotSetup {
    // Keep credential destinations independent of catalog-provided metadata.
    static let grantHelp: [String: (title: String, address: String)] = [
        "attio": (String(localized: "查看授权说明"), "https://attio.com/help/apps/other-apps/generating-an-api-key"),
        "audiobookshelf": (String(localized: "查看授权说明"), "https://audiobookshelf.org/docs/documentation/server-management/api-keys/"),
        "box-live": (String(localized: "打开应用设置"), "https://app.box.com/developers/console"),
        "calcom": (String(localized: "查看授权说明"), "https://cal.com/docs/api-reference/v2/introduction"),
        "capsulecrm": (String(localized: "查看授权说明"), "https://developer.capsulecrm.com/v2/overview/authentication"),
        "clockify": (String(localized: "查看授权说明"), "https://clockify.me/help/administration/api-webhook-settings"),
        "dida": (String(localized: "查看授权说明"), "https://help.dida365.com/articles/7464976698707017728"),
        "exist": (String(localized: "查看授权说明"), "https://developer.exist.io/reference/authentication/token/"),
        "figma": (String(localized: "查看授权说明"), "https://developers.figma.com/docs/rest-api/personal-access-tokens/"),
        "flomo": (String(localized: "查看授权说明"), "https://help.flomoapp.com/advance/mcp/token.html"),
        "home-assistant": (String(localized: "查看授权说明"), "https://developers.home-assistant.io/docs/auth_api/"),
        "linkding": (String(localized: "查看授权说明"), "https://linkding.link/api/"),
        "linkhut": (String(localized: "查看授权说明"), "https://docs.linkhut.org/overview.html"),
        "memos": (String(localized: "查看授权说明"), "https://usememos.com/docs/integrations/api-access"),
        "monday": (String(localized: "查看授权说明"), "https://developer.monday.com/api-reference/docs/authentication"),
        "pagerduty": (String(localized: "查看授权说明"), "https://support.pagerduty.com/main/docs/api-access-keys"),
        "pipedrive": (String(localized: "打开令牌设置"), "https://app.pipedrive.com/settings/api"),
        "webex": (String(localized: "打开开发者中心"), "https://developer.webex.com/"),
        "wrike": (String(localized: "查看授权说明"), "https://help.wrike.com/hc/en-us/articles/210409445-Wrike-API"),
        "zhihu": (String(localized: "打开开发者中心"), "https://developer.zhihu.com/"),
        "zoom": (String(localized: "打开开发者中心"), "https://marketplace.zoom.us/develop"),
        "trello": (String(localized: "打开应用设置"), "https://trello.com/apps/admin"),
        "dart": (String(localized: "打开账号设置"), "https://app.dartai.com/?settings=account"),
        "eventbrite": (String(localized: "打开应用设置"), "https://www.eventbrite.com/account-settings/apps"),
        "huggingface": (String(localized: "打开令牌设置"), "https://huggingface.co/settings/tokens"),
        "pinboard": (String(localized: "打开账号设置"), "https://pinboard.in/settings/password"),
        "pushbullet": (String(localized: "打开账号设置"), "https://www.pushbullet.com/#settings/account"),
        "readwise": (String(localized: "获取访问令牌"), "https://readwise.io/access_token"),
        "readwisereader": (String(localized: "获取访问令牌"), "https://readwise.io/access_token"),
        "splitwise": (String(localized: "打开应用设置"), "https://secure.splitwise.com/apps"),
        "v2ex": (String(localized: "打开令牌设置"), "https://www.v2ex.com/settings/tokens"),
        "wakatime": (String(localized: "打开令牌设置"), "https://wakatime.com/oauth"),
        "yuque": (String(localized: "打开令牌设置"), "https://www.yuque.com/settings/tokens"),
        "discord-live": (String(localized: "打开应用设置"), "https://discord.com/developers/applications"),
        "dropbox-live": (String(localized: "打开应用设置"), "https://www.dropbox.com/developers/apps"),
        "zoho-office": (String(localized: "打开应用设置"), "https://api-console.zoho.com/"),
        "slack-live": (String(localized: "打开应用设置"), "https://api.slack.com/apps"),
        "jira": (String(localized: "打开令牌设置"), "https://id.atlassian.com/manage-profile/security/api-tokens"),
        "confluence": (String(localized: "打开令牌设置"), "https://id.atlassian.com/manage-profile/security/api-tokens"),
        "bitbucket": (String(localized: "打开令牌设置"), "https://id.atlassian.com/manage-profile/security/api-tokens"),
        "airtable": (String(localized: "打开令牌设置"), "https://airtable.com/create/tokens"),
        "asana": (String(localized: "打开应用设置"), "https://app.asana.com/0/my-apps"),
        "harvest": (String(localized: "打开令牌设置"), "https://id.getharvest.com/developers"),
        "raindrop": (String(localized: "打开应用设置"), "https://app.raindrop.io/settings/integrations"),
        "toggl": (String(localized: "打开账号设置"), "https://track.toggl.com/profile"),
        "linear": (String(localized: "打开令牌设置"), "https://linear.app/settings/account/security"),
        "clickup": (String(localized: "打开应用设置"), "https://app.clickup.com/settings/apps"),
        "notion": (String(localized: "打开应用设置"), "https://app.notion.com/developers/connections"),
        "todoist": (String(localized: "打开令牌设置"), "https://app.todoist.com/app/settings/integrations"),
        "sentry": (String(localized: "打开令牌设置"), "https://sentry.io/settings/account/api/auth-tokens/"),
        "fathom": (String(localized: "打开令牌设置"), "https://fathom.video/customize#api-access-header"),
        "calendly": (String(localized: "打开令牌设置"), "https://calendly.com/app/developer?tab=personal_access_tokens"),
        "wanikani": (String(localized: "创建 WaniKani 令牌"), "https://www.wanikani.com/settings/personal_access_tokens"),
        "github": (String(localized: "创建 GitHub 令牌"), "https://github.com/settings/personal-access-tokens/new"),
        "githubnotifications": (String(localized: "创建通知令牌"), "https://github.com/settings/tokens/new"),
        "gitlab": (String(localized: "创建 GitLab 令牌"), "https://gitlab.com/-/user_settings/personal_access_tokens"),
        "instapaper": (String(localized: "注册 Instapaper 应用"), "https://www.instapaper.com/developers/applications/create"),
        "zotero": (String(localized: "创建 Zotero 私钥"), "https://www.zotero.org/settings/keys/new"),
        "karakeep": (String(localized: "创建 Karakeep 密钥"), "https://cloud.karakeep.com/settings/api-keys"),
        "miniflux": (String(localized: "创建 Miniflux 密钥"), "https://reader.miniflux.app/keys/create"),
        "devto": (String(localized: "打开 DEV 扩展设置"), "https://dev.to/settings/extensions"),
        "wordpress": (String(localized: "注册 WordPress.com 应用"), "https://developer.wordpress.com/apps/new/"),
        "mastodon": (String(localized: "打开 Mastodon 开发设置"), "https://mastodon.social/settings/applications"),
        "listenbrainz": (String(localized: "获取 ListenBrainz 令牌"), "https://listenbrainz.org/settings/"),
        "bangumi": (String(localized: "生成 Bangumi 令牌"), "https://next.bgm.tv/demo/access-token"),
        "lichess": (String(localized: "创建 Lichess 令牌"), "https://lichess.org/account/oauth/token"),
        "amazingmarvin": (String(localized: "打开 Marvin API 设置"), "https://app.amazingmarvin.com/pre?api"),
        "beeminder": (String(localized: "打开 Beeminder 授权设置"), "https://www.beeminder.com/settings/account#account-permissions"),
        "habitify": (String(localized: "打开 Habitify 网页版"), "https://app.habitify.me/"),
        "hevy": (String(localized: "获取 Hevy 密钥"), "https://developers.hevy.com/api-key"),
        "habitica": (String(localized: "打开 Habitica API 设置"), "https://habitica.com/user/settings/api"),
        "rescuetime": (String(localized: "管理 RescueTime 密钥"), "https://www.rescuetime.com/rtx/settings/api/key_management")
    ]
}
