import SwiftUI
import XCTest
@testable import PushPilotLive

/// A card kept on screen after its activity ended: its timers and timed progress stop at `ended_at`.
@available(iOS 16.1, *)
final class LiveEndedTests: XCTestCase {
    private let now = Date().timeIntervalSince1970

    /// A block as JSON from a literal.
    private func json(_ text: String) -> LiveJSON { try! JSONDecoder().decode(LiveJSON.self, from: Data(text.utf8)) }

    /// Content with a past `a` and a future `b`, ended at `endedAt` or still running.
    private func content(_ endedAt: Double?) -> LiveContent {
        LiveContent(state: LiveState(title: "T", fields: ["a": .number(now - 100), "b": .number(now + 1000)], endedAt: endedAt),
                    fields: [], accent: nil, appGroup: nil)
    }

    /// The pixels of a block drawn now.
    @MainActor
    private func drawn(_ block: String, _ endedAt: Double?) -> Data? {
        let view = PushPilotLiveBlock(json(block), content: content(endedAt)).frame(width: 160, height: 60)
        return ImageRenderer(content: view).cgImage?.dataProvider?.data as Data?
    }

    /// `ended_at` is read from the server's state, and a state without one (every other push) is as before.
    func testStateReadsEndedAt() throws {
        let ended = try JSONDecoder().decode(LiveState.self, from: Data(##"{"title":"T","fields":{},"ended_at":1800000000}"##.utf8))
        XCTAssertEqual(ended.endedAt, 1_800_000_000)
        XCTAssertEqual(try JSONDecoder().decode(LiveState.self, from: JSONEncoder().encode(ended)), ended)
        let running = try JSONDecoder().decode(LiveState.self, from: Data(##"{"title":"T","fields":{}}"##.utf8))
        XCTAssertNil(running.endedAt)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(running), as: UTF8.self).contains("ended_at"))
    }

    /// What a stopped timer shows: the time left or passed at the end, never less than nothing.
    func testStoppedTimerLength() {
        let end = Date(timeIntervalSince1970: 1000)
        /// The seconds a timer to or from `date` shows.
        func length(_ date: Double, up: Bool) -> TimeInterval {
            let r = LiveContent.stopped(at: end, Date(timeIntervalSince1970: date), up: up)
            return r.upperBound.timeIntervalSince(r.lowerBound)
        }
        XCTAssertEqual(length(1300, up: false), 300)
        XCTAssertEqual(length(900, up: false), 0)
        XCTAssertEqual(length(900, up: true), 100)
        XCTAssertEqual(length(1300, up: true), 0)
    }

    /// Every self-running piece moves while the activity runs and is the same picture later once it ended.
    @MainActor
    func testEndedPiecesDoNotMove() throws {
        let moving = [
            ##"{"type": "timer", "field": "b"}"##,
            ##"{"type": "timer", "field": "a", "mode": "up"}"##,
            ##"{"type": "timer", "field": "b", "format": "seconds"}"##,
        ]
        let still = moving + [
            ##"{"type": "timer", "field": "a", "mode": "up", "format": "minutes"}"##,
            ##"{"type": "timer", "field": "a"}"##,
            ##"{"type": "timer", "field": "b", "mode": "up"}"##,
            ##"{"type": "progress", "from": "a", "to": "b"}"##,
            ##"{"type": "arc", "w": 50, "h": 50, "from": "a", "to": "b", "color": "#00ff00"}"##,
        ]
        let running = moving.map { drawn($0, nil) }, ended = still.map { drawn($0, now - 10) }
        Thread.sleep(forTimeInterval: 2.1)
        for (i, block) in moving.enumerated() { XCTAssertNotEqual(running[i], drawn(block, nil), "does not run: \(block)") }
        for (i, block) in still.enumerated() {
            XCTAssertNotNil(ended[i], block)
            XCTAssertEqual(ended[i], drawn(block, now - 10), "still runs: \(block)")
        }
    }

    /// A stopped timer takes the same room as the running one, so nothing beside it moves.
    @MainActor
    func testStoppedTimerKeepsItsRoom() {
        for format in ["clock", "seconds", "minutes", "hours"] {
            let block = json(##"{"type": "row", "items": [{"type": "timer", "field": "b", "format": "\##(format)"}, {"type": "icon", "name": "star"}]}"##)
            /// The size of the row when 300 points wide are offered.
            func size(_ endedAt: Double?) -> CGSize? {
                // Far enough from a round number that the running text has as many digits.
                let state = LiveState(title: "T", fields: ["b": .number(now + 2030)], endedAt: endedAt)
                let renderer = ImageRenderer(content: PushPilotLiveBlock(block, content: LiveContent(state: state, fields: [], accent: nil, appGroup: nil)))
                renderer.proposedSize = ProposedViewSize(width: 300, height: 60)
                return renderer.cgImage.map { CGSize(width: $0.width, height: $0.height) }
            }
            XCTAssertEqual(size(nil), size(now), format)
        }
    }

    /// A stopped bar shows how far it was at the end, not now.
    func testProgressStopsAtTheEnd() {
        let bar = json(##"{"type": "progress", "from": "a", "to": "b"}"##)
        let c = content(now - 100 + 550)
        XCTAssertEqual(c.fraction(bar, now: c.endedAt!), 0.5, accuracy: 0.001)
    }
}
