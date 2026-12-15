import Foundation
import Synchronization
import Testing

@testable import PulseExporterCore

@Suite("Delivery worker")
struct DeliveryWorkerTests {
    let clock = TestClock()
    let dest = testDestination.fingerprint

    struct Harness {
        let store: EventStore
        let worker: DeliveryWorker
        let transport: MockTransport
        let sleeper: ClockSleeper
        let network: NetworkSwitch
        let endpoint: EndpointBox
    }

    func harness(
        _ transport: MockTransport, network: NetworkSwitch = NetworkSwitch(), endpoint: EndpointBox = EndpointBox(),
        paused: Bool = false
    ) throws -> Harness {
        let (store, _) = try makeStore(clock)
        let sleeper = ClockSleeper(clock)
        let worker = DeliveryWorker(
            store: store, transport: transport, time: clock, sleeper: sleeper, random: { 0.5 },
            networkAvailable: { network.available }, endpoint: { endpoint.resolution })
        return Harness(store: store, worker: worker, transport: transport, sleeper: sleeper, network: network, endpoint: endpoint)
    }

    func enqueue(_ h: Harness, _ count: Int, start: Date? = nil) async throws -> [TelemetryEvent] {
        var out: [TelemetryEvent] = []
        let t0 = start ?? clock.now()
        for i in 0..<count {
            out.append(try await h.store.enqueue(makeEvent(occurredAt: t0.addingTimeInterval(Double(i))), destination: dest))
        }
        return out
    }

    func pending(_ h: Harness) async throws -> Int { try await h.store.stats(destination: dest).pendingCount }

    @Test func deliversOneAtATimeOldestFirstAndRemovesOnlyAfterSuccess() async throws {
        let transport = MockTransport(latency: .milliseconds(5)) { _, i in created(seq: Int64(i + 1)) }
        let h = try harness(transport)
        let events = try await enqueue(h, 6)
        await h.worker.start(paused: false)
        await h.worker.wake(.newEvent)
        try await eventually("queue drained") { try await pending(h) == 0 }
        #expect(transport.maxInFlight == 1)
        #expect(transport.sent.map(\.request.eventId) == events.map(\.id))
        #expect(transport.sent.allSatisfy { $0.credential == testCredential })
        #expect(try await h.store.counters()[.delivered] == 6)
        let status = await h.worker.status
        #expect(status.sessionDelivered == 6)
        #expect(status.phase == .idle)
        await h.worker.stop()
    }

    @Test func transientFailuresRetryWithSameIdAndBody() async throws {
        let transport = MockTransport { _, i in
            i < 2 ? .success(TransportResponse(status: 503)) : created()
        }
        let h = try harness(transport)
        let event = try #require(try await enqueue(h, 1).first)
        await h.worker.start(paused: false)
        try await eventually("delivered after retries") { try await pending(h) == 0 }
        let sent = transport.sent
        #expect(sent.count == 3)
        #expect(Set(sent.map(\.request.eventId)) == [event.id])
        #expect(Set(sent.map(\.request.body)).count == 1, "identical bytes on every retry")
        #expect(Set(sent.compactMap { $0.request.headers["Idempotency-Key"] }) == [PulseEventAdapter.idempotencyKey(event.id)])
        let wire = try #require(sent.last?.request.wireJSON)
        #expect(wire["occurred_at"] as? String == WireTime.format(event.occurredAt), "original timestamp preserved")
        #expect(try await h.store.counters()[.retried] == 2)
        // Backoff 2 s then 4 s with jitter 0.5 → 1.5 s, 3 s.
        #expect(h.sleeper.durations.contains(.milliseconds(1500)))
        #expect(h.sleeper.durations.contains(.milliseconds(3000)))
        await h.worker.stop()
    }

    @Test func honoursRetryAfterOn429() async throws {
        let transport = MockTransport { _, i in
            i == 0 ? .success(TransportResponse(status: 429, headers: ["retry-after": "120"], body: Data("rate limited".utf8))) : created()
        }
        let h = try harness(transport)
        _ = try await enqueue(h, 1)
        await h.worker.start(paused: false)
        try await eventually { try await pending(h) == 0 }
        #expect(h.sleeper.durations.contains(.seconds(120)))
        await h.worker.stop()
    }

