import Foundation
import Testing
import DocmostKit
@testable import Diderot

/// Engine events are decoded in one pass, straight into the app's types.
struct WebDocumentEngineTests {
    /// The same node as the route through `JSONSerialization`, `JSONValue` and `PMNode(json:)`.
    @Test func documentEventDecodesLikeTheJSONValueRoute() throws {
        let document = #"""
            {"type": "doc", "content": [
                {"type": "heading", "attrs": {"id": "h1", "textAlign": null, "level": 2}, "content": [
                    {"type": "text", "text": "Titel ✓", "marks": [{"type": "bold"}, {"type": "link", "attrs": {"href": "https://example.com/a?b=1"}}]}
                ]},
                {"type": "taskList", "content": [{"type": "taskItem", "attrs": {"checked": true}, "content": [{"type": "paragraph", "attrs": {"indent": 0}}]}]},
                {"type": "table", "content": [{"type": "tableRow", "content": [{"type": "tableCell", "attrs": {"colwidth": [120, 80.5], "background": null}}]}]}
            ]}
            """#
        let event = try JSONDecoder().decode(EngineEvent.self, from: Data(#"{"type": "document", "document": \#(document)}"#.utf8))
        let object = try JSONSerialization.jsonObject(with: Data(document.utf8))
        let value = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: object))
        let decoded = try #require(event.document)

        #expect(decoded == PMNode(json: value))
    }

    /// The page the app reads after Return and the engine's event with the same page are decoded once: a long page stood
    /// still twice. A changed page is decoded, and an event of another kind is no page.
    @Test func aPageReadAndSentIsDecodedOnce() throws {
        func page(_ text: String) -> String {
            #"{"type":"doc","content":[{"type":"paragraph","attrs":{"indent":0},"content":[{"type":"text","text":"\#(text)"}]}]}"#
        }
        func event(_ page: String) -> Data { Data(#"{"type":"document","document":\#(page)}"#.utf8) }
        var decoder = PageDecoder()
        let read = decoder.page(from: Data(page("Eins").utf8)), sent = decoder.page(fromEvent: event(page("Eins")))
        #expect(read?.plainText == "Eins" && sent == read)
        #expect(decoder.count == 1)
        let changed = decoder.page(fromEvent: event(page("Zwei"))), changedRead = decoder.page(from: Data(page("Zwei").utf8))
        #expect(changed?.plainText == "Zwei" && changedRead == changed)
        #expect(decoder.count == 2)
        let others = [decoder.page(fromEvent: Data(#"{"type":"synced","synced":true}"#.utf8)), decoder.page(fromEvent: event("null"))]
        #expect(others == [nil, nil])
    }

    /// The web client's entries carry only a name: they no longer empty the list. Each user shows once, a web tab of
    /// someone already shown from the app or of the signed-in user not at all.
    @Test func participantsIncludeWebEntries() throws {
        func participants(_ list: String) throws -> [EngineParticipant] {
            let entries = try JSONDecoder().decode(EngineEvent.self, from: Data(#"{"type": "awareness", "participants": \#(list)}"#.utf8)).participants?.list
            return EngineParticipant.merge(entries ?? [], myId: "me", myName: "Ich")
        }
        let ann = ##"{"id": "u1", "name": "Ann", "avatarUrl": "a.png", "color": "#0a84ff"}"##
        let ben = ##"{"name": "Ben", "color": "#958DF1"}"##
        let annWeb = ##"{"name": "Ann", "color": "#F98181"}"##
        let myApp = ##"{"id": "me", "name": "Ich", "avatarUrl": "", "color": "#0a84ff"}"##
        let myWeb = ##"{"name": "Ich", "color": "#FBBC88"}"##

        #expect(try participants("[\(ben), \(ann), \(ben), \(annWeb), \(myApp), \(myWeb)]") == [
            EngineParticipant(id: "u1", name: "Ann", avatarUrl: "a.png"),
            EngineParticipant(id: "web:Ben", name: "Ben", avatarUrl: nil),
        ])
    }

    /// An entry that doesn't read (a number for a name, no object at all) is left out; it emptied the whole list (code
    /// review R37).
    @Test func oneBadEntryKeepsTheOthers() throws {
        let list = ##"[{"id": "u1", "name": "Ann"}, {"id": "u2", "name": 5}, "x", {"id": "u3", "name": "Cem"}]"##
        let entries = try JSONDecoder().decode(EngineEvent.self, from: Data(#"{"type": "awareness", "participants": \#(list)}"#.utf8)).participants?.list
        #expect(entries?.map(\.id) == ["u1", "u3"])
    }

    /// A block without an id is found by position and carries its type, so the engine refuses another kind of block
    /// a collaborator moved there meanwhile. A block with an id needs no type; it carries where the app saw it, which
    /// tells it apart from a block that shares its id (a synced block unsynced on the web) but isn't part of its identity.
    @Test func positionTargetCarriesTheBlockType() throws {
        let code = try #require(PMNode(json: JSONDecoder().decode(JSONValue.self, from: Data(#"{"type": "codeBlock"}"#.utf8))))
        let heading = try #require(PMNode(json: JSONDecoder().decode(JSONValue.self, from: Data(#"{"type": "heading", "attrs": {"id": "h1"}}"#.utf8))))

        #expect(NSDictionary(dictionary: NodeRef(path: [2, 0], node: code).target.jsObject) == ["path": [2, 0], "type": "codeBlock"])
        #expect(NSDictionary(dictionary: NodeRef(path: [1], node: heading).target.jsObject) == ["id": "h1", "path": [1]])
        #expect(NSDictionary(dictionary: BlockTarget.path([3]).jsObject) == ["path": [3]])
        #expect(NodeRef(path: [1], node: heading).target == .id("h1"))
        #expect(Set([BlockTarget.id("h1", path: [1]), .id("h1", path: [4])]).count == 1)
    }
}
