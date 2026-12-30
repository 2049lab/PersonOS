import Foundation

extension Presentation {
    mutating func shortcuts() {
        let keys = ui.shortcuts
        caption = "Shortcuts"
        badge = ui.page.rawValue
        let visible = window(keys.count, room, ui.cursor)
        for i in visible {
            let (key, action) = keys[i]
            let active = visible.count < keys.count && ui.cursor == i
            let prefix = active ? "› " : "  "
            body.append(cell(prefix + key, narrow ? 18 : 23, active ? .accent : .tint)
                        + ink(fit(action, width - (narrow ? 18 : 23)), active ? .title : .text))
        }
    }

    mutating func actions() {
        let subject = ui.node ? ui.selected?.label : ui.peer?.name
        let heading = ui.node ? "Source actions" : "Device actions"
        caption = heading
        badge = subject ?? ""
        let choices = ui.choices
        for i in window(choices.count, room, ui.cursor) {
            let selected = i == ui.cursor
            let choice = choices[i]
            line((selected ? "› " : "  ") + choice.title, selected ? .accent : .text)
        }
    }

    mutating func picker(_ index: Int) {
        let values = ui.intervals
        caption = "Scan interval"
        badge = ui.paired ? "5 min – 24 hr" : "Pair  ·  3 / 4"
        for i in window(values.count, room, index) {
            let prefix = i == index ? "› " : "  "
            body.append(pair(prefix + duration(values[i]), values[i] == state.interval ? "Current" : "",
                             i == index ? .accent : .text))
        }
        if room >= 2 {
            line()
            if ui.paired { paragraph("Reloading an active schedule can start a scan.") }
            paragraph("Custom interval  ·  personos every 45m")
        }
    }

    mutating func agents() {
        caption = "Choose agents"
        badge = "Pair  ·  2 / 4"
        let items = ui.sources
        for index in window(items.count, room, ui.cursor) {
            let item = items[index]
            let active = index == ui.cursor
            let check = ui.chosen.contains(item.id) ? "[x] " : "[ ] "
            let scope = ui.newOnly.contains(item.id) ? "New only" : "All"
            let status = narrow ? scope : (item.discovered ? "Detected" : "Not found") + "   ·   " + scope
            body.append(pair((active ? "› " : "  ") + check + item.label, status,
                             active ? .accent : .text))
        }
        if !short {
            line()
            paragraph(ui.chosen.isEmpty ? "Enter continues without agent sessions." :
                "New only skips later edits to older sessions.")
        }
    }

    mutating func editor(_ field: Dashboard.Field) {
        let title: String, stage: String, description: String, hint: String
        switch field {
        case .address, .host:
            title = "Host address"
            stage = field == .address ? "Pair  ·  1 / 4" : "Destination"
            description = "Type a private IP address or full MagicDNS name."
            hint = "studio.example.ts.net"
        case .name:
            title = "Node name"
            stage = "Settings"
            description = "Give this Mac a short, recognizable label."
            hint = "Home Mac"
        case .path:
            title = "Add folder"
            stage = "Folder  ·  1 / 3"
            description = "Type a specific local folder under ~/ or use an absolute path."
            hint = "~/Documents/Notes"
        case .exclusions:
            title = "Exclusions"
            stage = "Folder  ·  2 / 3"
            description = "Separate patterns with commas. Leave blank for no extra exclusions."
            hint = "*.log, Archive, drafts/*.md, tmp/**"
        }
        caption = title
        badge = stage
        let input = fit(ui.draft, width - 4, tail: true)
        body.append(ink("› ", .accent) + ink(input, .title) + ink("▏", .accent))
        line("  " + hint, .faint)
        if !short { line() }
        paragraph(description, .text)
        if !short {
            line()
            switch field {
            case .name: self.field("Current", sourceName)
            case .host: self.field("Current", state.host)
            case .path: paragraph("Share documents, images and code. Approve file uploads on the receiver first.")
            case .exclusions: self.field("Folder", ui.path)
            case .address: paragraph("The receiver approves a private, two-minute request.")
            }
        }
    }

