import XCTest
import PushPilotLive

/// The compact start format (LIVE.md "Compact start format (contract version 3)"). The vectors are
/// copied unchanged from docs/first-party-push/live-compact-vectors.json in the PushPilot repository.
@available(iOS 16.1, *)
final class LiveCompactTests: XCTestCase {
    /// One vector: the long form a decoder must produce from `z`.
    struct Vector: Decodable {
        let name: String
        let long: Long
        let z: String
    }

    /// `{fields, layout}` with long keys.
    struct Long: Decodable {
        let fields: [LiveField]
        let layout: LiveJSON
    }

    /// The four vectors from the resource file.
    func vectors() throws -> [Vector] {
        struct File: Decodable { let vectors: [Vector] }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "live-compact-vectors", withExtension: "json"))
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).vectors
    }

    /// A compact start's `attributes` as the server sends them: no `name`, no `fields` or `layout`.
    func compact(_ z: String) -> Data {
        Data(##"{"activity_id":"a1","notification_id":"s1","url":"myapp://m/7","accent":"#D2122E","z":"\##(z)"}"##.utf8)
    }

    /// `z` for a short-keyed JSON text, made the way the server does: raw deflate, then base64.
    func pack(_ shortJSON: String) throws -> String {
        try (Data(shortJSON.utf8) as NSData).compressed(using: .zlib).base64EncodedString()
    }

    /// Decodes attributes the way ActivityKit does: default `JSONDecoder`.
    func decode(_ data: Data) throws -> PushPilotLiveAttributes {
        try JSONDecoder().decode(PushPilotLiveAttributes.self, from: data)
    }

    /// Each vector's `z` decodes to exactly its long form.
    func testVectorsDecodeToTheLongForm() throws {
        let vectors = try vectors()
        XCTAssertEqual(vectors.map(\.name), ["tiny", "ride", "drive_thru", "mystery_drop"])
        for v in vectors {
            let a = try decode(compact(v.z))
            XCTAssertEqual(a.fields, v.long.fields, v.name)
            XCTAssertEqual(a.layout, v.long.layout, v.name)
            XCTAssertEqual([a.activityId, a.notificationId, a.url, a.accent], ["a1", "s1", "myapp://m/7", "#D2122E"])
            XCTAssertNil(a.name)
        }
    }

    /// The older form still decodes, with or without `name`, and re-encodes without `z`.
    func testOldFormStillDecodes() throws {
        let layout = #"{"lock":{"type":"text","text":"{{title}}"}}"#
        for name in [#""name":"Ride","#, ""] {
            let json = #"{"activity_id":"a1","notification_id":"s1",\#(name)"fields":[{"name":"eta","kind":"time"}],"layout":\#(layout)}"#
            let a = try decode(Data(json.utf8))
            XCTAssertEqual(a.fields, [try JSONDecoder().decode(LiveField.self, from: Data(#"{"name":"eta","kind":"time"}"#.utf8))])
            XCTAssertEqual(a.layout, try JSONDecoder().decode(LiveJSON.self, from: Data(layout.utf8)))
            XCTAssertEqual(a.name, name.isEmpty ? nil : "Ride")
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
            XCTAssertNil(encoded["z"])
            XCTAssertEqual(try decode(JSONEncoder().encode(a)).layout, a.layout)
        }
    }

    /// Compact attributes survive encode then decode with `z` unchanged, at a fraction of the expanded size.
    func testCompactRoundTripKeepsZ() throws {
        for v in try vectors() where v.name != "tiny" {
            let a = try decode(compact(v.z))
            let encoded = try JSONEncoder().encode(a)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(object["z"] as? String, v.z, v.name)
            XCTAssertNil(object["fields"])
            XCTAssertNil(object["layout"])
            let again = try decode(encoded)
            XCTAssertEqual(again.layout, v.long.layout, v.name)
            XCTAssertEqual(again.fields, v.long.fields, v.name)
            let expanded = try JSONEncoder().encode(PushPilotLiveAttributes(activityId: "a1", notificationId: "s1", url: "myapp://m/7",
                                                                           accent: "#D2122E", fields: a.fields, layout: a.layout))
            XCTAssertLessThan(encoded.count * 2, expanded.count, "\(v.name): \(encoded.count) vs \(expanded.count)")
        }
    }

    /// A `z` that is not base64, not deflate, cut short, not JSON or missing `layout` fails decoding; nothing crashes.
    func testBrokenZFailsDecoding() throws {
        let ride = try XCTUnwrap(vectors().first { $0.name == "ride" }).z
        let broken = ["not base64!", "", "aGVsbG8gd29ybGQ=", String(ride.dropLast(8)),
                      try pack("{not json"), try pack(#"{"fields":[]}"#), try pack(#"{"fields":"x","layout":{}}"#)]
        for z in broken {
            XCTAssertThrowsError(try decode(compact(z)), z) { error in
                guard case DecodingError.dataCorrupted = error else { return XCTFail("\(z): \(error)") }
            }
        }
    }

    /// Unknown keys and types pass through; names under `defs` and an object `colors` are kept, their
    /// values still expanded; a `colors` list and string values other than `type` are untouched.
    func testUnknownKeysPassAndUserNamesStay() throws {
        let short = #"""
        {"fields":[{"name":"eta","kind":"time","max":5}],"layout":{
         "K":{"a":"c","g":[
           {"a":"e","n":"pin","B":{"a":"#FF0000","K":"accent","S":"primary"},"w":10,"h":4,"d":"M0 0"},
           {"a":"m","B":["accent","#000000"]},
           {"a":"a","t":"J","new_key":{"a":"zz","e":"x"}}]},
         "S":{"pin":{"a":"k","y":"pin"},"a":{"a":"a","e":"hi"},"colors":{"a":"q","e":"new"}}}}
        """#
        let long = #"""
        {"lock":{"type":"column","items":[
           {"type":"use","ref":"pin","colors":{"a":"#FF0000","K":"accent","S":"primary"},"w":10,"h":4,"d":"M0 0"},
           {"type":"arc","colors":["accent","#000000"]},
           {"type":"text","align":"J","new_key":{"type":"zz","text":"x"}}]},
         "defs":{"pin":{"type":"icon","name":"pin"},"a":{"type":"text","text":"hi"},"colors":{"type":"badge","text":"new"}}}
        """#
        let a = try decode(compact(pack(short)))
        XCTAssertEqual(a.layout, try JSONDecoder().decode(LiveJSON.self, from: Data(long.utf8)))
        XCTAssertEqual(a.fields.map(\.name), ["eta"])
    }
}