    @Test func backoffIsBoundedAndNeverZero() {
        let policy = BackoffPolicy()
        #expect(policy.delay(attempt: 1, random: 0) == 1)
        #expect(policy.delay(attempt: 1, random: 1) == 2)
        #expect(policy.delay(attempt: 50, random: 1) == policy.cap)
        #expect(policy.delay(attempt: 50, random: 0) == policy.cap / 2)
        #expect(policy.delay(attempt: 1, retryAfter: 10_000, random: 0) == policy.maxRetryAfter)
        #expect(policy.delay(attempt: 3, retryAfter: 0, random: 0) == 4)
    }

    @Test func retryAfterParsesSecondsAndHTTPDates() {
        let now = Date(timeIntervalSince1970: 1_797_356_701)
        #expect(ResponseClassifier.retryAfter("7", now: now) == 7)
        #expect(ResponseClassifier.retryAfter("Tue, 15 Dec 2026 17:46:01 GMT", now: now) == 60)
        #expect(ResponseClassifier.retryAfter("garbage", now: now) == nil)
        #expect(ResponseClassifier.retryAfter("-5", now: now) == nil)
    }

    @Test func unauthorizedBlocksImmediatelyWithoutRetrying() async throws {
        let transport = MockTransport.always(401, headers: ["content-type": "application/problem+json"], body: #"{"title":"Unauthorized","status":401,"detail":"invalid or missing bearer token"}"#)
        let h = try harness(transport)
        _ = try await enqueue(h, 3)
        await h.worker.start(paused: false)
        try await eventually("blocked") {
            if case .blocked(.authenticationRejected) = await h.worker.status.phase { return true }
            return false
        }
        // Give it a chance to (wrongly) retry.
        await h.worker.wake(.newEvent)
        await h.worker.wake(.foreground)
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.sent.count == 1, "a 401 must never be retried automatically (Pulse bans after 5)")
        #expect(try await pending(h) == 3, "nothing removed")
        let message = await h.worker.status.lastError ?? ""
        #expect(message.contains("401"))
        #expect(!message.contains("SECRET"))

        // Manual resume with unchanged credentials is refused during the cooldown…
        #expect(await h.worker.resumeAfterBlock(credentialsChanged: false) == false)
        // …but allowed after new credentials.
        #expect(await h.worker.resumeAfterBlock(credentialsChanged: true))
        await h.worker.stop()
    }

    @Test func forbiddenAndNotFoundBlockDelivery() async throws {
        for (status, check) in [(403, "403"), (404, "404")] {
            let h = try harness(MockTransport.always(status))
            _ = try await enqueue(h, 2)
            await h.worker.start(paused: false)
            try await eventually {
                if case .blocked = await h.worker.status.phase { return true }
                return false
            }
            #expect(h.transport.sent.count == 1)
            #expect(await h.worker.status.lastError?.contains(check) == true)
            #expect(try await pending(h) == 2)
            await h.worker.stop()
        }
    }

    @Test func redirectIsNotFollowedAndBlocks() async throws {
        let transport = MockTransport { _, _ in
            .success(TransportResponse(status: 307, headers: ["location": "https://evil.example.net/collect?token=abc"], redirectLocation: "https://evil.example.net/collect?token=abc"))
        }
        let h = try harness(transport)
        _ = try await enqueue(h, 1)
        await h.worker.start(paused: false)
        try await eventually {
            if case .blocked(.redirect(let m)) = await h.worker.status.phase { return m.contains("https://evil.example.net") && !m.contains("token=abc") }
            return false
        }
        await h.worker.stop()
    }