    mutating func confirm(_ action: Dashboard.Action) {
        let heading: String
        var detail = [(String, String)]()
        let explanation: String
        switch action {
        case .sync:
            heading = "Sync now"
            detail = [("Destination", state.host),
                      ("Sources", state.sources.filter(\.enabled).map(\.label).joined(separator: ", "))]
            explanation = "Scan and send queued changes. Your scan interval stays the same."
        case .service(let start):
            heading = start ? "Start service" : "Pause service"
            if ui.node { detail = [("Destination", state.host), ("Interval", duration(state.interval))] }
            explanation = start ? (ui.node ? "Enable at login and start a scan." : "Start the Tailscale inbox and enable it at login.") :
                (ui.node ? "Stop scheduled scans and keep pending uploads." : "Pause uploads and remote reads. Device permissions stay in place.")
        case .source(let id, let enable):
            heading = enable ? "Enable source" : "Disable source"
            detail = [("Agent", Dashboard.name(id)), ("Destination", state.host)]
            let all = state.sources.first { $0.id == id }?.history ?? true
            explanation = enable ? (all ? "Include existing and new conversations." : "Include only new sessions.") :
                "Stop collecting this agent. Previously delivered content stays in the archive."
        case .history(let id, let all):
            heading = "History scope"
            detail = [("Agent", Dashboard.name(id)), ("Include", all ? "Existing and new" : "New sessions only")]
            explanation = all ? "Include previous sessions on the next scan." :
                "Skip older sessions, including later edits. Keep existing queued uploads."
        case .addFolder(let path, let exclusions):
            heading = "Review folder"
            detail = [("Folder", path), ("Exclude", exclusions.isEmpty ? "None" : exclusions.joined(separator: ", ")),
                      ("Destination", state.host)]
            explanation = "Review file count and size in the terminal before adding this folder."
        case .folder(_, let enable):
            heading = enable ? "Resume folder" : "Pause folder"
            detail = [("Folder", ui.selected?.path ?? ""), ("Destination", state.host)]
            explanation = enable ? "Resume collection on the next scan." : "Stop collecting this folder. Archived files stay in place."
        case .removeFolder:
            heading = "Remove folder"
            detail = [("Folder", ui.selected?.path ?? "")]
            explanation = "Remove this folder from collection. Local files and the archive stay in place."
        case .pair(let host, let ids, let interval, let newOnly):
            heading = "Pair this Mac"
            detail = [("Destination", host), ("Agents", ids.isEmpty ? "No agent sessions" :
                      ids.map { Dashboard.name($0) + (newOnly.contains($0) ? " (new only)" : " (all)") }.joined(separator: ", ")),
                      ("Interval", duration(interval))]
            explanation = "Enable scheduled scans after pairing. Keep the two-minute request private."
        case .accept:
            heading = "Accept a request"
            explanation = "Continue in the terminal. Paste only a request from your own Mac."
        case .connection(let id, let enable):
            heading = enable ? "Enable connection" : "Disable connection"
            detail = [("Connection", Dashboard.name(id)), ("Destination", state.host)]
            explanation = enable ?
                "Review normalized text snapshots from data already synced to this Mac. No live login. Disabling later keeps imported text in the archive." :
                "Stop future uploads from this connection. Text already imported on the host stays in the archive."
        case .grantConnections(_, let allow):
            heading = allow ? "Allow connections" : "Revoke connections"
            detail = [("Device", ui.peer?.name ?? ""), ("Device ID", ui.peer?.id ?? "")]
            explanation = allow ?
                "Allow normalized text snapshots already synced on this device. No live login. Revoking access keeps imported text in the archive." :
                "Stop receiving text from this device’s connections. Previously imported text stays in the archive."
        case .grantReads(let id, let allow):
            heading = allow ? "Allow library reads" : "Revoke library reads"
            detail = [("Device", ui.peer?.name ?? ""), ("Device ID", id)]
            explanation = allow ?
                "The signed-in user and their apps can search, read and export all shared originals and attachments. Only allow a trusted Mac." :
                "Block further library reads from this Mac. Copies already exported remain on the device."
        case .files(_, let allow):
            heading = allow ? "Allow file uploads" : "Revoke file uploads"
            detail = [("Device", ui.peer?.name ?? ""), ("Device ID", ui.peer?.id ?? "")]
            explanation = allow ? "This device can send selected folders. Read access stays unchanged." :
                "Stop receiving files from this device. Archived files stay in place."
        case .host(let host):
            heading = "Change destination"
            detail = [("Current", state.host), ("New address", host)]
            explanation = "The trusted host must remain the same. The pairing key stays unchanged."
        case .rename(let name):
            heading = "Rename node"
            detail = [("Current", sourceName), ("New name", name)]
            explanation = "Save the new display name on this Mac."
        case .refresh, .diagnostics, .library, .interval, .quit: return
        }
        caption = heading
        badge = "Review"
        for (label, value) in detail {
            if value.cells + label.cells + 1 <= width { field(label, value); continue }
            line(label, .faint)
            var buffer = "", used = 0
            for char in value {
                if used + char.cells > width {
                    line(buffer)
                    buffer = ""
                    used = 0
                }
                buffer.append(char)
                used += char.cells
            }
            line(buffer)
        }
        if !short { line() }
        paragraph(explanation, .text)
        // A destination, peer name or list of filters may exceed an entire
        // narrow window. Keep the full review available across pages.
        if body.count > limit {
            let rows = max(1, limit)
            let pages = (body.count - 1) / rows + 1
            let page = (ui.cursor % pages + pages) % pages
            badge = "↑↓  \(page + 1) / \(pages)"
            body = Array(body.dropFirst(page * rows).prefix(rows))
        }
    }
}
