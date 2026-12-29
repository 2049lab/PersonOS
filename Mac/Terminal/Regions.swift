import Foundation

extension Presentation {
    // Each region lays out its own content at the actual inner width. This
    // keeps cursor windows, wrapping and confirmation pages inside the border.
    func panel(_ title: String, badge: String = "", columns: Int, rows: Int,
               focused: Bool = false, inset: Bool = false, dialog: Bool = false,
               draw: (inout Presentation) -> Void) -> [String] {
        guard rows >= 3 else { return [] }
        let padding = columns >= 34 ? 2 : 1
        let vertical = inset && rows >= 6 ? 1 : 0
        var inner = self
        inner.width = columns - 2 * padding - 2
        inner.limit = rows - 2 - 2 * vertical
        inner.body = []
        inner.caption = title
        inner.badge = badge
        draw(&inner)

        let edge: Ink = focused ? .tint : .faint
        let label = fit(inner.caption, columns - 7)
        let available = columns - label.cells - 6
        let sub = inner.badge.isEmpty || inner.badge.cells + 4 > available ? "" : " " + inner.badge + " "
        let bar = repeatText("─", available - sub.cells)
        let top = ink("╭─ ", edge) + ink(label, .title) + ink(" " + bar, edge)
            + ink(sub, .faint) + ink("─╮", edge)
        let bottom = ink("╰" + repeatText("─", columns - 2) + "╯", edge)
        let space = repeatText(" ", padding)
        let side = ink("│", edge)
        let empty = side + repeatText(" ", columns - 2) + side
        var lines = [top]
        if vertical == 1 { lines.append(empty) }
        for row in inner.body.prefix(inner.limit) {
            let gap = inner.width - row.displayCells
            let text = gap >= 0 ? row + repeatText(" ", gap) : fit(row.unstyled, inner.width)
            lines.append(side + space + text + space + side)
        }
        let filler = dialog ? vertical : max(0, rows - lines.count - 1)
        lines += Array(repeating: empty, count: filler)
        return lines + [bottom]
    }

    // Keep the list on the left and its details on the right. In a narrow
    // window, stack them with enough space for at least one selectable row.
    mutating func split(_ first: String, _ second: String, badge: String = "",
                        focused: Bool = true, listPercent: Int = 43,
                        left: (inout Presentation) -> Void,
                        right: (inout Presentation) -> Void) {
        let available = room
        if width >= 66 {
            let size = (width - 2) * listPercent / 100
            let a = panel(first, badge: badge, columns: size, rows: available,
                          focused: focused, inset: available >= 9, draw: left)
            let b = panel(second, columns: width - size - 2, rows: available,
                          inset: available >= 9, draw: right)
            body += zip(a, b).map { $0 + "  " + $1 }
        } else {
            let gap = available >= 13 ? 1 : 0
            let upper = (available - gap + 1) / 2
            body += panel(first, badge: badge, columns: width, rows: upper,
                          focused: focused, draw: left)
            if gap == 1 { line() }
            body += panel(second, columns: width, rows: available - gap - upper, draw: right)
        }
    }

    mutating func dialog(_ draw: (inout Presentation) -> Void) {
        let columns = min(width, 62)
        let lines = panel("", columns: columns, rows: room, focused: true, inset: room >= 13,
                          dialog: true, draw: draw)
        let pad = repeatText(" ", (width - columns) / 2)
        body += Array(repeating: "", count: max(0, (room - lines.count) / 3))
        body += lines.map { pad + $0 }
    }

    mutating func option(_ label: String, value: String = "", selected: Bool) {
        let lead = selected ? "› " : "  "
        let tone: Ink = selected ? .accent : .text
        body.append(pair(lead + label, value, tone, .faint))
    }

    mutating func divider() { line(repeatText("─", width), .faint) }
}

private extension String {
    // Text entering a frame has already been sanitized. Only our own SGR
    // sequences can occur here, and they occupy zero terminal columns.
    var unstyled: String {
        guard utf8.contains(27) else { return self }
        var styled = false
        var plain = ""
        for c in self {
            if c == "\u{1b}" { styled = true }
            else if styled { if c == "m" { styled = false } }
            else { plain.append(c) }
        }
        return plain
    }
    var displayCells: Int { unstyled.cells }
}
