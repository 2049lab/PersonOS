import Foundation
import JavaScriptCore

enum LocalPickerCheck {
    // JavaScriptCore has no JXA host. The only Application function available is this fixture.
    private static func run(_ source: LocalPickerSource, fixture: String) -> Data {
        let context = JSContext()!
        let bundle = source == .things ? "com.culturedcode.ThingsMac" : "com.apple.Notes"
        let setup = """
        var forbidden = "", calls = [];
        function metadata(values) {
            return new Proxy(values, {
                get(object, key) {
                    if (Object.hasOwn(object, key)) return object[key];
                    forbidden = String(key);
                    throw Error("Unexpected access to " + forbidden);
                }
            });
        }
        function Application(id) {
            calls.push(id);
            \(fixture)
        }
        """
        let result = context.evaluateScript(setup + "\n" + source.script + "\nrun()")
        precondition(context.exception == nil, context.exception?.toString() ?? "Picker script failed")
        precondition(context.objectForKeyedSubscript("calls").toArray() as? [String] == [bundle])
        precondition(context.objectForKeyedSubscript("forbidden").toString() == "", "Read outside picker metadata")
        precondition(result?.isString == true)
        return Data(result!.toString().utf8)
    }

    private static func reject(_ source: LocalPickerSource, _ data: Data,
                               denied: Bool = false, line: UInt = #line) {
        do {
            _ = try source.decode(data)
            fatalError("Accepted invalid picker output", line: line)
        } catch LocalPickerSource.Failure.denied {
            precondition(denied, "Unexpected automation denial", line: line)
        } catch {
            precondition(!denied, "Automation denial lost", line: line)
        }
    }

    static func run() throws {
        for tag in ["#读书", "Projects/April", "music_2"] { precondition(LocalBearTag.valid(tag)) }
        for tag in ["", "#", "#123", "two words", "a//b", String(repeating: "a", count: 129)] {
            precondition(!LocalBearTag.valid(tag))
        }
        let projects = run(.things, fixture: """
            const projects = ["Project123", "Project456"].map(id =>
                metadata({id: () => id, name: () => "Garden"}));
            return metadata({projects: () => projects});
            """)
        let things = try LocalPickerSource.things.decode(projects)
        precondition(things.count == 2 && Set(things.map(\.id)) == ["Project123", "Project456"])
        precondition(things.allSatisfy { $0.name == "Garden" })
        reject(.things, run(.things, fixture: """
            let count = 0;
            return metadata({projects: () => [metadata({id: () => "Project" + count++, name: () => "Moved"})]});
            """))

        let folders = run(.notes, fixture: """
            const account = metadata({id: () => "x-coredata://Fixture/ICAccount/p1", name: () => "Example"});
            function folder(number, parent, shared) {
                return metadata({
                    id: () => "x-coredata://Fixture/ICFolder/p" + number,
                    name: () => "Garden", shared: () => shared, container: () => parent
                });
            }
            const root = folder(1, account, false);
            const shared = folder(2, account, true);
            return metadata({accounts: () => [account], folders: () =>
                [root, shared, folder(3, shared, false), folder(4, root, false)]});
            """)
        let notes = try LocalPickerSource.notes.decode(folders)
        precondition(notes.count == 2 && Set(notes.map(\.id)) == [
            "x-coredata://Fixture/ICFolder/p1", "x-coredata://Fixture/ICFolder/p4"
        ])
        precondition(Set(notes.map(\.name)) == ["Example / Garden", "Example / Garden / Garden"])

        for source in [LocalPickerSource.things, .notes] {
            let denied = run(source, fixture: "throw Object.assign(new Error('Denied'), {errorNumber: -1743});")
            reject(source, denied, denied: true)
            let id = source == .things ? "Project123" : "x-coredata://Fixture/ICFolder/p1"
            let duplicate = #"{"id":"\#(id)","name":"Garden"}"#
            reject(source, Data(#"{"items":[\#(duplicate),\#(duplicate)]}"#.utf8))
            reject(source, Data(#"{"items":[{"id":"\#(id)","name":" "}]}"#.utf8))
            reject(source, Data(#"{"items":[{"id":"bad id","name":"Garden"}]}"#.utf8))
            reject(source, Data(#"{"items":[{"name":"Missing ID"}]}"#.utf8))
            reject(source, Data("not JSON".utf8))
            let empty = try source.decode(Data(#"{"items":[]}"#.utf8))
            precondition(empty.isEmpty)
        }
        print("PASS  Local picker metadata, duplicate project names, private folders and denied automation")
    }
}
