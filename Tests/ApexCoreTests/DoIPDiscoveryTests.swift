import Darwin
import XCTest
@testable import ApexCore

final class DoIPDiscoveryTests: XCTestCase {
  private func announcement(vin: String, logical: UInt16) -> [UInt8] {
    DoIPMessage(type: 0x0004, payload: Array(vin.utf8) + [UInt8(logical >> 8), UInt8(logical & 0xFF)] + [UInt8](repeating: 0xAB, count: 12) + [0x00, 0x00]).encoded
  }

  func testAnnouncementParsing() {
    let gateway = DoIPDiscovery.gateway(from: announcement(vin: "WVWZZZ3DZ88001234", logical: 0x1010), host: "169.254.10.2")
    XCTAssertEqual(gateway, .init(host: "169.254.10.2", vin: "WVWZZZ3DZ88001234", logicalAddress: 0x1010))
    // A VIN the gateway has not been given yet is all 0xFF and is reported as unknown.
    let blank = DoIPDiscovery.gateway(from: DoIPMessage(type: 0x0004, payload: [UInt8](repeating: 0xFF, count: 17) + [0x0E, 0x00] + [UInt8](repeating: 0, count: 13)).encoded, host: "10.0.0.5")
    XCTAssertEqual(blank?.logicalAddress, 0x0E00)
    XCTAssertNil(blank?.vin)
    XCTAssertNil(DoIPDiscovery.gateway(from: DoIPMessage(type: 0x0006, payload: [UInt8](repeating: 0, count: 32)).encoded, host: "x"))
    XCTAssertNil(DoIPDiscovery.gateway(from: [0x02, 0xFD, 0x00, 0x04, 0, 0, 0, 3, 1, 2, 3], host: "x"))
    XCTAssertNil(DoIPDiscovery.gateway(from: [1, 2, 3], host: "x"))
    XCTAssertEqual(DoIPDiscovery.request, [0x02, 0xFD, 0x00, 0x01, 0, 0, 0, 0])
  }

  func testFindsAGatewayThatAnswersTheIdentificationRequest() async throws {
    // A stand-in gateway on the loopback interface.
    let server = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    XCTAssertGreaterThanOrEqual(server, 0)
    defer { Darwin.close(server) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    XCTAssertEqual(bound, 0)
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(server, $0, &length) }
    }
    let port = UInt16(bigEndian: address.sin_port)
    XCTAssertEqual(fcntl(server, F_SETFL, O_NONBLOCK), 0)
    let reply = announcement(vin: "KMHK381GFKU012345", logical: 0x2000)
    let responder = Task {
      var buffer = [UInt8](repeating: 0, count: 64)
      for _ in 0..<200 {
        var source = sockaddr_in()
        var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = withUnsafeMutablePointer(to: &source) { pointer in
          pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(server, &buffer, buffer.count, 0, $0, &sourceLength) }
        }
        if count == DoIPDiscovery.request.count, Array(buffer.prefix(count)) == DoIPDiscovery.request {
          _ = withUnsafePointer(to: &source) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(server, reply, reply.count, 0, $0, sourceLength) }
          }
          return true
        }
        try? await Task.sleep(for: .milliseconds(10))
      }
      return false
    }
    let found = try await DoIPDiscovery.find(timeout: .milliseconds(800), port: port, targets: ["127.0.0.1"])
    let answered = await responder.value
    XCTAssertTrue(answered)
    XCTAssertEqual(found, [.init(host: "127.0.0.1", vin: "KMHK381GFKU012345", logicalAddress: 0x2000)])

    // Nobody listening: an empty result, not an error.
    let silent = try await DoIPDiscovery.find(timeout: .milliseconds(200), port: port &+ 1, targets: ["127.0.0.1"])
    XCTAssertTrue(silent.isEmpty)
    do {
      _ = try await DoIPDiscovery.find(timeout: .milliseconds(100), targets: ["not an address"])
      XCTFail("Expected a failure when nothing could be sent")
    } catch { XCTAssertTrue(error is TransportError) }
  }
}
