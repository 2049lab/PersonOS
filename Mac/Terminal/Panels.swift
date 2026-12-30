import Foundation

extension Presentation {
    private func formatted(_ number: Int) -> String {
        number.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    // The overview answers one question first. Detailed counts, controls
    // and time series have their own pages.
    private var nodeHealth: (String, Ink) {
        if state.running { return ("Checking for changes", .tint) }
        if !state.loaded { return (state.enabled ? "Service not loaded" : "Sync paused", .warning) }
        if state.connected == false { return ("Transfer interrupted", .warning) }
        if state.failures > 0 || (state.lastExit ?? 0) != 0 { return ("Last scan needs attention", .warning) }
        if ui.sources.isEmpty { return ("No sources enabled", .faint) }
        if state.lastPass == nil { return ("Waiting for first scan", .tint) }
        if state.pending > 0 { return ("Waiting to send", .warning) }
        if state.more { return ("Scan continues", .tint) }
        return ("All caught up", .ok)
    }

    private var deliverySummary: String {
        var detail = "\(formatted(state.delivered)) confirmed"
        if state.pending > 0 {
            detail += "  ·  \(formatted(state.pending)) pending"
        } else if state.loaded && state.lastPass != nil && !state.running && state.failures == 0 && state.connected != false &&
                    !state.more && (state.lastExit ?? 0) == 0 {
            detail += "  ·  Queue empty"
        }
        if state.failures > 0 {
            detail += "  ·  \(formatted(state.failures)) error\(state.failures == 1 ? "" : "s")"
        }
        return detail
    }

    private var guidance: String? {
        if state.running { return nil }
        if !state.loaded { return "Open Sync to start the service." }
        if state.connected == false { return "Check the network and inbox permissions with personos doctor --link." }
        if state.failures > 0 || (state.lastExit ?? 0) != 0 { return "Open Sync to run diagnostics." }
        return nil
    }

    private mutating func statusLines(_ status: (String, Ink), detail: String, last: String, result: String) {
        let lead = ink(indicator, status.1) + "  "
        let aside = width >= 56 ? last : ""
        let outcome = width >= 56 && detail.cells + result.cells + 6 <= width ? result : ""
        let size = width - 3 - aside.cells
        let secondary = detail.cells + 3 > width ? detail.replacingOccurrences(of: "  ·  ", with: " · ") : detail
        body.append(lead + cell(status.0, size, .title) + ink(aside, .faint))
        body.append("   " + cell(secondary, width - 3 - outcome.cells, .faint) + ink(outcome, .text))
        if width < 56 && room > 0 { line("   " + last, .faint) }
    }

    private mutating func property(_ label: String, _ value: String) {
        if room >= 2 {
            line(label, .faint)
            line(value, .text)
        } else { field(label, value) }
    }

    private mutating func activeList() {
        let sources = ui.sources
        guard !sources.isEmpty else { line("None enabled", .faint); return }
        let capacity = max(1, room - (sources.count > room ? 1 : 0))
        for source in sources.prefix(capacity) {
            let scope = source.isClips ? (source.history ? "With history" : "New only") :
                source.isFolder ? "Folder" : source.isConnection ? "Local text" :
                source.history ? "All sessions" : "New only"
            let detail = source.rejected > 0 ? "\(source.rejected) errors" :
                (source.transfer?.pending ?? 0) > 0 ? "\(source.transfer?.pending ?? 0) pending" :
                source.transfer?.more == true ? "Scan continues" : scope
            body.append(pair(source.label, detail))
        }
        if sources.count > capacity { line("+\(sources.count - capacity) more", .faint) }
    }

    mutating func overview() {
        let last = "Last scan  " + stamp(state.lastPass)
        let result = state.lastPass != nil && state.connected == nil && state.failures == 0 && state.pending == 0 && !state.more
            ? "No changes" : transfer
        let schedule = state.loaded ? "Every " + duration(state.interval) : "Off"
        if room < 12 || (width < 66 && room < 14) {
            body += panel("Sync status", columns: width, rows: room) { p in
                p.statusLines(p.nodeHealth, detail: p.deliverySummary, last: last, result: result)
                if p.room >= 4 { p.divider() }
                p.field("Destination", p.state.host)
                p.field("Schedule", schedule)
                p.field("Sources", "\(p.ui.sources.count) enabled")
                if let hint = p.guidance, p.room >= 2 { p.line(); p.paragraph(hint) }
            }
            return
        }

        let rows = width < 66 ? 5 : (room >= 15 ? 6 : 4) + (guidance == nil ? 0 : 1)
        body += panel("Sync status", columns: width, rows: rows, inset: true) { p in
            p.statusLines(p.nodeHealth, detail: p.deliverySummary, last: last, result: result)
            if let hint = p.guidance { p.line("   " + hint, .warning) }
        }
        line()
        split("Connection", "Active sources", focused: false, listPercent: 50) { p in
            p.property("Destination", p.state.host)
            if p.room >= 3 { p.line() }
            p.property("Schedule", schedule)
        } right: { $0.activeList() }
    }

    mutating func sources() {
        let items = ui.sources
        let badge = "\(items.filter(\.enabled).count) enabled"
        let subject = ui.selected?.label ?? "Details"
        split("Sources", subject, badge: badge) { p in
            if p.ui.sheet == .search || !p.ui.query.isEmpty {
                p.line("/ " + p.ui.query + (p.ui.sheet == .search ? "▏" : ""), .accent)
            }
            if items.isEmpty { p.line("No matches", .faint); return }
            let visible = p.window(items.count, p.room, p.ui.focus)
            if visible.count < items.count { p.badge = "\(p.ui.focus + 1) / \(items.count)" }
            for i in visible {
                let item = items[i]
                let label = (i == p.ui.focus ? "› " : "  ") + item.label
                let value = item.enabled ? "On" : item.isFolder ? "Paused" : "Off"
                let tint: Ink = i == p.ui.focus ? .accent : item.enabled ? .text : .faint
                p.body.append(p.pair(label, value, tint, item.enabled ? .text : .faint))
            }
        } right: { $0.sourceDetails() }
    }

    private mutating func sourceDetails() {
        guard let item = ui.selected else { line("Esc clears the filter.", .faint); return }
        let history = item.history ? "Existing and new" : "New sessions only"
        if room >= 6 {
            if item.isClips {
                field("Manual clips", item.history ? "With history" : "New only")
                line("personos clips status", .faint)
            } else if item.isFolder {
                field("Folder", item.path)
                field("Exclude", item.exclusions.isEmpty ? "None" : item.exclusions.joined(separator: ", "))
            } else if item.isConnection {
                line("Approved local text only", .faint)
                line("Requires inbox permission", .faint)
            } else {
                field("Location", item.discovered ? "Detected" : "Not found")
                field("History", history)
            }
            if room >= 6 { line(); divider() }
            if room >= 5 { line() }
        }
        func count(_ n: Int) -> String { state.lastPass == nil || !item.enabled ? "—" : formatted(n) }
        let eligible = item.isClips ? "Manual clips" : item.isConnection ? "Text snapshots" : "Eligible files"
        if let transfer = item.transfer, item.enabled {
            let pending = transfer.pending.map(formatted) ?? "—"
            let status = transfer.more ? "Scan continues" : "Skipped  " + count(item.skipped)
            body.append(pair(eligible + "  " + count(item.eligible), "Sent  " + count(transfer.sent)))
            body.append(pair("Pending  " + pending, "Errors  " + count(item.rejected)))
            if room > 0 { body.append(pair("Staged  " + count(item.staged), status)) }
            return
        }
        if room < 4 {
            body.append(pair(eligible + "  " + count(item.eligible), "Staged  " + count(item.staged)))
            body.append(pair("Skipped  " + count(item.skipped), "Rejected  " + count(item.rejected)))
            return
        }
        field(eligible, count(item.eligible))
        field("Staged", count(item.staged))
        field("Skipped", count(item.skipped))
        field("Rejected", count(item.rejected), item.rejected == 0 ? .text : .warning)
    }

    mutating func controls() {
        let sync = ui.page == .sync
        let buttons = ui.controls
        let selected = buttons[ui.focus]
        split(sync ? "Sync controls" : "Node settings", sync ? "Last scan" : "Configuration") { p in
            for i in p.window(buttons.count, p.room, p.ui.focus) {
                let value: String
                switch buttons[i] {
                case .interval: value = p.duration(p.state.interval)
                case .service: value = p.state.loaded ? "On" : "Off"
                default: value = ""
                }
                p.option(buttons[i].rawValue, value: value, selected: i == p.ui.focus)
            }
            if p.room >= 5 {
                p.line()
                p.divider()
                p.line()
                switch selected {
                case .service: p.paragraph(p.state.loaded ? "Pause and keep the queue." : "Resume scheduled scans.")
                case .sync: p.paragraph("Run one scan now.")
                case .diagnostics: p.paragraph("Check this Mac and file access.")
                case .interval: p.paragraph("Change the scan schedule.")
                case .host: p.paragraph("Update the address of the paired host.")
                case .rename: p.paragraph("Change the name shown on this Mac.")
                }
            }
        } right: { p in
            if sync {
                if p.room > 2 { p.field("Time", p.stamp(p.state.lastPass)) }
                if p.room > 2 { p.field("Transfer", p.transfer, p.state.connected == false ? .warning : .text) }
                if p.room > 2, let bytes = p.state.sentBytes {
                    let size = bytes == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                    p.field("Session JSON", size)
                }
                if p.room >= 5 { p.line(); p.divider(); p.line() }
                p.field("Pending", p.formatted(p.state.pending))
                p.field("Errors", p.formatted(p.state.failures), p.state.failures > 0 ? .warning : .text)
            } else if p.room >= 6 {
                p.property("Node name", p.sourceName)
                if p.room >= 5 { p.line() }
                p.property("Destination", p.state.host)
                if p.room >= 3 { p.line() }
                p.property("Preferences", "~/.config/personos/node.json")
            } else {
                p.field("Node name", p.sourceName)
                p.field("Destination", p.state.host)
            }
        }
    }

    private mutating func trend(_ values: [Int], _ title: String, _ detail: String) {
        let visible = values.suffix(width)
        let peak = max(1, visible.max() ?? 0)
        let levels = Array("·▁▂▃▄▅▆▇█")
        let gap = visible.count * 2 <= width ? " " : ""
        caption = title
        badge = detail
        let bars = visible.map { String(levels[($0 * 8 + peak - 1) / peak]) }.joined(separator: gap)
        line(bars, .tint)
    }

    private mutating func scanTrend() {
        let values = state.records.reversed().map(\.staged)
        trend(values, "Staged per scan", "\(values.count) scans  ·  \(values.reduce(0, +)) staged")
    }

    private mutating func receipts() {
        if state.hourly.isEmpty { line("No activity history", .faint) }
        else { trend(state.hourly, "Hourly changes", "\(state.hourly.reduce(0, +)) in 24 hr") }
    }

    mutating func activity() {
        if room >= 13 && (ui.inbox || !state.records.isEmpty) {
            body += panel("Activity", columns: width, rows: 3) { p in
                if p.ui.inbox { p.receipts() } else { p.scanTrend() }
            }
            line()
        }
        body += panel("History", columns: width, rows: room, focused: true) { $0.events() }
    }

    private mutating func events() {
        if let exit = state.lastExit, exit != 0 { field("Last job exit", "\(exit)", .warning) }
        let eventCount = ui.events.count
        let count = eventCount + (ui.node ? state.records.count : 0)
        let space = count > eventCount && room >= 7
        let visible = window(count, room - (count > eventCount ? 2 : 1) - (space ? 1 : 0), ui.focus)
        if visible.lowerBound < eventCount {
            body.append(pair("This session", "\(ui.focus + 1) / \(count)", .title))
            for i in visible where i < eventCount {
                let item = ui.events[i]
                let current = ui.focus == i
                let prefix = (current ? "› " : "  ") + stamp(item.when) + "  "
                body.append(ink(prefix, current ? .accent : .faint) +
                            ink(fit(item.label, width - prefix.count), current ? .accent : .text))
            }
        }
        guard visible.upperBound > eventCount else { return }
        if visible.lowerBound < eventCount && space { divider() }
        let wide = width >= 68
        let step = wide ? 11 : narrow ? 8 : 10
        let lead = width - step * (wide ? 4 : 3)
        let titles = (wide ? ["Confirmed"] : []) + ["Staged", "Pending", "Errors"]
        body.append(cell(lead < 12 ? "Time" : "Scan history", lead, .title) + titles.map { cell($0, step, .faint, right: true) }.joined())
        for i in visible where i >= eventCount {
            let record = state.records[i - eventCount]
            let active = ui.focus == i
            let prefix = active ? "› " : record.connected == false ? "! " : "  "
            let style: Ink = active ? .accent : record.connected == false ? .warning : .text
            let values = (wide ? [record.delivered] : []) + [record.staged, record.pending, record.failures]
            let time = stamp(record.date)
            let label = lead < 10 ? String(time.suffix(8).prefix(5)) : time
            body.append(cell(prefix + label, lead, style) + values.enumerated().map { i, count in
                cell(String(count), step, i == values.count - 1 && count > 0 ? .warning : style, right: true)
            }.joined())
        }
    }

    mutating func inbox() {
        let label = state.running ? "Inbox online" : state.loaded ? "Restarting inbox" : "Inbox paused"
        let detail = "\(formatted(state.accepted)) accepted  ·  \(formatted(state.devices)) paired node\(state.devices == 1 ? "" : "s")"
        let last = "Last change  " + stamp(state.lastReceipt)
        let compact = room < 12 || (width < 66 && room < 14)
        let rows = width < 66 ? 5 : room >= 15 ? 6 : 4
        body += panel("Inbox status", columns: width, rows: compact ? room : rows, inset: !compact) { p in
            p.statusLines((label, p.state.running ? .ok : .warning), detail: detail, last: last, result: "Tailscale")
            if compact {
                if p.room >= 4 { p.divider() }
                p.field("Originals", p.formatted(p.state.originals))
                p.field("Forks", p.formatted(max(0, p.state.accepted - p.state.originals)))
                p.field("Network", "Tailscale")
            }
        }
        guard !compact else { return }
        line()
        split("Archive", "Paired nodes", focused: false, listPercent: 50) { p in
            p.field("Originals", p.formatted(p.state.originals))
            p.field("Forks", p.formatted(max(0, p.state.accepted - p.state.originals)))
            if p.room >= 3 {
                p.line()
                p.paragraph("Forks preserve different continuations of a session.")
            }
        } right: { p in
            if p.state.peers.isEmpty { p.line("Open Devices to manage access.", .faint) }
            let count = p.state.peers.count
            let capacity = p.room - (count > p.room ? 1 : 0)
            for peer in p.state.peers.prefix(capacity) { p.line(peer.name) }
            if count > capacity { p.line("+\(count - capacity) more", .faint) }
        }
    }

    mutating func devices() {
        split("Paired nodes", "Permissions", badge: "\(state.devices)") { p in
            if p.state.peers.isEmpty {
                if p.state.devices > 0 {
                    p.paragraph("Refresh the device list in a signed-in terminal.")
                    p.line("personos devices", .accent)
                } else { p.line("No paired devices", .faint) }
            }
            for i in p.window(p.state.peers.count, p.room, p.ui.focus) {
                p.option(p.state.peers[i].name, selected: i == p.ui.focus)
            }
        } right: { p in
            if let peer = p.ui.peer {
                if p.room >= 7 {
                    p.field("Device ID", String(peer.id.prefix(8)))
                    p.line()
                }
                if p.room >= 5 { p.field("Sessions", "Allowed") }
                if p.room >= 5 { p.field("Browser clips", peer.allowClips == true ? "Allowed" : "Denied") }
                if p.room >= 3 {
                    p.field("File uploads", peer.allowFiles ? "Allowed" : "Denied")
                    p.field("Connections", peer.allowConnections ? "Allowed" : "Denied")
                }
            }
            if p.room >= 5 { p.line(); p.divider(); p.line() }
            p.field("Archive reads", p.ui.peer.map { $0.readsLibrary == true ? "Allowed" : "Denied" } ?? "—")
            p.field("Model requests", "Denied")
        }
    }

    mutating func setup() {
        split("Connect a Mac", "Available here", listPercent: 50) { p in
            p.line("Collect on this Mac", .title)
            p.line("personos pair", .faint)
            if p.room >= 3 { p.line() }
            p.line("Receive on this Mac", .title)
            p.line("personos accept", .faint)
            if p.room >= 4 {
                p.line()
                p.paragraph("Keep the two-minute pairing request private.")
            }
        } right: { p in
            for source in p.ui.sources {
                p.field(source.label, source.discovered ? "Detected" : "Not found", source.discovered ? .text : .faint)
            }
        }
    }
}
