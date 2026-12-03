import Darwin
import Foundation

/// A vehicle gateway that answered a DoIP vehicle identification request.
public struct DoIPGateway: Sendable, Equatable, Identifiable {
  public var id: String { host }
  /// The numeric address the answer came from.
  public let host: String
  public let vin: String?
  public let logicalAddress: UInt16
}

/// Finds DoIP gateways on the local network segments (ISO 13400-2 vehicle identification over UDP).
/// It sends one request per broadcast-capable interface and listens for announcements.
public enum DoIPDiscovery {
  /// The identification request: generic header, payload type 0x0001, no payload.
  static let request: [UInt8] = [0x02, 0xFD, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]

  /// Reads a vehicle announcement (payload type 0x0004): VIN, logical address, then identifiers.
  static func gateway(from datagram: [UInt8], host: String) -> DoIPGateway? {
    var buffer = datagram
    guard let message = try? DoIPMessage.take(from: &buffer), message.type == 0x0004, message.payload.count >= 19 else { return nil }
    let vinBytes = message.payload[0..<17]
    let vin = String(bytes: vinBytes, encoding: .ascii).flatMap { text in
      text.allSatisfy({ "ABCDEFGHJKLMNPRSTUVWXYZ0123456789".contains($0) }) ? text : nil
    }
    return DoIPGateway(host: host, vin: vin, logicalAddress: UInt16(message.payload[17]) << 8 | UInt16(message.payload[18]))
  }

  /// IPv4 broadcast addresses of every interface that is up, can broadcast and is not loopback.
  /// A vehicle's Ethernet usually sits on a link-local interface, not on the default route.
  static func broadcastAddresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(list) }
    var result: [String] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let entry = cursor {
      defer { cursor = entry.pointee.ifa_next }
      let flags = Int32(entry.pointee.ifa_flags)
      guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
        let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET),
        let broadcast = entry.pointee.ifa_dstaddr
      else { continue }
      var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      broadcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
        var value = pointer.pointee.sin_addr
        inet_ntop(AF_INET, &value, &text, socklen_t(INET_ADDRSTRLEN))
      }
      let string = String(cString: text)
      if !string.isEmpty, string != "0.0.0.0", !result.contains(string) { result.append(string) }
    }
    return result
  }

  /// - Parameter targets: Addresses to ask. Nil asks every local broadcast address.
  public static func find(
    timeout: Duration = .seconds(2), port: UInt16 = DoIPLink.port, targets: [String]? = nil
  ) async throws -> [DoIPGateway] {
    let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    guard descriptor >= 0 else { throw TransportError.system("Unable to create the adapter connection", errno) }
    defer { Darwin.close(descriptor) }
    var enabled: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
    guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { throw TransportError.system("Unable to configure the adapter connection", errno) }

    let destinations = targets ?? (broadcastAddresses() + ["255.255.255.255"])
    var sent = 0
    for destination in destinations {
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = port.bigEndian
      guard inet_pton(AF_INET, destination, &address.sin_addr) == 1 else { continue }
      let count = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          sendto(descriptor, request, request.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      if count == request.count { sent += 1 }
    }
    guard sent > 0 else { throw TransportError.unavailable("No network interface could send the gateway search.") }

    var found: [DoIPGateway] = []
    let deadline = ContinuousClock.now.advanced(by: min(max(timeout, .milliseconds(100)), .seconds(10)))
    var buffer = [UInt8](repeating: 0, count: 1500)
    while ContinuousClock.now < deadline {
      try Task.checkCancellation()
      var source = sockaddr_in()
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let count = withUnsafeMutablePointer(to: &source) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length) }
      }
      if count > 0 {
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var value = source.sin_addr
        inet_ntop(AF_INET, &value, &text, socklen_t(INET_ADDRSTRLEN))
        if let gateway = gateway(from: Array(buffer.prefix(count)), host: String(cString: text)), !found.contains(where: { $0.host == gateway.host }) {
          found.append(gateway)
        }
      } else {
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    return found
  }
}
