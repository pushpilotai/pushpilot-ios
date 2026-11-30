import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

/// A JSON value inside a live activity: layouts and field values travel as plain JSON.
public enum LiveJSON: Codable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([LiveJSON])
    case object([String: LiveJSON])

    /// Decodes whichever JSON type is present.
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([LiveJSON].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: LiveJSON].self))
        }
    }

    /// Encodes the wrapped value as plain JSON.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// The value under `key` of an object, or nil.
    public subscript(key: String) -> LiveJSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    /// The text of a string, or nil.
    public var string: String? { if case .string(let v) = self { return v } else { return nil } }
    /// The value of a number, or nil.
    public var number: Double? { if case .number(let v) = self { return v } else { return nil } }
    /// The items of an array, or an empty list.
    public var items: [LiveJSON] { if case .array(let v) = self { return v } else { return [] } }
}

/// One field a layout binds to: `kind` is `text`, `number` or `time` (Unix seconds on the device).
public struct LiveField: Codable, Hashable {
    public let name: String
    public let kind: String
}

/// The state shared by every step: `title` and the named field values (LIVE.md "Contract").
public struct LiveState: Codable, Hashable {
    public var title: String
    public var fields: [String: LiveJSON]
    /// When the activity ended, in Unix seconds; only on an end that keeps the card on screen.
    public var endedAt: Double?

    enum CodingKeys: String, CodingKey {
        case title, fields, endedAt = "ended_at"
    }

    /// A state; used by previews and tests.
    public init(title: String, fields: [String: LiveJSON] = [:], endedAt: Double? = nil) {
        self.title = title
        self.fields = fields
        self.endedAt = endedAt
    }
}

#if canImport(ActivityKit)
/// The attributes of every PushPilot live activity, started by push with `attributes-type`
/// `PushPilotLiveAttributes`. The widget draws `layout` from `ContentState`; customers rarely
/// need this type, except to write their own SwiftUI for it.
@available(iOS 16.1, *)
public struct PushPilotLiveAttributes: ActivityAttributes {
    public typealias ContentState = LiveState

    /// PushPilot's activity id.
    public let activityId: String
    /// The start step's id: taps and live events are recorded against it.
    public let notificationId: String
    public let name: String?
    /// The link a tap opens.
    public let url: String?
    /// `#RRGGBB`.
    public let accent: String?
    public let fields: [LiveField]
    public let layout: LiveJSON
    /// The compact `z` the activity arrived with (contract version 3), written back unchanged:
    /// ActivityKit re-encodes attributes and counts their size against Apple's 4 KB limit.
    private let z: String?

    enum CodingKeys: String, CodingKey {
        case activityId = "activity_id", notificationId = "notification_id", name, url, accent, fields, layout, z
    }

    /// Decodes the compact form (`z`) or the older one (`fields` and `layout`); a broken `z` throws
    /// like any malformed attributes, so iOS does not start the activity.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activityId = try c.decode(String.self, forKey: .activityId)
        notificationId = try c.decode(String.self, forKey: .notificationId)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        z = try c.decodeIfPresent(String.self, forKey: .z)
        if let z {
            do {
                (fields, layout) = try LiveCompact.decode(z)
            } catch {
                throw DecodingError.dataCorruptedError(forKey: .z, in: c, debugDescription: "Unreadable compact attributes: \(error)")
            }
        } else {
            fields = try c.decode([LiveField].self, forKey: .fields)
            layout = try c.decode(LiveJSON.self, forKey: .layout)
        }
    }

    /// Encodes `z` when the activity arrived compact, else `fields` and `layout` as before.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(activityId, forKey: .activityId)
        try c.encode(notificationId, forKey: .notificationId)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(url, forKey: .url)
        try c.encodeIfPresent(accent, forKey: .accent)
        if let z {
            try c.encode(z, forKey: .z)
        } else {
            try c.encode(fields, forKey: .fields)
            try c.encode(layout, forKey: .layout)
        }
    }

    /// Attributes for a preview or a test.
    public init(activityId: String, notificationId: String, name: String? = nil, url: String? = nil, accent: String? = nil,
                fields: [LiveField], layout: LiveJSON) {
        self.activityId = activityId
        self.notificationId = notificationId
        self.name = name
        self.url = url
        self.accent = accent
        self.fields = fields
        self.layout = layout
        self.z = nil
    }
}
#endif

/// The compact start format (LIVE.md "Compact start format (contract version 3)").
enum LiveCompact {
    /// The inflated `z`: `fields` with long keys, `layout` with short ones.
    private struct Blob: Decodable {
        let fields: [LiveField]
        let layout: LiveJSON
    }

    /// Short code to long key, and short code to long block type.
    private static let longKeys = Dictionary(uniqueKeysWithValues: LiveKeys.keys.map { ($1, $0) })
    private static let longTypes = Dictionary(uniqueKeysWithValues: LiveKeys.types.map { ($1, $0) })

    /// Reads `z`: base64, then raw deflate, then JSON, then the layout's keys expanded.
    static func decode(_ z: String) throws -> ([LiveField], LiveJSON) {
        guard let packed = Data(base64Encoded: z) else { throw CocoaError(.coderReadCorrupt) }
        // Foundation's `.zlib` is raw deflate (RFC 1951), with no zlib header, as the contract sends.
        let text = try (packed as NSData).decompressed(using: .zlib) as Data
        let blob = try JSONDecoder().decode(Blob.self, from: text)
        return (blob.fields, expand(blob.layout))
    }

    /// Expands short keys and `type` values to long ones; unknown ones pass through, and the
    /// names directly under `defs` and an object `colors` stay as the user wrote them.
    static func expand(_ value: LiveJSON) -> LiveJSON {
        switch value {
        case .array(let items):
            return .array(items.map(expand))
        case .object(let object):
            var out: [String: LiveJSON] = [:]
            for (short, child) in object {
                let key = longKeys[short] ?? short
                switch child {
                case .object(let names) where LiveKeys.keepNamesUnder.contains(key):
                    out[key] = .object(names.mapValues(expand))
                case .string(let type) where key == "type":
                    out[key] = .string(longTypes[type] ?? type)
                default:
                    out[key] = expand(child)
                }
            }
            return .object(out)
        default:
            return value
        }
    }
}
