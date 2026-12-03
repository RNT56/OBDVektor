@testable import ApexCore
import Foundation
import XCTest
@testable import ApexApp

private actor PushCounter {
    private(set) var count = 0
    func add() { count += 1 }
}

@MainActor
final class SessionShareControllerTests: XCTestCase {
    private func snapshot(_ status: String) -> SharedSessionSnapshot {
        SharedSessionSnapshot(language: "de", status: status, isConnected: true, vehicle: "Simuliertes Fahrzeug",
                              vin: "SIM00000000000042", timestamp: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func served(_ server: SessionShareServer) async throws -> SharedSessionSnapshot? {
        guard let link = await server.loopbackLink() else { return nil }
        let (data, _) = try await URLSession.shared.data(from: link.appendingPathComponent("snapshot.json"))
        return data.isEmpty ? nil : try SharedSessionSnapshot.decode(data)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return await condition()
    }

    func testMasksVINLikeTheRestOfTheApp() {
        XCTAssertEqual(SessionShareController.maskedVIN("SIM00000000000042"), "•••••••••••••0042")
        XCTAssertEqual(SessionShareController.maskedVIN("1234"), "••••")
        XCTAssertEqual(SessionShareController.maskedVIN(""), "")
    }

    func testThrottlesUpdatesAndAlwaysDeliversTheNewestWithTheChosenVINVisibility() async throws {
        let server = SessionShareServer()
        let controller = SessionShareController(server: server, minimumInterval: 0.4)
        controller.update(snapshot("before start"))
        await controller.start()
        XCTAssertTrue(controller.isSharing)
        XCTAssertNil(controller.errorText)
        XCTAssertFalse(controller.links.isEmpty)
        XCTAssertTrue(controller.links.allSatisfy { $0.scheme == "http" && $0.path.hasPrefix("/s/") && $0.absoluteString.hasSuffix("/") })

        // What was known before the start is shown to the first viewer.
        let initial = await waitUntil { (try? await self.served(server))?.status == "before start" }
        XCTAssertTrue(initial)

        // One viewer counts what actually goes over the wire while the app updates a hundred times a second.
        let pushes = PushCounter()
        let link = await server.loopbackLink()
        let events = try XCTUnwrap(link).appendingPathComponent("events")
        let viewer = Task {
            guard let (bytes, _) = try? await URLSession.shared.bytes(from: events) else { return }
            do { for try await line in bytes.lines where line.hasPrefix("data: ") { await pushes.add() } } catch {}
        }
        defer { viewer.cancel() }
        let joined = await waitUntil { await pushes.count == 1 }
        XCTAssertTrue(joined)
        let seen = await waitUntil { controller.viewerCount == 1 }
        XCTAssertTrue(seen, "the panel must show that someone is watching")
        for index in 0..<120 {
            controller.update(snapshot("burst \(index)"))
            try await Task.sleep(for: .milliseconds(10))
        }
        let final = await waitUntil { (try? await self.served(server))?.status == "burst 119" }
        XCTAssertTrue(final)
        try await Task.sleep(for: .milliseconds(200))
        let count = await pushes.count
        XCTAssertGreaterThanOrEqual(count, 3)
        XCTAssertLessThanOrEqual(count, 12, "120 updates in about 1.5 s must reach viewers as a handful of pushes")
        let masked = try await served(server)
        XCTAssertEqual(masked?.vin, "•••••••••••••0042")

        controller.hideVIN = false
        let revealed = await waitUntil { (try? await self.served(server))?.vin == "SIM00000000000042" }
        XCTAssertTrue(revealed)

        controller.stop()
        XCTAssertFalse(controller.isSharing)
        XCTAssertTrue(controller.links.isEmpty)
        let stopped = await waitUntil { await server.isRunning == false }
        XCTAssertTrue(stopped)
    }

    func testQRCodeIsGeneratedForALink() {
        let image = SessionShareQRCode.image(for: "http://192.168.1.20:50123/s/0123456789abcdef0123456789abcdef/")
        XCTAssertNotNil(image)
        XCTAssertGreaterThan(image?.size.width ?? 0, 100)
        XCTAssertEqual(image?.size.width, image?.size.height)
    }

    func testStopDuringStartupCannotReactivateSharing() async {
        let server = SessionShareServer()
        let controller = SessionShareController(server: server)
        let startup = Task { await controller.start() }
        // Starting suspends while the network listener becomes ready.
        let deadline = Date().addingTimeInterval(5)
        while !controller.isStarting && !controller.isSharing && controller.errorText == nil && Date() < deadline {
            await Task.yield()
        }
        XCTAssertTrue(controller.isStarting)
        controller.stop()
        await startup.value
        XCTAssertFalse(controller.isStarting)
        XCTAssertFalse(controller.isSharing)
        XCTAssertTrue(controller.links.isEmpty)
        XCTAssertNil(controller.errorText)
        let stopped = await waitUntil { await server.isRunning == false }
        XCTAssertTrue(stopped)
    }

    func testImmediateRestartWaitsForShutdownAndCreatesANewLink() async {
        let server = SessionShareServer()
        let controller = SessionShareController(server: server)
        controller.update(snapshot("restart"))
        await controller.start()
        let first = controller.links
        XCTAssertFalse(first.isEmpty)
        controller.stop()
        controller.stop()
        await controller.start()
        XCTAssertTrue(controller.isSharing)
        XCTAssertNil(controller.errorText)
        XCTAssertFalse(controller.links.isEmpty)
        XCTAssertNotEqual(first, controller.links)
        let delivered = await waitUntil { (try? await self.served(server))?.status == "restart" }
        XCTAssertTrue(delivered)
        controller.stop()
        let stopped = await waitUntil { await server.isRunning == false }
        XCTAssertTrue(stopped)
    }
}
