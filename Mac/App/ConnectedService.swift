import SwiftUI

extension ConnectedSource {
    var category: HubCategory {
        switch self {
        case .calendar, .tasks: .organize
        case .drive: .reading
        case .github: .work
        default: .messages
        }
    }

    var caption: String {
        switch self {
        case .gmail: String(localized: "同步邮件主题、收件时间和原邮件链接")
        case .people: String(localized: "同步选中的联系人")
        case .tasks: String(localized: "待办、截止日期和完成记录")
        case .calendar: String(localized: "同步选定日历的日程")
        case .drive: String(localized: "同步选中的文档、表格和幻灯片")
        case .github: String(localized: "我参与的议题、拉取请求和评审")
        default: summary
        }
    }

    func matches(_ search: String) -> Bool {
        let aliases: String = switch self {
        case .gmail: "Gmail Mail 收件箱 电子邮件"
        case .people: "Contacts 通讯录 联系人"
        case .calendar: "Calendar 日历"
        case .tasks: "Tasks 任务"
        case .drive: "Drive Sheets Docs Slides 云端硬盘 表格 文档 幻灯片"
        case .github: "GitHub PR Pull Request Issue Review 议题 拉取请求 评审"
        default: ""
        }
        let words = (google ? "Google 谷歌 " : "") + aliases + " " + name + " " + caption
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { words.localizedCaseInsensitiveContains(String($0)) }
    }
}

extension ConnectorGallery {
    func startConnection(_ source: ConnectedSource) {
        guard startingSource == nil && connectionSheet == nil else { return }
        connectionFailure = nil
        initialChoices = nil
        guard !connections.isConnected(source) && !connections.needsCleanup(source) else {
            connectionSheet = source
            return
        }
        startingSource = source
        openingConnection = Task {
            defer {
                if !Task.isCancelled {
                    startingSource = nil
                    openingConnection = nil
                }
            }
            do {
                let choices = try await connections.choices(source)
                try Task.checkCancellation()
                initialChoices = choices
                connectionSheet = source
            } catch {
                guard !Task.isCancelled else { return }
                connections.closePicker(source)
                let issue = error as? ConnectedFailure ?? ConnectedFailure(String(localized: "本次读取未完成，请稍后重试。"))
                connectionFailure = (issue, source.google ? source : nil)
            }
        }
    }

    func cancelConnection() {
        openingConnection?.cancel()
        if let source = startingSource { connections.closePicker(source) }
        startingSource = nil
        openingConnection = nil
        connectionFailure = nil
    }

    @ViewBuilder var connectionNotice: some View {
        if connectionFailure != nil || startingSource != nil {
            HStack(spacing: POS.posSpace12) {
                if let (issue, retry) = connectionFailure {
                    Text(issue.message).fixedSize(horizontal: false, vertical: true)
                    if let settings = issue.settings {
                        Button(String(localized: "打开系统设置")) { NSWorkspace.shared.open(settings) }
                            .buttonStyle(POSChoice()).fixedSize()
                    } else if let retry {
                        Button(String(localized: "重试")) { startConnection(retry) }
                            .buttonStyle(POSChoice(primary: true)).fixedSize()
                            .disabled(connections.isBusy(retry))
                    }
                } else if let source = startingSource {
                    source.icon(size: 22)
                    if connections.canReopen(source) {
                        Text(String(localized: "在浏览器中完成 \(source.name) 的连接"))
                        Button(String(localized: "重新打开")) {
                            if !connections.reopen(source) {
                                connectionFailure = (ConnectedFailure(String(localized: "无法打开默认浏览器。请检查浏览器设置。")), nil)
                            }
                        }.buttonStyle(POSChoice()).fixedSize()
                    } else {
                        Text(String(localized: "正在连接 \(source.name)…"))
                    }
                }
                POSIconButton(symbol: "xmark", label: String(localized: "取消")) { cancelConnection() }
            }.font(.posControl).padding(.vertical, 10).padding(.horizontal, 16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .frame(maxWidth: 540).padding(.top, 10)
        }
    }

    func connectionAction(_ source: ConnectedSource, prominent: Bool = false) -> some View {
        let manage = connections.isConnected(source) || connections.needsCleanup(source)
        let waiting = startingSource == source
        return Button {
            if waiting { cancelConnection() } else { startConnection(source) }
        } label: {
            Group {
                if startingSource == source || connections.isBusy(source) {
                    ProgressView().controlSize(.small)
                } else if manage {
                    Text(String(localized: "管理")).font(.posControl)
                } else if prominent {
                    Label(String(localized: "连接"), systemImage: "plus").font(.posControl)
                } else {
                    Image(systemName: "plus").font(.system(size: 16, weight: .medium))
                }
            }
            .frame(minWidth: 32, minHeight: 32).padding(.horizontal, prominent ? 16 : 0)
            .foregroundStyle(prominent ? Color.white : Color.ink)
            .background(prominent ? Color.ink : .clear, in: Capsule()).contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize()
            .accessibilityLabel(waiting ? String(localized: "取消") : (manage ? String(localized: "管理") : String(localized: "连接")) + " " + source.name)
            .help(waiting ? String(localized: "取消") : source.name)
            .disabled(!waiting && (startingSource != nil || connections.isBusy(source)))
    }

    func serviceTile(_ source: ConnectedSource) -> some View {
        HStack(spacing: 12) {
            Button {
                guard startingSource == nil else { return }
                initialChoices = nil
                connectionSheet = source
            } label: {
                HStack(spacing: 12) {
                    source.icon(size: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: POS.posSpace8) {
                            Text(source.name).font(.posTitle)
                            HubOfficialTag()
                        }
                        if connections.needsCleanup(source) {
                            Text(String(localized: "待清理本机授权")).font(.posReading).foregroundStyle(POS.posTextWarning)
                        } else {
                            Text(source.caption).font(.posReading).foregroundStyle(Color.hint)
                        }
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: POS.posSizeEntry).contentShape(Rectangle())
            }.buttonStyle(.plain).help(source.summary)
            connectionAction(source)
        }.padding(.horizontal, 8)
            .background(market.hovered == source.name ? Color.soft : .clear, in: RoundedRectangle(cornerRadius: 11))
            .onHover { inside in
                if inside { market.hovered = source.name } else if market.hovered == source.name { market.hovered = nil }
            }
    }
}
