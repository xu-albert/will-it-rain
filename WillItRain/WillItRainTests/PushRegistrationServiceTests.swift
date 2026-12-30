import CoreLocation
import XCTest
@testable import WillItRain

final class PushRegistrationServiceTests: XCTestCase {
    private final class URLProtocolStub: URLProtocol {
        /// Returning nil leaves the request unanswered, as when iOS suspends the app mid-request.
        static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data)?)?
        /// Optional async handler for tests that hold one request open without
        /// blocking URLSession's protocol queue for concurrent requests.
        static var asyncHandler: ((URLRequest, @escaping (Result<(HTTPURLResponse, Data), Error>) -> Void) -> Void)?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            if let asyncHandler = Self.asyncHandler {
                asyncHandler(request) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success(let reply):
                        self.client?.urlProtocol(self, didReceive: reply.0, cacheStoragePolicy: .notAllowed)
                        self.client?.urlProtocol(self, didLoad: reply.1)
                        self.client?.urlProtocolDidFinishLoading(self)
                    case .failure(let error):
                        self.client?.urlProtocol(self, didFailWithError: error)
                    }
                }
                return
            }
            guard let handler = Self.handler else {
                XCTFail("URLProtocolStub handler was not set")
                return
            }
            do {
                guard let reply = try handler(request) else { return }
                client?.urlProtocol(self, didReceive: reply.0, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reply.1)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }

        override func stopLoading() {}

        static func bodyData(from request: URLRequest) throws -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else {
                throw CocoaError(.fileReadCorruptFile)
            }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { throw stream.streamError ?? CocoaError(.fileReadUnknown) }
                if count == 0 { break }
                data.append(buffer, count: count)
            }
            return data
        }
    }

    private var suiteName = ""
    private var defaults: UserDefaults!
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        suiteName = "PushRegistrationServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLProtocolStub.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        URLProtocolStub.handler = nil
        URLProtocolStub.asyncHandler = nil
        session.invalidateAndCancel()
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testConfirmedRegistrationActivatesRemoteOwnershipAndCarriesTheWholePolicy() async throws {
        var requestPayload: RegistrationPayload?
        URLProtocolStub.handler = { request in
            requestPayload = try JSONDecoder().decode(
                RegistrationPayload.self,
                from: try URLProtocolStub.bodyData(from: request)
            )
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
        }
        var logs: [String] = []
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { logs.append($0) }
        )
        let tokenData = Data(repeating: 0xab, count: 32)
        let fullToken = String(repeating: "ab", count: 32)
        service.storeToken(tokenData)

        let result = await service.registerLocation(
            lat: 37.7,
            lon: -122.4,
            leadTimeMinutes: 45,
            rainStartEnabled: false,
            rainEndEnabled: true,
            quietHoursEnabled: true,
            quietHoursStartMinutes: 21 * 60 + 30,
            quietHoursEndMinutes: 6 * 60 + 15,
            timeZoneIdentifier: "America/Los_Angeles"
        )

        XCTAssertEqual(result, .registered)
        XCTAssertTrue(service.isRemoteRegistrationActive)
        XCTAssertEqual(requestPayload?.token, fullToken)
        XCTAssertEqual(requestPayload?.leadTimeMinutes, 45)
        XCTAssertEqual(requestPayload?.rainStartEnabled, false)
        XCTAssertEqual(requestPayload?.rainEndEnabled, true)
        XCTAssertEqual(requestPayload?.quietHoursEnabled, true)
        XCTAssertEqual(requestPayload?.quietHoursStartMinutes, 21 * 60 + 30)
        XCTAssertEqual(requestPayload?.quietHoursEndMinutes, 6 * 60 + 15)
        XCTAssertEqual(requestPayload?.timeZoneIdentifier, "America/Los_Angeles")
        XCTAssertFalse(logs.contains { $0.contains(fullToken) }, "Operational logs must never contain the APNs token")

        service.storeToken(Data(repeating: 0xcd, count: 32))
        XCTAssertFalse(service.isRemoteRegistrationActive,
                       "A rotated APNs token needs its own confirmed registration")
    }

    func testDeferredSettingsUpdateIsRetriedInsteadOfReportedAsStored() async {
        let retried = expectation(description: "deferred registration retried")
        var requests = 0
        URLProtocolStub.handler = { request in
            requests += 1
            if requests == 1 {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: ["Retry-After": "0"])!,
                    Data("{\"deferred\":true,\"retryAfterSeconds\":0}".utf8)
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
        }
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            scheduleReplay: { _ in },
            log: { message in
                if message == "[Push] Registered with backend" { retried.fulfill() }
            }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))

        let result = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30)

        XCTAssertEqual(result, .deferred(retryAfterSeconds: 0))
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertEqual(requests, 2)
        XCTAssertTrue(service.isRemoteRegistrationActive)
    }

    // MARK: - Durable replay

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Answers each registration with the next canned response and records what
    /// was sent. Status 0 is a transport failure; a negative status is never
    /// answered at all, and fulfils `unanswered` once the request is out.
    private func respond(
        with responses: [(status: Int, body: String)],
        unanswered: XCTestExpectation? = nil
    ) -> () -> [RegistrationPayload] {
        var remaining = responses
        var sent: [RegistrationPayload] = []
        URLProtocolStub.handler = { request in
            sent.append(try JSONDecoder().decode(
                RegistrationPayload.self,
                from: try URLProtocolStub.bodyData(from: request)
            ))
            guard !remaining.isEmpty else { throw URLError(.notConnectedToInternet) }
            let next = remaining.removeFirst()
            if next.status == 0 { throw URLError(.notConnectedToInternet) }
            if next.status < 0 {
                unanswered?.fulfill()
                return nil
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!,
                Data(next.body.utf8)
            )
        }
        return { sent }
    }

    private func makeService(
        now: @escaping () -> Date,
        scheduleReplay: @escaping @MainActor (Date) -> Void = { _ in }
    ) -> PushRegistrationService {
        PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            now: now,
            scheduleReplay: scheduleReplay,
            log: { _ in }
        )
    }

    func testDeferredSettingsChangeSurvivesSuspensionAndIsReplayedWhenDue() async {
        var now = Self.t0
        var replaysScheduled: [Date] = []
        let sent = respond(with: [
            (202, "{\"ok\":false,\"deferred\":true,\"retryAfterSeconds\":240}"),
            (200, "{\"ok\":true}"),
        ])
        let beforeSuspension = makeService(now: { now }, scheduleReplay: { replaysScheduled.append($0) })
        beforeSuspension.storeToken(Data(repeating: 0xab, count: 32))

        let deferred = await beforeSuspension.registerLocation(
            lat: 37.7,
            lon: -122.4,
            leadTimeMinutes: 30,
            quietHoursEnabled: true,
            quietHoursStartMinutes: 21 * 60 + 30,
            quietHoursEndMinutes: 6 * 60 + 15,
            timeZoneIdentifier: "America/Los_Angeles"
        )

        XCTAssertEqual(deferred, .deferred(retryAfterSeconds: 240))
        XCTAssertEqual(replaysScheduled, [Self.t0.addingTimeInterval(240)],
                       "The background refresh must be asked for at the Worker's retry time")
        XCTAssertFalse(beforeSuspension.isRemoteRegistrationActive)

        // What a background refresh or the next launch runs: a new process that
        // knows only what was persisted.
        let afterSuspension = makeService(now: { now }, scheduleReplay: { replaysScheduled.append($0) })
        XCTAssertEqual(afterSuspension.pendingRetryDate, Self.t0.addingTimeInterval(240))

        now = Self.t0.addingTimeInterval(100)
        let early = await afterSuspension.replayPendingRegistration()
        XCTAssertEqual(early, .deferred(retryAfterSeconds: 140))
        XCTAssertEqual(sent().count, 1, "A replay must not go out before the Worker's retry time")

        now = Self.t0.addingTimeInterval(240)
        let replayed = await afterSuspension.replayPendingRegistration()
        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().count, 2)
        XCTAssertEqual(sent().last, sent().first, "The replay carries exactly the deferred policy")
        XCTAssertEqual(sent().last?.quietHoursStartMinutes, 21 * 60 + 30)
        XCTAssertTrue(afterSuspension.isRemoteRegistrationActive)
        XCTAssertNil(afterSuspension.pendingRetryDate)

        let nothingWaiting = await afterSuspension.replayPendingRegistration()
        XCTAssertNil(nothingWaiting)
        XCTAssertEqual(sent().count, 2)
    }

    func testThrottledRegistrationIsReplayedAfterTheWorkersRetryAfter() async {
        var now = Self.t0
        var replaysScheduled: [Date] = []
        let sent = respond(with: [
            (429, "{\"error\":\"Too many registration requests\",\"code\":\"rate_limited\",\"retryAfterSeconds\":420}"),
            (200, "{\"ok\":true}"),
        ])
        let service = makeService(now: { now }, scheduleReplay: { replaysScheduled.append($0) })
        service.storeToken(Data(repeating: 0xab, count: 32))

        let throttled = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, rainStartEnabled: false)

        XCTAssertEqual(throttled, .deferred(retryAfterSeconds: 420))
        XCTAssertEqual(service.pendingRetryDate, Self.t0.addingTimeInterval(420))
        XCTAssertEqual(replaysScheduled, [Self.t0.addingTimeInterval(420)])

        now = Self.t0.addingTimeInterval(420)
        let replayed = await makeService(now: { now }).replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().map(\.rainStartEnabled), [false, false])
    }

    func testANewerPayloadReplacesTheOneWaitingEvenWhenItCannotBeSent() async {
        var now = Self.t0
        let sent = respond(with: [
            (202, "{\"ok\":false,\"deferred\":true,\"retryAfterSeconds\":60}"),
            (0, ""),
            (200, "{\"ok\":true}"),
        ])
        let service = makeService(now: { now })
        service.storeToken(Data(repeating: 0xab, count: 32))

        _ = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, quietHoursEnabled: false)
        let offline = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, quietHoursEnabled: true)
        XCTAssertEqual(offline, .unavailable)

        now = Self.t0.addingTimeInterval(60)
        let replayed = await service.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().map(\.quietHoursEnabled), [false, true, true],
                       "Replaying the older payload would undo the user's latest change")
    }

    func testAConfirmedRegistrationLeavesNothingToReplay() async {
        let now = Self.t0
        let sent = respond(with: [
            (202, "{\"ok\":false,\"deferred\":true,\"retryAfterSeconds\":60}"),
            (200, "{\"ok\":true}"),
        ])
        let service = makeService(now: { now })
        service.storeToken(Data(repeating: 0xab, count: 32))

        _ = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30)
        let confirmed = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 45)

        XCTAssertEqual(confirmed, .registered)
        XCTAssertNil(service.pendingRetryDate)
        let nothingWaiting = await service.replayPendingRegistration()
        XCTAssertNil(nothingWaiting)
        XCTAssertEqual(sent().map(\.leadTimeMinutes), [30, 45])
    }

    func testAFirstAttemptThatIsNeverAnsweredIsReplayedByTheNextProcess() async {
        let unanswered = expectation(description: "registration sent and never answered")
        let sent = respond(with: [(-1, ""), (200, "{\"ok\":true}")], unanswered: unanswered)
        let suspended = makeService(now: { Self.t0 })
        suspended.storeToken(Data(repeating: 0xab, count: 32))

        let inFlight = Task {
            await suspended.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, rainStartEnabled: false)
        }
        await fulfillment(of: [unanswered], timeout: 2)

        // iOS suspends the app with that request outstanding. The next launch or
        // background refresh is a new process that knows only what was persisted.
        let relaunched = makeService(now: { Self.t0 })
        XCTAssertEqual(relaunched.pendingRetryDate, Self.t0)
        let replayed = await relaunched.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().map(\.rainStartEnabled), [false, false])
        XCTAssertNil(relaunched.pendingRetryDate)
        inFlight.cancel()
    }

    func testTheLastOfSeveralQuickEditsSurvivesLockingThePhoneMidRequest() async {
        var now = Self.t0
        var replaysScheduled: [Date] = []
        let lockedMidRequest = expectation(description: "last edit sent and never answered")
        let sent = respond(
            with: [
                (200, "{\"ok\":true}"),
                (202, "{\"ok\":false,\"deferred\":true,\"retryAfterSeconds\":290}"),
                (-1, ""),
                (200, "{\"ok\":true}"),
            ],
            unanswered: lockedMidRequest
        )
        let foreground = makeService(now: { now }, scheduleReplay: { replaysScheduled.append($0) })
        foreground.storeToken(Data(repeating: 0xab, count: 32))

        // Quiet hours turned on, written with the default window; then its start
        // time, inside the Worker's rewrite cooldown; then its end time, and the
        // phone is locked before that last answer comes back.
        _ = await foreground.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, quietHoursEnabled: true)
        now = Self.t0.addingTimeInterval(10)
        _ = await foreground.registerLocation(
            lat: 37.7, lon: -122.4, leadTimeMinutes: 30,
            quietHoursEnabled: true, quietHoursStartMinutes: 23 * 60
        )
        XCTAssertEqual(replaysScheduled, [Self.t0.addingTimeInterval(300)])
        now = Self.t0.addingTimeInterval(15)
        let lastEdit = Task {
            await foreground.registerLocation(
                lat: 37.7, lon: -122.4, leadTimeMinutes: 30,
                quietHoursEnabled: true, quietHoursStartMinutes: 23 * 60, quietHoursEndMinutes: 6 * 60
            )
        }
        await fulfillment(of: [lockedMidRequest], timeout: 2)

        // The background refresh asked for at the Worker's retry time runs in a
        // new process.
        now = Self.t0.addingTimeInterval(300)
        let background = makeService(now: { now })
        let replayed = await background.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().count, 4)
        XCTAssertEqual(sent().last, sent()[2], "The replay carries the last edit, not the deferred one before it")
        XCTAssertEqual(sent().last?.quietHoursEndMinutes, 6 * 60)
        XCTAssertNil(background.pendingRetryDate)
        lastEdit.cancel()
    }

    private func policy(
        quietHoursEnabled: Bool = false,
        quietHoursStartMinutes: Int = 22 * 60,
        quietHoursEndMinutes: Int = 7 * 60
    ) -> RemoteAlertSettings {
        RemoteAlertSettings(
            leadTimeMinutes: 30,
            rainStartEnabled: true,
            rainEndEnabled: true,
            quietHoursEnabled: quietHoursEnabled,
            quietHoursStartMinutes: quietHoursStartMinutes,
            quietHoursEndMinutes: quietHoursEndMinutes,
            timeZoneIdentifier: "America/Los_Angeles"
        )
    }

    func testEditsLockedAwayBeforeAnyRequestLeavesAreSentFromTheLastRegisteredLocation() async {
        var now = Self.t0
        let sent = respond(with: [(200, "{\"ok\":true}"), (200, "{\"ok\":true}")])
        let foreground = makeService(now: { now })
        foreground.storeToken(Data(repeating: 0xab, count: 32))
        _ = await foreground.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30)

        // Three quick edits, and the phone locked inside the debounce: not one
        // of them has reached the network.
        let staleFix = CLLocation(latitude: 40.7, longitude: -74.0)
        foreground.stageSettingsChange(policy(quietHoursEnabled: true), lastKnownLocation: staleFix)
        foreground.stageSettingsChange(
            policy(quietHoursEnabled: true, quietHoursStartMinutes: 23 * 60),
            lastKnownLocation: staleFix
        )
        foreground.stageSettingsChange(
            policy(quietHoursEnabled: true, quietHoursStartMinutes: 23 * 60, quietHoursEndMinutes: 6 * 60),
            lastKnownLocation: staleFix
        )
        XCTAssertEqual(sent().count, 1)

        now = Self.t0.addingTimeInterval(60)
        let background = makeService(now: { now })
        let replayed = await background.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().count, 2, "Only the last edit is sent")
        XCTAssertEqual(sent().last?.quietHoursEnabled, true)
        XCTAssertEqual(sent().last?.quietHoursStartMinutes, 23 * 60)
        XCTAssertEqual(sent().last?.quietHoursEndMinutes, 6 * 60)
        XCTAssertEqual(sent().last?.lat, 37.7)
        XCTAssertEqual(sent().last?.lon, -122.4)
        XCTAssertNil(background.pendingRetryDate)
    }

    func testAnEditLockedAwayBeforeAnyFixIsSentFromTheLastKnownLocation() async {
        let sent = respond(with: [(200, "{\"ok\":true}")])
        let foreground = makeService(now: { Self.t0 })
        foreground.storeToken(Data(repeating: 0xab, count: 32))

        // Nothing registered yet, and no fix ever arrives for this edit.
        foreground.stageSettingsChange(
            policy(quietHoursEnabled: true),
            lastKnownLocation: CLLocation(latitude: 51.5, longitude: -0.12)
        )
        XCTAssertEqual(foreground.pendingRetryDate, Self.t0)

        let relaunched = makeService(now: { Self.t0 })
        let replayed = await relaunched.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().count, 1)
        XCTAssertEqual(sent().first?.quietHoursEnabled, true)
        XCTAssertEqual(sent().first?.lat, 51.5)
        XCTAssertEqual(sent().first?.lon, -0.12)
    }

    func testATransportFailureOnTheFirstSendLeavesThePayloadForTheReplay() async {
        let sent = respond(with: [(0, ""), (200, "{\"ok\":true}")])
        let offline = makeService(now: { Self.t0 })
        offline.storeToken(Data(repeating: 0xab, count: 32))

        let failed = await offline.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, quietHoursEnabled: true)
        XCTAssertEqual(failed, .unavailable)

        let relaunched = makeService(now: { Self.t0 })
        XCTAssertEqual(relaunched.pendingRetryDate, Self.t0)
        let replayed = await relaunched.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().count, 2)
        XCTAssertEqual(sent().last, sent().first)
        XCTAssertNil(relaunched.pendingRetryDate)
    }

    func testATransientServerFailureOnTheReplayLeavesThePayloadWaiting() async {
        var now = Self.t0
        let sent = respond(with: [
            (202, "{\"ok\":false,\"deferred\":true,\"retryAfterSeconds\":60}"),
            (503, "{\"error\":\"Could not read the existing registration.\",\"code\":\"storage_unavailable\"}"),
            (200, "{\"ok\":true}"),
        ])
        let service = makeService(now: { now })
        service.storeToken(Data(repeating: 0xab, count: 32))
        _ = await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, quietHoursEnabled: true)

        now = Self.t0.addingTimeInterval(60)
        let failed = await service.replayPendingRegistration()
        XCTAssertEqual(failed, .rejected)
        XCTAssertNotNil(service.pendingRetryDate, "A KV hiccup on the Worker is no reason to drop the change")

        let relaunched = makeService(now: { now })
        let replayed = await relaunched.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().map(\.quietHoursEnabled), [true, true, true])
        XCTAssertNil(relaunched.pendingRetryDate)
    }

    /// Holds the first registration's answer until `release` is signalled, and
    /// answers the rest with `replies` in order.
    private func holdFirstAnswer(
        until release: DispatchSemaphore,
        reached: XCTestExpectation,
        replies: [(status: Int, body: String)]
    ) -> () -> [RegistrationPayload] {
        var remaining = replies
        var sent: [RegistrationPayload] = []
        URLProtocolStub.handler = { request in
            sent.append(try JSONDecoder().decode(
                RegistrationPayload.self,
                from: try URLProtocolStub.bodyData(from: request)
            ))
            if sent.count == 1 {
                reached.fulfill()
                release.wait()
            }
            let next = remaining.removeFirst()
            return (
                HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!,
                Data(next.body.utf8)
            )
        }
        return { sent }
    }

    func testAnAnswerToAnEarlierIdenticalRegistrationLeavesTheNewestOneWaiting() async {
        // A1 is slow. While it is out the user turns rain-start off (B) and back
        // on (A2), and A2 is A1 byte for byte. B lands after A1, so only A2
        // puts rain-start back: A1's answer must not settle it.
        var now = Self.t0
        let release = DispatchSemaphore(value: 0)
        let firstOut = expectation(description: "A1 reached the network")
        let sent = holdFirstAnswer(until: release, reached: firstOut, replies: [
            (200, "{\"ok\":true}"),
            (200, "{\"ok\":true}"),
            (202, "{\"ok\":false,\"deferred\":true,\"retryAfterSeconds\":300}"),
            (200, "{\"ok\":true}"),
        ])
        let service = makeService(now: { now })
        service.storeToken(Data(repeating: 0xab, count: 32))

        let a1 = Task { await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30) }
        await fulfillment(of: [firstOut], timeout: 2)
        let b = Task {
            await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30, rainStartEnabled: false)
        }
        let a2 = Task { await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30) }
        await Task.yield()
        release.signal()

        let answers = (await a1.value, await b.value, await a2.value)
        XCTAssertEqual(answers.0, .registered)
        XCTAssertEqual(answers.1, .registered)
        XCTAssertEqual(answers.2, .deferred(retryAfterSeconds: 300))
        XCTAssertEqual(service.pendingRetryDate, Self.t0.addingTimeInterval(300),
                       "A2 must still be waiting after A1's answer")

        now = Self.t0.addingTimeInterval(300)
        let replayed = await service.replayPendingRegistration()

        XCTAssertEqual(replayed, .registered)
        XCTAssertEqual(sent().map(\.rainStartEnabled), [true, false, true, true])
        XCTAssertNil(service.pendingRetryDate)
    }

    func testAnAnswerForAReplacedTokenDoesNotActivateTheNewOne() async {
        let release = DispatchSemaphore(value: 0)
        let out = expectation(description: "registration for the old token reached the network")
        _ = holdFirstAnswer(until: release, reached: out, replies: [(200, "{\"ok\":true}")])
        let service = makeService(now: { Self.t0 })
        service.storeToken(Data(repeating: 0xab, count: 32))

        let oldToken = Task { await service.registerLocation(lat: 37.7, lon: -122.4, leadTimeMinutes: 30) }
        await fulfillment(of: [out], timeout: 2)
        service.storeToken(Data(repeating: 0xcd, count: 32))
        release.signal()

        let answer = await oldToken.value
        XCTAssertEqual(answer, .registered)
        XCTAssertFalse(service.isRemoteRegistrationActive,
                       "Only a registration of the stored token may hand alerts to the Worker")
    }

    // MARK: - Live Activity registration & teardown

    func testRegisterLiveActivityTokenSkipsNetworkCallWhenRemoteRegistrationIsInactive() async {
        var requestCount = 0
        URLProtocolStub.handler = { request in
            requestCount += 1
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
        }
        var logs: [String] = []
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { logs.append($0) }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))
        XCTAssertFalse(service.isRemoteRegistrationActive)

        await service.registerLiveActivityToken(String(repeating: "ef", count: 32))

        XCTAssertEqual(requestCount, 0, "Should not POST /register-activity when device registration is not active")
        XCTAssertTrue(logs.contains { $0.contains("Skipping Live Activity token registration") })
    }

    func testRegisterLiveActivityTokenLogsStatusAndBodyOnFailureWithoutLeakingTokens() async {
        let deviceToken = String(repeating: "ab", count: 32)
        let activityToken = String(repeating: "ef", count: 32)
        var requestedPaths: [String] = []
        URLProtocolStub.handler = { request in
            requestedPaths.append(request.url?.path ?? "")
            if request.url?.path == "/register" {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data("{\"ok\":true}".utf8)
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                Data("{\"error\":\"Device not registered\"}".utf8)
            )
        }
        var logs: [String] = []
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { logs.append($0) }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))
        _ = await service.registerLocation(lat: 37.35, lon: -122.05, leadTimeMinutes: 20)
        XCTAssertTrue(service.isRemoteRegistrationActive)

        await service.registerLiveActivityToken(activityToken)

        XCTAssertEqual(requestedPaths, ["/register", "/register-activity"])
        XCTAssertTrue(logs.contains { $0.contains("HTTP 404") && $0.contains("Device not registered") })
        XCTAssertFalse(logs.contains { $0.contains(deviceToken) || $0.contains(activityToken) })
    }

    func testUnregisterLiveActivityPostsStoredDeviceToken() async throws {
        var receivedMethod: String?
        var receivedPath: String?
        var receivedBody: [String: String]?
        URLProtocolStub.handler = { request in
            receivedMethod = request.httpMethod
            receivedPath = request.url?.path
            receivedBody = try JSONDecoder().decode(
                [String: String].self,
                from: try URLProtocolStub.bodyData(from: request)
            )
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
        }
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { _ in }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))

        await service.unregisterLiveActivity()

        XCTAssertEqual(receivedMethod, "POST")
        XCTAssertEqual(receivedPath, "/unregister-activity")
        XCTAssertEqual(receivedBody?["token"], String(repeating: "ab", count: 32))
    }

    // Startup race where a Live Activity push token arrives before /register confirms 200.
    func testQueuedLiveActivityTokenReplaysAfterDeviceRegistrationSucceeds() async throws {
        let activityToken = String(repeating: "cd", count: 32)
        var requestedPaths: [String] = []
        var receivedActivityToken: String?
        URLProtocolStub.handler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.append(path)
            if path == "/register-activity" {
                let body = try JSONDecoder().decode(
                    [String: String].self,
                    from: try URLProtocolStub.bodyData(from: request)
                )
                receivedActivityToken = body["activityToken"]
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
        }
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { _ in }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))
        XCTAssertFalse(service.isRemoteRegistrationActive)

        // Activity starts before /register completes: token must be queued, not dropped.
        await service.registerLiveActivityToken(activityToken)
        XCTAssertEqual(requestedPaths, [])

        // Once /register confirms 200, the queued activity token is replayed automatically.
        let result = await service.registerLocation(lat: 37.35, lon: -122.05, leadTimeMinutes: 20)
        XCTAssertEqual(result, .registered)
        XCTAssertEqual(requestedPaths, ["/register", "/register-activity"])
        XCTAssertEqual(receivedActivityToken, activityToken)
    }

    func testUnregisterLiveActivityClearsQueuedActivityToken() async {
        var requestedPaths: [String] = []
        URLProtocolStub.handler = { request in
            requestedPaths.append(request.url?.path ?? "")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
        }
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { _ in }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))

        await service.registerLiveActivityToken(String(repeating: "cd", count: 32))
        await service.unregisterLiveActivity()
        _ = await service.registerLocation(lat: 37.35, lon: -122.05, leadTimeMinutes: 20)

        XCTAssertEqual(requestedPaths, ["/unregister-activity", "/register"])
        XCTAssertTrue(service.isRemoteRegistrationActive,
                      "Unregistering Live Activity must not disable ordinary remote rain alerts")

        // Calling unregisterLiveActivity() after remote alerts are already active
        // must also leave isRemoteRegistrationActive untouched.
        await service.unregisterLiveActivity()
        XCTAssertTrue(service.isRemoteRegistrationActive)
        XCTAssertEqual(requestedPaths, ["/unregister-activity", "/register", "/unregister-activity"])
    }

    func testUnregisterLiveActivityWaitsForInFlightRegisterActivitySoTeardownNeverLandsFirst() async {
        let registerActivityInFlight = expectation(description: "/register-activity reached network")
        var finishRegisterActivity: (() -> Void)?
        var requestedPaths: [String] = []
        let lock = NSLock()
        URLProtocolStub.asyncHandler = { request, complete in
            let path = request.url?.path ?? ""
            lock.lock()
            requestedPaths.append(path)
            lock.unlock()
            let ok = (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("{\"ok\":true}".utf8)
            )
            if path == "/register-activity" {
                lock.lock()
                finishRegisterActivity = { complete(.success(ok)) }
                lock.unlock()
                registerActivityInFlight.fulfill()
            } else {
                complete(.success(ok))
            }
        }
        let service = PushRegistrationService(
            baseURL: URL(string: "https://worker.test")!,
            defaults: defaults,
            session: session,
            log: { _ in }
        )
        service.storeToken(Data(repeating: 0xab, count: 32))
        _ = await service.registerLocation(lat: 37.35, lon: -122.05, leadTimeMinutes: 20)

        let registerTask = Task {
            await service.registerLiveActivityToken(String(repeating: "ef", count: 32))
        }
        await fulfillment(of: [registerActivityInFlight], timeout: 2)

        let unregisterTask = Task {
            await service.unregisterLiveActivity()
        }
        try? await Task.sleep(for: .milliseconds(50))
        let (pathsWhileInFlight, finish) = lock.withLock {
            (requestedPaths, finishRegisterActivity)
        }
        XCTAssertEqual(pathsWhileInFlight, ["/register", "/register-activity"],
                       "/unregister-activity must wait for the in-flight /register-activity")

        finish?()
        await registerTask.value
        await unregisterTask.value
        let finalPaths = lock.withLock { requestedPaths }
        XCTAssertEqual(finalPaths, ["/register", "/register-activity", "/unregister-activity"])
    }
}
