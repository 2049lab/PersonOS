import Foundation
import JavaScriptCore

/// No JXA host, system mailbox, or Automation permission is involved in this test.
@main enum ConnectedMailCheck {
    private static let now = 1_814_400_000

    private static let fixture = #"""
    let forbidden = "", reads = 0, queries = 0, senders = 0;
    function deny(field) { forbidden = String(field); throw Error(); }
    function strict(values) {
        return new Proxy(values, {get(target, name) {
            if (Object.hasOwn(target, name)) return target[name];
            return deny(name);
        }});
    }
    function Application(bundle) {
        if (bundle !== "com.apple.mail") deny(bundle);
        if (options.denied) throw {errorNumber: -1743};
        const now = 1814400000;
        function build(accountID, name) {
            let roots, nested, wrongParent;
            const account = strict({
                id: () => accountID, name: () => name, enabled: () => accountID !== "disabled",
                mailboxes: () => accountID === "disabled" ? deny("disabled") : options.noBoxes ? [] : roots
            });
            function mailbox(title, parent, children, selected) {
                const rows = [];
                function add(id, time, subject, external, deleted = false, junk = false) {
                    rows.push({id, date: new Date(time * 1000), subject, external, deleted, junk});
                }
                if (options.bulk) {
                    for (let i = 410; i > 0; i--)
                        add(i, now - 60, "Bulk " + i, "msg-" + i, options.deleted && i <= 400);
                } else {
                    add(1, now - 7 * 86400 - 1, "Earlier", "early");
                    add(2, now - 7 * 86400, "Boundary", "bound");
                    add(3, now - 43, "Deleted", "deleted", true);
                    add(4, now - 42, "Junk", "junk", false, true);
                    add(5, now - 41, "  \n  ", null);
                    add(6, now - 40, "Other copy", "duplicate");
                    add(7, now - 39, "Other copy", "duplicate");
                    add(8, now - 38, "Latest", "<msg.8+id=1@mail.example.com>");
                    add(9, now + 90, "Future", "future");
                    if (options.late) add(10, now - 30, "Late", "late");
                }
                const messages = strict({
                    whose: filter => {
                        if (!selected || accountID !== "work") deny("other mailbox");
                        queries++;
                        const start = filter._and[0].dateReceived._greaterThan;
                        const end = filter._and[1].dateReceived._lessThan;
                        if (!(start instanceof Date && end instanceof Date)) deny("filter");
                        const hits = rows.filter(r => r.date > start && r.date < end &&
                            (!options.single || r.id === 8) && !options.empty);
                        if (options.noColumns || options.deniedColumns) {
                            const range = () => {
                                if (options.deniedColumns) deny("retry after denial");
                                return hits.map(r => strict({id: () => r.id, dateReceived: () => r.date}));
                            };
                            range.id = () => { throw Object.assign(new TypeError(), {
                                errorNumber: options.deniedColumns ? -1743 : -1708
                            }); };
                            return range;
                        }
                        return strict({
                            id: () => options.single ? hits[0].id : hits.map(r => r.id),
                            dateReceived: () => options.single ? hits[0].date : hits.map(r => r.date)
                        });
                    },
                    byId: id => {
                        const row = rows.find(r => r.id === id);
                        if (!row || id === 1 && !options.bulk || id === 9 && !options.bulk) deny("date");
                        return strict({
                            id: () => id, mailbox: () => options.moved ? roots[0] : (wrongParent || box),
                            dateReceived: () => row.date, deletedStatus: () => row.deleted,
                            junkMailStatus: () => row.junk,
                            messageId: () => row.external,
                            subject: () => { ++reads; return row.subject; },
                            sender: () => { ++senders; return "Example Sender"; }
                        });
                    }
                });
                const box = strict({
                    name: () => title, account: () => account, container: () => {
                        if (!parent && options.missingRoot) throw {errorNumber: -1728};
                        if (!parent && options.missingProxy) return strict({name: () => { throw {errorNumber: -1728}; }});
                        return parent;
                    },
                    mailboxes: () => children(), messages
                });
                return box;
            }
            roots = [mailbox("Inbox", options.accountRoot ? account : null, () => [nested], !!options.top)];
            nested = mailbox(options.renamed ? "Renamed" : "Shared / Travel", roots[0], () => [], !options.top);
            if (options.sameSuffix) {
                const extra = mailbox("Unselected", null, () => [], false);
                wrongParent = mailbox("Inbox", extra, () => [], false);
                if (!options.top) wrongParent = mailbox("Shared / Travel", wrongParent, () => [], false);
            }
            return account;
        }
        return strict({
            running: () => !options.closed,
            accounts: () => options.closed ? deny("wake") :
                options.noAccounts ? [] : options.disabledOnly ? [build("disabled", "Off")] :
                [build("work", "Work"), build("home", "Home"), build("disabled", "Off")]
        });
    }
    """#

    private static func reader(_ flags: [String: Bool] = [:]) -> ConnectedMail {
        ConnectedMail(now: { Date(timeIntervalSince1970: TimeInterval(now)) }) { source, _ in
            let context = JSContext()!
            let settings = String(decoding: try JSONEncoder().encode(flags), as: UTF8.self)
            let result = context.evaluateScript("const options = " + settings + ";\n" + fixture + "\n" + source + "\nrun()")
            precondition(context.exception == nil, context.exception?.toString() ?? "JavaScript failed")
            precondition(context.evaluateScript("forbidden").toString() == "")
            if flags["picker"] == true { precondition(context.evaluateScript("queries").toInt32() == 0) }
            if flags["preview"] == true { precondition(context.evaluateScript("reads").toInt32() <= 3) }
            if flags["sameSuffix"] == true { precondition(context.evaluateScript("reads").toInt32() == 0) }
            if flags["sender"] != true { precondition(context.evaluateScript("senders").toInt32() == 0) }
            return Data(result!.toString().utf8)
        }
    }

    static func main() async throws {
        for option in ["noAccounts", "disabledOnly", "noBoxes", "denied"] {
            do {
                _ = try await reader([option: true, "picker": true]).choices()
                fatalError("An empty mailbox picker gave no recovery action")
            } catch let failure as ConnectedFailure {
                switch option {
                case "denied": precondition(failure.settings == ConnectedMail.permission.settings)
                case "noBoxes": precondition(failure.settings == nil)
                default: precondition(failure.settings?.absoluteString.contains("Internet-Accounts") == true)
                }
            }
        }
        let choices = try await reader(["picker": true]).choices()
        precondition(choices.count == 4 && Set(choices.map(\.id)).count == 4)
        let row = choices.first { $0.name == "Inbox › Shared / Travel" && $0.group == "Work" }!
        let scope = ConnectedSelection(ids: [row.id])
        let preview = try await reader(["preview": true]).read(scope, mode: .preview, cursor: nil)
        precondition(preview.cursor == nil && preview.records.count <= 3 && preview.records.first?.title == "Latest")
        let load = try await reader().read(scope, mode: .manual, cursor: nil)
        precondition(load.records.count == 4 && load.records.first?.title == "Boundary")
        let single = try await reader(["single": true]).read(scope, mode: .manual, cursor: nil)
        precondition(single.records.map(\.title) == ["Latest"])
        let empty = try await reader(["empty": true]).read(scope, mode: .manual, cursor: nil)
        precondition(empty.records.isEmpty)
        let fallback = try await reader(["noColumns": true]).read(scope, mode: .manual, cursor: nil)
        precondition(fallback.records.map(\.id) == load.records.map(\.id))
        let inbox = choices.first { $0.name == "Inbox" && $0.group == "Work" }!
        let top = ConnectedSelection(ids: [inbox.id])
        for option in ["root", "missingRoot", "missingProxy", "accountRoot"] {
            let scan = try await reader(["top": true, option: true]).read(top, mode: .manual, cursor: nil)
            precondition(scan.records.map(\.id) == load.records.map(\.id))
        }
        for selection in [scope, top] {
            do {
                _ = try await reader(["sameSuffix": true, "top": selection == top])
                    .read(selection, mode: .manual, cursor: nil)
                fatalError("Accepted a mailbox under a different parent")
            } catch is ConnectedFailure {}
        }
        precondition(load.records.allSatisfy { $0.text == $0.title && !$0.title.isEmpty })
        let link = "message://%3Cmsg.8%2Bid%3D1%40mail.example.com%3E"
        precondition(load.records.filter { !$0.url.isEmpty }.map(\.url) == [link])
        precondition(ConnectedMail.isOriginalURL(link))
        for bad in ["", "<a..b@invalid>", "x?query@domain", "a:b@domain", "missing@", "@domain",
                    "a@example.com?url=bad", "a@ex..com", "a@-dot.com", "a@a#fragment", "a@a/path",
                    "x%40evil@domain", "x@evil@domain", "<a\n@domain>", "a@a:23", "a@a%3E?x"] {
            precondition(ConnectedMail.originalURL(bad).isEmpty)
        }
        for bad in [link + "/more", link + "?more", link + "#x", link + ":500",
                    "message://%3Cx@domain%3E", "https://%3Cabc%40domain%3E"] {
            precondition(!ConnectedMail.isOriginalURL(bad))
        }
        let progress = load.cursor!
        for secret in ["work", "Travel", "Latest", "bound", "Example Sender", "mail.example.com"] {
            precondition(!progress.contains(secret))
        }
        let repeatRead = try await reader().read(scope, mode: .background, cursor: progress)
        precondition(repeatRead.records.isEmpty)
        let late = try await reader(["late": true]).read(scope, mode: .background, cursor: progress)
        precondition(late.records.map(\.title) == ["Late"])
        let withSender = ConnectedSelection(ids: [row.id], options: ["sender"])
        let senders = try await reader(["sender": true]).read(withSender, mode: .manual, cursor: nil)
        precondition(senders.records.map(\.id) == load.records.map(\.id))
        precondition(senders.records.allSatisfy { $0.text.contains("Example Sender") })
        let closed = try await reader(["closed": true]).read(scope, mode: .background, cursor: progress)
        precondition(closed.records.isEmpty && closed.cursor == progress && closed.notice != nil)
        for flag in ["moved", "renamed", "denied", "deniedColumns"] {
            do {
                _ = try await reader([flag: true]).read(scope, mode: .manual, cursor: nil)
                fatalError("Opened a different mailbox")
            } catch let failure as ConnectedFailure {
                precondition((failure.settings != nil) == flag.hasPrefix("denied"))
            }
        }
        for invalid in [ConnectedSelection(), ConnectedSelection(ids: ["truncated"]), withSender] {
            do {
                _ = try await reader().read(invalid, mode: .manual, cursor: progress)
                fatalError("Invalid selection or stale checkpoint")
            } catch is ConnectedFailure {}
        }
        let bulk = reader(["bulk": true])
        var ids = Set<String>(), cursor: String?
        for count in [200, 200, 10, 0] {
            let batch = try await bulk.read(scope, mode: .manual, cursor: cursor)
            precondition(batch.records.count == count && batch.hasMore == (count == 200))
            for record in batch.records { precondition(ids.insert(record.id).inserted) }
            cursor = batch.cursor
        }
        precondition(ids.count == 410)
        let skipped = reader(["bulk": true, "deleted": true])
        let first = try await skipped.read(scope, mode: .manual, cursor: nil)
        precondition(first.records.isEmpty && first.hasMore)
        let next = try await skipped.read(scope, mode: .background, cursor: first.cursor)
        precondition(next.records.count == 10 && !next.hasMore)
        print("PASS  Mail picker isolation, preview, sender consent, incremental overlap, tied dates, TCC and mailbox changes")
    }
}
