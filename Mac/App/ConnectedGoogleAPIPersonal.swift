import Foundation

extension GoogleReader {
    private struct NamedList: Decodable {
        let id: String
        let summary, summaryOverride, title: String?
        let primary: Bool?
    }

    private struct Person: Decodable {
        struct Field: Decodable {
            struct Metadata: Decodable { let primary: Bool? }
            let displayName, name, value: String?
            let metadata: Metadata?
        }
        let resourceName: String
        let names, organizations, emailAddresses, phoneNumbers: [Field]?

        func first(_ fields: [Field]?) -> Field? {
            fields?.first(where: { $0.metadata?.primary == true }) ?? fields?.first
        }
        var name: String { first(names)?.displayName ?? "" }
        var organization: String { first(organizations)?.name ?? "" }
    }

    func personalChoices() async throws -> [ConnectedChoice] {
        if source == .people {
            let people: [Person] = try await list(.people, "people/me/connections", [
                ("sources", "READ_SOURCE_TYPE_CONTACT"), ("personFields", "names,organizations"), ("pageSize", "500"),
                ("fields", "connections(resourceName,names(displayName,metadata(primary)),organizations(name,metadata(primary))),nextPageToken")
            ])
            let names = Dictionary(grouping: people, by: \.name)
            var occurrences = [String: Int]()
            return try people.map { person in
                guard person.resourceName.hasPrefix("people/") else { throw GoogleHTTP.invalid }
                let key = String(person.resourceName.dropFirst(7))
                _ = try component(key)
                let name = person.name.isEmpty ? String(localized: "未命名联系人") : person.name
                var detail = person.organization
                if (names[person.name]?.count ?? 0) > 1 {
                    occurrences[person.name, default: 0] += 1
                    let index = occurrences[person.name, default: 1].formatted()
                    detail = [detail, String(localized: "同名联系人 \(index)")].filter { !$0.isEmpty }.joined(separator: " · ")
                }
                return ConnectedChoice(id: prefix + key, name: name, group: account, detail: detail)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let lists: [NamedList]
        if source == .calendar {
            lists = try await list(.calendar, "users/me/calendarList", [
                ("minAccessRole", "reader"), ("maxResults", "250"),
                ("fields", "items(id,summary,summaryOverride,primary),nextPageToken")
            ])
        } else {
            lists = try await list(.tasks, "users/@me/lists", [
                ("maxResults", "100"), ("fields", "items(id,title),nextPageToken")
            ])
        }
        return try lists.map { row in
            _ = try component(row.id)
            guard let name = row.summaryOverride ?? row.summary ?? row.title else { throw GoogleHTTP.invalid }
            let detail = row.primary == true ? String(localized: "主日历") : ""
            return ConnectedChoice(id: prefix + row.id, name: name, group: account, detail: detail)
        }
    }

    private struct ContactBatch: Decodable {
        struct Response: Decodable {
            let requestedResourceName: String
            let person: Person?
        }
        let responses: [Response]
    }

    /// The chooser reads names and organizations. Resolve other fields for the selected contacts only.
    func contacts(_ ids: [String], _ options: Set<String>, _ batch: GoogleChanges) async throws {
        var mask = ["names", "organizations"]
        if options.contains("email") { mask.append("emailAddresses") }
        if options.contains("phone") { mask.append("phoneNumbers") }
        let selected = ids.prefix(batch.remaining ?? ids.count)
        for start in stride(from: 0, to: selected.count, by: 100) {
            let keys = selected.dropFirst(start).prefix(100)
            let requested = try keys.map { key -> String in
                _ = try component(key)
                return "people/" + key
            }
            let result: ContactBatch = try await json(.people, "people:batchGet", [
                ("sources", "READ_SOURCE_TYPE_CONTACT"), ("personFields", mask.joined(separator: ","))
            ] + requested.map { ("resourceNames", $0) })
            var pending = Set(requested)
            for response in result.responses {
                guard pending.remove(response.requestedResourceName) != nil, let person = response.person,
                      person.resourceName == response.requestedResourceName else { throw GoogleHTTP.changed }
                var fields = person.organization.isEmpty ? [] : [person.organization]
                if options.contains("email"), let email = person.first(person.emailAddresses)?.value { fields.append(email) }
                if options.contains("phone"), let phone = person.first(person.phoneNumbers)?.value { fields.append(phone) }
                let name = person.name.isEmpty ? String(localized: "未命名联系人") : person.name
                let text = fields.isEmpty ? name : fields.joined(separator: "\n")
                try batch.append(ConnectedRecord(id: recordID(person.resourceName), title: name, text: text))
            }
            guard pending.isEmpty else { throw GoogleHTTP.invalid }
        }
    }

    private struct Event: Decodable {
        struct Moment: Decodable { let dateTime, date: String? }
        let id: String
        let summary, status, htmlLink: String?
        let start, end: Moment?
    }

    /// A moving window cannot be combined with Calendar syncToken. Reconcile every page
    /// against the last committed fingerprints so newly in-range occurrences appear.
    func events(_ ids: [String], _ batch: GoogleChanges) async throws {
        let now = Date()
        let low = now.addingTimeInterval(-7 * 86400).ISO8601Format()
        let high = now.addingTimeInterval(14 * 86400).ISO8601Format()
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.dateFormat = "yyyy-MM-dd"
        for key in ids {
            if batch.full { break }
            let rows: [Event] = try await list(.calendar, "calendars/" + component(key) + "/events", [
                ("timeMin", low), ("timeMax", high), ("singleEvents", "true"), ("showDeleted", "false"),
                ("orderBy", "startTime"), ("maxResults", batch.preview ? "3" : "500"),
                ("fields", "nextPageToken,items(id,summary,status,start(dateTime,date),end(dateTime,date),htmlLink)")
            ], limit: 3_000, first: batch.remaining)
            for event in rows where event.status != "cancelled" {
                let when: Date, text: String
                if let start = event.start?.dateTime, let end = event.end?.dateTime {
                    when = try Self.timestamp(start)
                    guard try Self.timestamp(end) >= when else { throw GoogleHTTP.invalid }
                    text = start + " – " + end
                } else if let start = event.start?.date, let end = event.end?.date,
                          let first = dates.date(from: start), let exclusive = dates.date(from: end), first < exclusive {
                    when = first
                    let last = dates.string(from: exclusive.addingTimeInterval(-1))
                    text = (start == last ? start : start + " – " + last) + " · " + String(localized: "全天")
                } else { throw GoogleHTTP.invalid }
                let title = event.summary ?? String(localized: "未命名日程")
                let link = Self.link(event.htmlLink, hosts: ["calendar.google.com", "www.google.com"])
                try batch.append(ConnectedRecord(id: recordID(event.id, parent: key), title: title, text: text, date: when, url: link))
            }
        }
    }

    private struct TaskRow: Decodable {
        let id, updated, status: String
        let title, notes, due, completed, webViewLink: String?
    }

    func tasks(_ ids: [String], _ batch: GoogleChanges) async throws {
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        batch.next.updated = batch.previous.updated
        for key in ids {
            if batch.full { break }
            var query: Query = [
                ("showDeleted", "false"), ("showCompleted", "true"), ("showHidden", "true"),
                ("maxResults", batch.preview ? "3" : "100"),
                ("fields", "items(id,title,notes,updated,status,due,completed,webViewLink),nextPageToken")
            ]
            let path = "lists/" + (try component(key)) + "/tasks"
            // Lists advance independently. Another list may have changed while we paged this one.
            if let updated = batch.previous.updated[recordID(key)] {
                // Repeat the last second to include ties at the API's timestamp precision.
                query.append(("updatedMin", updated.addingTimeInterval(-1).ISO8601Format()))
            } else {
                // Query open tasks separately: completedMin can exclude tasks with no completion time.
                let open = query.filter { $0.0 != "showCompleted" } + [("showCompleted", "false")]
                let rows: [TaskRow] = try await list(.tasks, path, open, limit: 3_000, first: batch.remaining)
                try addTasks(rows, parent: key, batch)
                if batch.full { break }
                query.append(("completedMin", cutoff.ISO8601Format()))
            }
            let rows: [TaskRow] = try await list(.tasks, path, query, limit: 3_000, first: batch.remaining)
            try addTasks(rows, parent: key, batch)
        }
    }

    private func addTasks(_ rows: [TaskRow], parent key: String, _ batch: GoogleChanges) throws {
        let listID = recordID(key)
        for row in rows {
            let updated = try Self.timestamp(row.updated)
            batch.next.updated[listID] = max(updated, batch.next.updated[listID] ?? updated)
            guard row.status == "completed" || row.status == "needsAction" else { throw GoogleHTTP.invalid }
            var fields = [row.status == "completed" ? String(localized: "已完成") : String(localized: "未完成")]
            if let due = row.due {
                _ = try Self.timestamp(due)
                fields.append(String(localized: "截止日期") + " " + due.prefix(10))
            }
            if let completed = row.completed { fields.append(completed) }
            if let notes = row.notes, !notes.isEmpty { fields.append(notes) }
            let title = row.title ?? String(localized: "未命名任务")
            let link = Self.link(row.webViewLink, hosts: ["tasks.google.com"])
            try batch.append(ConnectedRecord(id: recordID(row.id, parent: key), title: title,
                                             text: fields.joined(separator: "\n"), date: updated, url: link))
        }
    }

    private static func link(_ string: String?, hosts: Set<String>) -> String {
        guard let string, let url = URL(string: string), url.scheme == "https", hosts.contains(url.host ?? ""),
              url.user == nil, url.password == nil, url.port == nil else { return "" }
        return string
    }
}
