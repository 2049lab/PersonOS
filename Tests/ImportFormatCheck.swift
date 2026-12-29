import Foundation

// Compile with Mac/App/ImportFormat*.swift. All input is created in a disposable local folder.
@main enum ImportFormatCheck {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func fixture(_ name: String, _ body: String) throws -> URL {
            let file = root.appendingPathComponent(name)
            try Data(body.utf8).write(to: file)
            return file
        }
        func reject(_ attempt: () throws -> [ImportedRecord]) {
            do { _ = try attempt(); fatalError("Unexpectedly accepted invalid input") } catch {}
        }
        for format in ImportFormat.allCases {
            precondition(!format.title.isEmpty && !format.symbol.isEmpty && !format.instructions.isEmpty)
            reject { try format.parse(fixture("empty." + format.extensions[0], "")) }
        }
        let mail = """
        From: Example <a@example.invalid>
        Subject: =?UTF-8?B?5rWL6K+V?=
        Date: Tue, 2 Jan 2024 12:00:00 +0000
        Message-ID: <one@example.invalid>
        Content-Type: multipart/mixed;
          boundary="part"

        --part
        Content-Type: text/plain; charset=UTF-8
        Content-Transfer-Encoding: quoted-printable

        Take=20a=20walk
        --part
        Content-Disposition: attachment; filename="sample.txt"
        Content-Type: text/plain

        Hidden
        --part--
        """
        let eml = try ImportFormat.mail.parse(fixture("test.eml", mail))
        precondition(eml.count == 1 && eml[0].title == "测试" && eml[0].date != nil)
        precondition(eml[0].text.contains("Take a walk") && !eml[0].text.contains("Hidden"))
        let envelope = "From a@example.invalid Tue Jan  2 12:00:00 2024\n"
        let mbox = try ImportFormat.mail.parse(fixture("two.mbox", envelope + mail + "\n" + envelope +
            "From: someone\nSubject: Note\nContent-Transfer-Encoding: base64\n\nSGVsbG8=\n"))
        precondition(mbox.count == 2 && mbox[0].identifier == eml[0].identifier && mbox[1].text.contains("Hello"))
        let alternate = """
        Subject: =?UTF-8?Q?A_sample?=
        Content-Type: multipart/alternative; boundary=split

        --split
        Content-Type: text/html

        <style>Hidden</style><p>Other</p>
        --split
        Content-Type: text/plain

        Plain
        --split--
        """
        let preferred = try ImportFormat.mail.parse(fixture("alternate.eml", alternate))
        precondition(preferred[0].title == "A sample" && preferred[0].text == "Plain")
        reject { try ImportFormat.mail.parse(fixture("broken.eml", mail.replacingOccurrences(of: "--part--", with: ""))) }
        let csv = "\u{feff}address,date,type,body\r\n123,1704153600000,2,\"one,\r\ntwo \"\"quotes\"\"\"\r\n"
        let messages = try ImportFormat.sms.parse(fixture("one.csv", csv))
        precondition(messages.count == 1 && messages[0].text.contains("two \"quotes\""))
        precondition(messages[0].date?.timeIntervalSince1970 == 1704153600)
        let other = try ImportFormat.sms.parse(fixture("other.csv", csv.replacingOccurrences(of: "123", with: "321")))
        precondition(messages[0].identifier != other[0].identifier)
        reject { try ImportFormat.sms.parse(fixture("wrong.csv", "id,description\n1,example")) }
        reject { try ImportFormat.table.parse(fixture("bad.csv", "a,b\nx,\"partial")) }
        let table = try ImportFormat.table.parse(fixture("rows.tsv", "City\tForecast\nA\tRain\nB\tSun\n"))
        precondition(table.count == 2 && table[0].text.contains("Rain") && table[0].identifier != table[1].identifier)
        let split = try ImportFormat.table.parse(fixture("rows.csv", "title,A,B\nsame,\"x\nB：y\",z\nsame,x,\"y\nB：z\""))
        precondition(split[0].identifier != split[1].identifier)
        let md = try ImportFormat.notes.parse(fixture("memo.md", "# Sample\n\nSome text"))
        let renamed = try ImportFormat.notes.parse(fixture("another.markdown", "# Sample\n\nSome text"))
        precondition(md[0].title == "Sample" && md[0].identifier == renamed[0].identifier)
        let enex = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE en-export SYSTEM "http://xml.evernote.com/pub/evernote-export3.dtd">
        <en-export><note><title>Note</title><created>20240101T000000Z</created>
        <content><![CDATA[<?xml version="1.0"?>
        <!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd">
        <en-note>Read &amp; write<br/>later<script>hidden</script><en-crypt>Hidden</en-crypt></en-note>]]></content>
        <resource><data>Hidden</data></resource></note></en-export>
        """
        let notes = try ImportFormat.notes.parse(fixture("sample.enex", enex))
        precondition(notes[0].title == "Note" && notes[0].text.contains("Read & write") && notes[0].date != nil)
        precondition(!notes[0].text.lowercased().contains("hidden"))
        reject { try ImportFormat.notes.parse(fixture("bad.enex", enex.replacingOccurrences(of: "xml.evernote.com", with: "example.invalid"))) }
        reject { try ImportFormat.notes.parse(fixture("bad.enex", enex.replacingOccurrences(of: "<en-export>", with: "<!ENTITY row 'invalid'><en-export>"))) }
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><DT><A ADD_DATE='1704153600' HREF="https://example.invalid/a?b=1&amp;c=2">A &amp; B</A>
        <DT><A HREF="javascript:void(0)">Hidden</A></DL>
        """
        let marks = try ImportFormat.bookmarks.parse(fixture("a.html", html))
        precondition(marks.count == 1 && marks[0].title == "A & B" && marks[0].date != nil)
        precondition(marks[0].text.contains("?b=1&c=2"))
        let ics = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:event@schedule.invalid
        DTSTART;TZID=Asia/Shanghai:20240102T080000
        SUMMARY:Project
         meeting
        DESCRIPTION:One\\nTwo
        BEGIN:VALARM
        DESCRIPTION:Hidden
        END:VALARM
        END:VEVENT
        END:VCALENDAR
        """
        let events = try ImportFormat.calendar.parse(fixture("event.ics", ics))
        precondition(events[0].title == "Projectmeeting" && events[0].date?.timeIntervalSince1970 == 1704153600)
        precondition(events[0].text.contains("One\nTwo") && !events[0].text.contains("Hidden"))
        let changed = try ImportFormat.calendar.parse(fixture("updated.ics", ics.replacingOccurrences(of: "Project", with: "Updated")))
        let unrelated = try ImportFormat.calendar.parse(fixture("other.ics", ics.replacingOccurrences(of: "event@", with: "other@")))
        precondition(changed[0].identifier == events[0].identifier && unrelated[0].identifier != events[0].identifier)
        reject { try ImportFormat.calendar.parse(fixture("partial.ics", "BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:Oops")) }
        let vcf = "BEGIN:VCARD\nVERSION:3.0\nFN:Sample\nTEL;TYPE=CELL:123\nPHOTO;ENCODING=b:Hidden\nEND:VCARD"
        let contacts = try ImportFormat.contacts.parse(fixture("contact.vcf", vcf))
        precondition(contacts[0].title == "Sample" && contacts[0].text.contains("123") && !contacts[0].text.contains("Hidden"))
        let loneName = try ImportFormat.contacts.parse(fixture("name.vcf", "BEGIN:VCARD\nFN:Name\nEND:VCARD"))
        precondition(loneName.count == 1 && loneName[0].title == "Name")
        let srt = try ImportFormat.transcript.parse(fixture("captions.srt", "1\n00:00:01,100 --> 00:00:04,500\nHello\nworld\n"))
        precondition(srt[0].text.contains("Hello") && srt[0].text.contains("world") && srt[0].date == nil)
        let vtt = try ImportFormat.transcript.parse(fixture("captions.vtt", "WEBVTT\n\nNOTE Hidden\n\n01:01.200 --> 01:02.200\n<i>Sample</i>"))
        precondition(vtt[0].text.contains("Sample") && !vtt[0].text.contains("Hidden"))
        let health = """
        <?xml version="1.0"?>
        <!DOCTYPE HealthData [<!ELEMENT HealthData ANY><!ELEMENT Record EMPTY>]>
        <HealthData><Me hidden="Hidden"/>
        <Record type="HKQuantityTypeIdentifierStepCount" value="777" unit="count" startDate="2024-01-01 10:00:00 +0800"/>
        <Record type="HKQuantityTypeIdentifierStepCount" sourceName="Hidden" value="12" unit="count" startDate="2024-01-09 09:00:00 +0800"/>
        <Record type="HKQuantityTypeIdentifierStepCount" sourceName="Hidden" value="23" unit="count" startDate="2024-01-09 10:00:00 +0800"/>
        <Record type="HKQuantityTypeIdentifierActiveEnergyBurned" value="88" unit="kcal" startDate="2024-01-10 12:00:00 +0800"/>
        </HealthData>
        """
        let export = try fixture("health.xml", health)
        let steps = try ImportFormat.health.parse(export)
        precondition(steps.count == 1 && steps[0].text.contains("35") && !steps[0].text.contains("Hidden"))
        let energy = try ImportFormat.health.parse(export, healthDays: 1, healthMetrics: [.activeEnergy])
        precondition(energy.count == 1 && energy[0].text.contains("88") && energy[0].identifier != steps[0].identifier)
        let through = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2024, month: 1, day: 1, hour: 12))!
        let older = try ImportFormat.health.parse(export, healthDays: 1, healthThrough: through)
        precondition(older.count == 1 && older[0].text.contains("777"))
        reject { try ImportFormat.health.parse(export, healthDays: 32) }
        reject { try ImportFormat.health.parse(export, healthDays: 1, healthMetrics: []) }
        let scoped = try ImportFormat.health.parse(export, healthDays: 2, healthMetrics: [.steps, .activeEnergy])
        precondition(scoped.count == 2 && scoped.first?.identifier == steps[0].identifier)
        for xml in ["<!DOCTYPE HealthData [<!ENTITY test SYSTEM 'file:///nothing'>]><HealthData>&test;</HealthData>",
                    "<!DOCTYPE HealthData SYSTEM 'https://example.invalid/dtd'><HealthData/>",
                    health.replacingOccurrences(of: "value=\"12\"", with: "value=\"12junk\""), health + "<extra/>"] {
            reject { try ImportFormat.health.parse(fixture("bad.xml", xml)) }
        }
        let link = root.appendingPathComponent("another.xml")
        try fm.createSymbolicLink(at: link, withDestinationURL: export)
        reject { try ImportFormat.health.parse(link) }
        let hard = root.appendingPathComponent("hard.xml")
        try fm.linkItem(at: export, to: hard)
        reject { try ImportFormat.health.parse(hard) }
        reject { try ImportFormat.notes.parse(export) }
        let oversized = try fixture("large.md", String(repeating: "A", count: 512 * 1024 + 1))
        reject { try ImportFormat.notes.parse(oversized) }
        reject { try ImportFormat.table.parse(fixture("large.tsv", "k\tv\n" + String(repeating: "1\t2\n", count: 2001))) }
        print("PASS offline import formats, identity, malformed input, XML isolation and health scope")
    }
}
