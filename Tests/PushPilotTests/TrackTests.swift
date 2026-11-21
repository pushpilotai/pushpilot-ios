import XCTest
@testable import PushPilot

/// Custom events (`PushPilot.track`): queued, batched to `/track/`, retried with the same keys.
final class TrackTests: XCTestCase {
    let storage = FakeStorage()
    let network = FakeNetwork()
    let clock = FakeClock()
    let device = FakeDevice()
    let base = "https://pushpilot.ai/api/sdk/v1"

    /// An engine on the fakes with jitter fixed at 1, so backoff delays are exact.
    func makeEngine() throws -> Engine {
        try Engine(sdkKey: "pk_test", baseUrl: PushPilot.defaultBaseUrl, storage: storage, network: network,
                   clock: clock, device: device, jitter: { 1 })
    }

    /// Runs the coalescing delay so the pending send goes out.
    func tick() { clock.advance(Engine.coalesceDelay) }

    /// An engine whose installation is registered, with no open requests.
    func registeredEngine() throws -> Engine {
        let engine = try makeEngine()
        engine.setPushToken(tok1)
        tick()
        network.reply()
        return engine
    }

    /// The events array of a request.
    func events(_ call: FakeNetwork.Call) -> [[String: JSONValue]] {
        guard case .array(let list)? = call.body["events"] else { return [] }
        return list.compactMap { if case .object(let event) = $0 { return event } else { return nil } }
    }

    /// The idempotency key of a request's first event.
    func firstKey(_ call: FakeNetwork.Call) -> JSONValue? { events(call).first?["idempotency_key"] }

    /// An event carries its name, the supported properties, an RFC 3339 time and a UUID key; bad names are ignored.
    func testEventsCarryNameKnownPropertiesTimeAndKey() throws {
        let engine = try registeredEngine()
        engine.trackEvent("order_placed", properties: ["value": 499.5, "sku": "A1", "paid": true, "count": 2,
                                                       "items": [1], "when": Date(), "none": nil])
        engine.trackEvent("Bad Name", properties: [:])
        engine.trackEvent("order_placed\n", properties: [:])
        engine.trackEvent(String(repeating: "a", count: 41), properties: [:])
        tick()
        let call = try XCTUnwrap(network.open.first)
        XCTAssertEqual(call.url, "\(base)/track/")
        XCTAssertEqual(call.sdkKey, "pk_test")
        XCTAssertEqual(call.body["installation_id"], .string(engine.installationId))
        let sent = events(call)
        XCTAssertEqual(sent.count, 1)
        let event = try XCTUnwrap(sent.first)
        XCTAssertEqual(event["name"], .string("order_placed"))
        XCTAssertEqual(event["properties"], .object(["value": .number(499.5), "sku": .string("A1"),
                                                     "paid": .bool(true), "count": .number(2)]))
        XCTAssertEqual(event["occurred_at"], .string(ISO8601DateFormatter().string(from: clock.now - Engine.coalesceDelay)))
        guard case .string(let key)? = event["idempotency_key"] else { return XCTFail("no idempotency key") }
        XCTAssertNotNil(UUID(uuidString: key))
        network.reply(json: #"{"accepted":1,"warnings":["property sku is not declared"]}"#)
        XCTAssertEqual(engine.state.customEvents, [])
        XCTAssertTrue(network.open.isEmpty, "unchanged state after the events: no sync")
    }

    /// 5xx keeps the batch and retries it with the same key; another 4xx drops it.
    func testFailedBatchRetriesWithTheSameKeysAndRejectedBatchIsDropped() throws {
        let engine = try registeredEngine()
        engine.trackEvent("viewed", properties: [:])
        tick()
        network.reply(503)
        XCTAssertEqual(engine.state.customEvents?.count, 1, "kept while retrying")
        clock.advance(1)
        network.fail()
        clock.advance(2)
        let calls = network.all.filter { $0.url == "\(base)/track/" }
        XCTAssertEqual(calls.count, 3)
        XCTAssertNotNil(firstKey(calls[0]))
        XCTAssertTrue(calls.allSatisfy { firstKey($0) == firstKey(calls[0]) }, "same idempotency key on every retry")
        network.reply(400)
        XCTAssertEqual(engine.state.customEvents, [])
        XCTAssertTrue(network.open.isEmpty)
    }

    /// Delivery and click events go first, then custom events in batches of 100.
    func testBatchesOfAHundredAfterDeliveryEvents() throws {
        let engine = try registeredEngine()
        engine.trackClick(notificationId: "n-1", buttonId: nil)
        for i in 0..<150 { engine.trackEvent("viewed", properties: ["i": i]) }
        tick()
        var paths: [String] = [], sizes: [Int] = []
        while let call = network.open.first {
            paths.append(call.url.replacingOccurrences(of: base, with: ""))
            if call.url.hasSuffix("/track/") { sizes.append(events(call).count) }
            network.reply(json: #"{"accepted":1,"warnings":[]}"#)
        }
        XCTAssertEqual(paths, ["/events/", "/track/", "/track/"])
        XCTAssertEqual(sizes, [100, 50])
        XCTAssertEqual(engine.state.customEvents, [])
    }

    /// Events tracked before the first register wait for it, so the server knows the installation.
    func testEventsWaitForTheFirstRegister() throws {
        let engine = try makeEngine()
        engine.trackEvent("app_opened", properties: [:])
        tick()
        XCTAssertEqual(network.open.first?.url, "\(base)/register/")
        network.reply()
        tick()
        let call = try XCTUnwrap(network.open.first)
        XCTAssertEqual(call.url, "\(base)/track/")
        XCTAssertEqual(call.body["installation_id"], .string(engine.installationId))
    }

    /// The queue keeps the newest events up to the cap, survives a restart, and `forget` clears it.
    func testQueueIsCappedPersistedAndClearedByForget() throws {
        let engine = try registeredEngine()
        for i in 0..<(Engine.maxQueuedEvents + 20) { engine.trackEvent("viewed", properties: ["i": i]) }
        XCTAssertEqual(engine.state.customEvents?.count, Engine.maxQueuedEvents)
        XCTAssertEqual(engine.state.customEvents?.first?["properties"], .object(["i": .number(20)]))
        XCTAssertEqual(try makeEngine().state.customEvents?.count, Engine.maxQueuedEvents)
        engine.forget()
        XCTAssertNil(engine.state.customEvents)
        XCTAssertNil(storage.state?.customEvents)
    }
}