    @Test func payloadTooLargeIsDeadLetteredAndQueueContinues() async throws {
        let transport = MockTransport { _, i in i == 0 ? .success(TransportResponse(status: 413)) : created() }
        let h = try harness(transport)
        let events = try await enqueue(h, 3)
        await h.worker.start(paused: false)
        try await eventually { try await pending(h) == 0 }
        let failed = try await h.store.page(status: .failed)
        #expect(failed.map(\.id) == [events[0].id])
        #expect(failed.first?.lastError?.contains("413") == true)
        #expect(transport.sent.map(\.request.eventId) == events.map(\.id))
        await h.worker.stop()
    }

    @Test func consecutiveRejectionsBlockInsteadOfDrainingIntoFailed() async throws {
        let h = try harness(MockTransport.always(422, body: #"{"title":"Unprocessable Entity","detail":"invalid event subject"}"#))
        _ = try await enqueue(h, 10)
        await h.worker.start(paused: false)
        try await eventually {
            if case .blocked(.configuration) = await h.worker.status.phase { return true }
            return false
        }
        let stats = try await h.store.stats(destination: dest)
        #expect(stats.failedCount == DeliveryWorker.deadLetterBlockThreshold)
        #expect(stats.pendingCount == 10 - DeliveryWorker.deadLetterBlockThreshold)
        await h.worker.stop()
    }

    @Test func offlineCollectionIsReplayedWhenNetworkReturns() async throws {
        let network = NetworkSwitch(false)
        let transport = MockTransport { _, _ in created() }
        let h = try harness(transport, network: network)
        await h.worker.start(paused: false)
        let events = try await enqueue(h, 5)
        await h.worker.wake(.newEvent)
        try await eventually { await h.worker.status.phase == .waitingForNetwork }
        #expect(transport.sent.isEmpty)
        network.available = true
        await h.worker.wake(.networkChanged(available: true))
        try await eventually { try await pending(h) == 0 }
        #expect(transport.sent.map(\.request.eventId) == events.map(\.id))
        await h.worker.stop()
    }

    @Test func connectivityErrorsRetryAndRecover() async throws {
        let transport = MockTransport { _, i in i < 3 ? .failure(.offline("Not connected")) : created() }
        let h = try harness(transport)
        _ = try await enqueue(h, 2)
        await h.worker.start(paused: false)
        try await eventually { try await pending(h) == 0 }
        #expect(transport.sent.count == 5)
        await h.worker.stop()
    }

    @Test func userPauseStopsUploadsButNotRecording() async throws {
        let transport = MockTransport { _, _ in created() }
        let h = try harness(transport, paused: true)
        await h.worker.start(paused: true)
        _ = try await enqueue(h, 2)
        await h.worker.wake(.newEvent)
        try await eventually { await h.worker.status.phase == .pausedByUser }
        #expect(transport.sent.isEmpty)
        await h.worker.setUserPaused(false)
        try await eventually { try await pending(h) == 0 }
        await h.worker.stop()
    }

    @Test func endpointChangeNeverSendsOldEventsToNewDestination() async throws {
        let transport = MockTransport { _, _ in created() }
        let endpoint = EndpointBox()
        let h = try harness(transport, endpoint: endpoint)
        let old = try await enqueue(h, 2)  // bound to testDestination
        let newDestination = PulseDestination(url: URL(string: "https://new.example.com/api/v1/publish/evt.a.b.c")!, headerName: "Authorization")
        endpoint.resolution = .ready(ActiveEndpoint(destination: newDestination, credential: testCredential))
        let fresh = try await h.store.enqueue(makeEvent(occurredAt: clock.now()), destination: newDestination.fingerprint)
        await h.worker.start(paused: false)
        try await eventually { await h.worker.status.phase == .idle }
        #expect(transport.sent.map(\.request.eventId) == [fresh.id])
        #expect(transport.sent.allSatisfy { $0.request.url == newDestination.url })
        #expect(try await h.store.stats(destination: newDestination.fingerprint).unboundCount == 2)

        // Only after an explicit user decision.
        try await h.store.rebindUnbound(to: newDestination.fingerprint)
        await h.worker.configurationChanged()
        try await eventually { try await pending(h) == 0 }
        #expect(Array(transport.sent.map(\.request.eventId).suffix(2)) == old.map(\.id))
        await h.worker.stop()
    }

    @Test func notConfiguredSendsNothing() async throws {
        let transport = MockTransport { _, _ in created() }
        let h = try harness(transport, endpoint: EndpointBox(.notConfigured("No endpoint")))
        _ = try await enqueue(h, 1)
        await h.worker.start(paused: false)
        try await eventually { await h.worker.status.phase == .notConfigured("No endpoint") }
        #expect(transport.sent.isEmpty)
        await h.worker.stop()
    }

    @Test func serverReportedDuplicateIsCountedAndRemoved() async throws {
        let h = try harness(MockTransport { _, _ in created(duplicate: true) })
        _ = try await enqueue(h, 1)
        await h.worker.start(paused: false)
        try await eventually { try await pending(h) == 0 }
        #expect(try await h.store.counters()[.duplicates] == 1)
        #expect(try await h.store.recentLog().first?.duplicate == true)
        await h.worker.stop()
    }

    @Test func crashAfterServerAcceptanceResendsSameIdempotencyKey() async throws {
        // Simulates: server stored the event, app died before acknowledging locally → event still queued on relaunch.
        let dir = temporaryDirectory()
        let url = dir.appendingPathComponent("telemetry.sqlite")
        let event = makeEvent(occurredAt: clock.now())
        do {
            let stack = try PersistentStack.open(location: .file(url))
            try await EventStore(stack: stack, time: clock).enqueue(event, destination: dest)
            stack.close()
        }
        let keys = Mutex<[String]>([])
        let transport = MockTransport { request, _ in
            keys.withLock { $0.append(request.headers["Idempotency-Key"] ?? "") }
            return created(duplicate: true)  // Pulse answers duplicate:true within its 2-minute window
        }
        let stack = try PersistentStack.open(location: .file(url))
        let store = EventStore(stack: stack, time: clock)
        let worker = DeliveryWorker(
            store: store, transport: transport, time: clock, sleeper: ClockSleeper(clock), random: { 0.5 },
            networkAvailable: { true }, endpoint: { .ready(ActiveEndpoint(destination: testDestination, credential: testCredential)) })
        await worker.start(paused: false)
        try await eventually { try await store.stats(destination: dest).pendingCount == 0 }
        #expect(keys.withLock { $0 } == [PulseEventAdapter.idempotencyKey(event.id)])
        await worker.stop()
    }

    @Test func suspendCancelsInFlightWithoutLosingTheEvent() async throws {
        let transport = MockTransport(latency: .seconds(10)) { _, _ in created() }
        let h = try harness(transport)
        let event = try #require(try await enqueue(h, 1).first)
        await h.worker.start(paused: false)
        try await eventually {
            if case .sending = await h.worker.status.phase { return true }
            return false
        }
        await h.worker.suspend()
        try await eventually { await h.worker.status.phase == .suspended }
        #expect(try await h.store.nextPending(destination: dest)?.event.id == event.id)
        try await eventually("cancellation logged") { try await h.store.recentLog().first?.outcome == .cancelled }
        #expect(try await pending(h) == 1)
        await h.worker.stop()
    }

    @Test func classifierMapsStatusCodes() {
        let now = Date()
        func outcome(_ status: Int) -> DeliveryOutcome {
            ResponseClassifier.classify(.success(TransportResponse(status: status)), now: now)
        }
        #expect(outcome(201) == .delivered(nil))
        if case .retry = outcome(500) {} else { Issue.record("500 should retry") }
        if case .retry = outcome(408) {} else { Issue.record("408 should retry") }
        if case .deadLetter = outcome(400) {} else { Issue.record("400 should dead-letter") }
        if case .block(.authenticationRejected) = outcome(401) {} else { Issue.record("401 should block") }
        if case .block(.endpointNotFound) = outcome(405) {} else { Issue.record("405 should block") }
        #expect(ResponseClassifier.classify(.failure(.cancelled), now: now) == .cancelled)
        if case .block = ResponseClassifier.classify(.failure(.insecureBlocked), now: now) {} else {
            Issue.record("ATS refusal should block")
        }
    }
}
