import Foundation
import IOKit
import IOKit.usb
import IOUSBHost

/// Failures of the native CAN interface drivers.
public enum CANInterfaceError: LocalizedError, Equatable, Sendable {
  case deviceNotFound
  case interfaceUnusable
  case usbFailure(Int32)
  case unsupportedBitrate(Int)
  case fdUnsupported
  case channelUnavailable(Int)
  case invalidReply

  public var errorDescription: String? {
    switch self {
    case .deviceNotFound: return L10n.text("The CAN interface is no longer connected.", table: "CANInterfaces")
    case .interfaceUnusable:
      return L10n.text("The USB CAN interface could not be opened. Another program may be using it.", table: "CANInterfaces")
    case .usbFailure(let code): return L10n.format("The USB CAN interface reported an error (0x%08X).", table: "CANInterfaces", Int(UInt32(bitPattern: code)))
    case .unsupportedBitrate(let rate):
      return L10n.format("The CAN interface cannot be set to %d bit/s with its clock.", table: "CANInterfaces", rate)
    case .fdUnsupported: return L10n.text("This CAN interface does not support CAN FD.", table: "CANInterfaces")
    case .channelUnavailable(let channel): return L10n.format("The CAN interface has no channel %d.", table: "CANInterfaces", channel)
    case .invalidReply: return L10n.text("The CAN interface sent data that is not valid for its protocol.", table: "CANInterfaces")
    }
  }
}

// MARK: - Protocol layer

/// The gs_usb protocol of candleLight, CANable, CANtact and compatible USB CAN interfaces,
/// as defined by the Linux `gs_usb` driver. Every multi-byte field is little-endian.
public enum GSUSB {
  /// Vendor control requests (`bRequest`). `wValue` carries the channel.
  public enum Request: UInt8, Sendable {
    case hostFormat = 0, bitTiming = 1, mode = 2, bitTimingConstants = 4, deviceConfig = 5
    case dataBitTiming = 10, bitTimingConstantsExtended = 11
  }

  /// Bits shared by the feature word a device reports and the flags a host sets when it starts a channel.
  public struct Flags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let listenOnly = Flags(rawValue: 1 << 0)
    public static let loopBack = Flags(rawValue: 1 << 1)
    public static let tripleSample = Flags(rawValue: 1 << 2)
    public static let oneShot = Flags(rawValue: 1 << 3)
    public static let hardwareTimestamp = Flags(rawValue: 1 << 4)
    public static let identify = Flags(rawValue: 1 << 5)
    public static let padPackets = Flags(rawValue: 1 << 7)
    public static let fd = Flags(rawValue: 1 << 8)
    public static let extendedConstants = Flags(rawValue: 1 << 10)
    public static let termination = Flags(rawValue: 1 << 11)
    public static let busErrorReporting = Flags(rawValue: 1 << 12)
  }

  /// The value a host writes so the device knows the host byte order.
  public static let hostFormat: [UInt8] = [0xEF, 0xBE, 0x00, 0x00]
  public static let deviceConfigLength = 12
  public static let constantsLength = 40
  public static let extendedConstantsLength = 72

  public static func modePayload(start: Bool, flags: Flags = []) -> [UInt8] { le(start ? 1 : 0) + le(flags.rawValue) }

  /// Channels of the device, from its DEVICE_CONFIG reply (which stores the count minus one).
  public static func channelCount(deviceConfig bytes: [UInt8]) -> Int? {
    bytes.count >= deviceConfigLength ? Int(bytes[3]) + 1 : nil
  }

  static func le(_ value: UInt32) -> [UInt8] {
    [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)]
  }
  static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
  }

  /// The bulk endpoints of one interface, read from a raw configuration descriptor.
  public static func bulkEndpoints(configuration bytes: [UInt8], interface number: UInt8) -> (input: UInt8, output: UInt8)? {
    var offset = 0
    var inside = false
    var input: UInt8?
    var output: UInt8?
    while offset + 2 <= bytes.count {
      let length = Int(bytes[offset])
      // A zero or overlong descriptor length would loop forever or read past the end.
      guard length >= 2, offset + length <= bytes.count else { break }
      let type = bytes[offset + 1]
      if type == 0x04, length >= 9 {
        // Only the default alternate setting is used.
        inside = bytes[offset + 2] == number && bytes[offset + 3] == 0
      } else if type == 0x05, length >= 7, inside, bytes[offset + 3] & 0x03 == 0x02 {
        let address = bytes[offset + 2]
        if address & 0x80 != 0 { input = input ?? address } else { output = output ?? address }
      }
      offset += length
    }
    guard let input, let output else { return nil }
    return (input, output)
  }
}

/// The ranges a CAN controller accepts for its bit-timing registers.
public struct GSUSBTimingLimits: Sendable, Equatable {
  public var tseg1: ClosedRange<Int>
  public var tseg2: ClosedRange<Int>
  public var sjwMax: Int
  public var brp: ClosedRange<Int>
  public var brpIncrement: Int
  public init(tseg1: ClosedRange<Int>, tseg2: ClosedRange<Int>, sjwMax: Int, brp: ClosedRange<Int>, brpIncrement: Int = 1) {
    self.tseg1 = tseg1
    self.tseg2 = tseg2
    self.sjwMax = sjwMax
    self.brp = brp
    self.brpIncrement = brpIncrement
  }

  /// Eight consecutive words: tseg1 min/max, tseg2 min/max, sjw max, brp min/max/increment.
  init?(_ bytes: [UInt8], at offset: Int) {
    guard bytes.count >= offset + 32 else { return nil }
    let word = { (index: Int) in Int(GSUSB.u32(bytes, offset + index * 4)) }
    guard word(0) <= word(1), word(2) <= word(3), word(5) >= 1, word(5) <= word(6), word(7) >= 1 else { return nil }
    self.init(tseg1: word(0)...word(1), tseg2: word(2)...word(3), sjwMax: word(4), brp: word(5)...word(6), brpIncrement: word(7))
  }
}

/// What a channel can do: its features, the controller clock and the timing limits of both phases.
public struct GSUSBCapabilities: Sendable, Equatable {
  public let features: GSUSB.Flags
  public let clock: Int
  public let nominal: GSUSBTimingLimits
  /// Limits of the CAN FD data phase. Devices without extended constants use the nominal ones.
  public let data: GSUSBTimingLimits

  public init(features: GSUSB.Flags, clock: Int, nominal: GSUSBTimingLimits, data: GSUSBTimingLimits? = nil) {
    self.features = features
    self.clock = clock
    self.nominal = nominal
    self.data = data ?? nominal
  }

  /// Parses a BT_CONST (40 bytes) or BT_CONST_EXT (72 bytes) reply.
  public init?(constants bytes: [UInt8]) {
    guard bytes.count >= GSUSB.constantsLength, let nominal = GSUSBTimingLimits(bytes, at: 8) else { return nil }
    let clock = GSUSB.u32(bytes, 4)
    guard clock > 0, clock <= 1_000_000_000 else { return nil }
    let data = bytes.count >= GSUSB.extendedConstantsLength ? GSUSBTimingLimits(bytes, at: 40) : nil
    self.init(features: .init(rawValue: GSUSB.u32(bytes, 0)), clock: Int(clock), nominal: nominal, data: data)
  }
}

public struct GSUSBBitTiming: Sendable, Equatable {
  public let propSeg: Int
  public let phaseSeg1: Int
  public let phaseSeg2: Int
  public let sjw: Int
  public let brp: Int

  public init(propSeg: Int, phaseSeg1: Int, phaseSeg2: Int, sjw: Int, brp: Int) {
    self.propSeg = propSeg
    self.phaseSeg1 = phaseSeg1
    self.phaseSeg2 = phaseSeg2
    self.sjw = sjw
    self.brp = brp
  }

  /// Time quanta in one bit, including the synchronisation quantum.
  public var quanta: Int { 1 + propSeg + phaseSeg1 + phaseSeg2 }
  public var samplePoint: Double { Double(1 + propSeg + phaseSeg1) / Double(quanta) }
  public func bitrate(clock: Int) -> Int { clock / (brp * quanta) }
  /// The BITTIMING / DATA_BITTIMING payload.
  public var encoded: [UInt8] { [propSeg, phaseSeg1, phaseSeg2, sjw, brp].flatMap { GSUSB.le(UInt32(clamping: $0)) } }

  /// Sample points this app aims for: late in the bit for the arbitration phase, earlier for the fast data phase.
  public static let nominalSamplePoint = 0.875
  public static func dataSamplePoint(for bitrate: Int) -> Double { bitrate > 2_000_000 ? 0.75 : 0.8 }

  /// The timing that hits `bitrate` exactly with the sample point nearest to `samplePoint`,
  /// or nil when the clock cannot produce the rate. Among equals the finest resolution wins.
  public static func calculate(clock: Int, bitrate: Int, samplePoint: Double, limits: GSUSBTimingLimits) -> GSUSBBitTiming? {
    guard clock > 0, bitrate > 0, limits.brpIncrement > 0, limits.brp.lowerBound > 0, limits.tseg1.lowerBound >= 1,
      limits.tseg2.lowerBound >= 1, (0.5..<1).contains(samplePoint)
    else { return nil }
    var best: (timing: GSUSBBitTiming, error: Double)?
    // A device may report any range. The search stays bounded whatever it claims.
    for brp in stride(from: limits.brp.lowerBound, through: min(limits.brp.upperBound, 4096), by: limits.brpIncrement) {
      let divisor = brp * bitrate
      guard divisor <= clock else { break }
      guard clock % divisor == 0 else { continue }
      let quanta = clock / divisor
      if quanta < 1 + limits.tseg1.lowerBound + limits.tseg2.lowerBound { break }
      guard quanta <= 1 + limits.tseg1.upperBound + limits.tseg2.upperBound else { continue }
      var tseg2 = quanta - Int((Double(quanta) * samplePoint).rounded())
      tseg2 = min(max(tseg2, limits.tseg2.lowerBound), limits.tseg2.upperBound)
      var tseg1 = quanta - 1 - tseg2
      if tseg1 > limits.tseg1.upperBound {
        tseg1 = limits.tseg1.upperBound
        tseg2 = quanta - 1 - tseg1
      }
      guard limits.tseg1.contains(tseg1), limits.tseg2.contains(tseg2) else { continue }
      let error = abs(Double(1 + tseg1) / Double(quanta) - samplePoint)
      guard best == nil || error < (best?.error ?? 0) - 1e-9 else { continue }
      let propSeg = tseg1 / 2
      let timing = GSUSBBitTiming(propSeg: propSeg, phaseSeg1: tseg1 - propSeg, phaseSeg2: tseg2,
        sjw: max(1, min(limits.sjwMax, tseg2, 4)), brp: brp)
      best = (timing, error)
    }
    return best?.timing
  }
}

/// One frame as it travels over the bulk endpoints: 20 bytes classic, 76 bytes CAN FD,
/// four more when the device appends hardware timestamps.
public struct GSUSBHostFrame: Sendable, Equatable {
  /// The echo identifier of a frame received from the bus. Any other value returns a transmitted frame.
  public static let receivedEchoID: UInt32 = 0xFFFF_FFFF
  public static let extendedFlag: UInt32 = 0x8000_0000
  public static let remoteFlag: UInt32 = 0x4000_0000
  public static let errorFlag: UInt32 = 0x2000_0000
  public static let overflow: UInt8 = 1 << 0
  public static let fd: UInt8 = 1 << 1
  public static let bitRateSwitch: UInt8 = 1 << 2
  public static let headerLength = 12
  public static let classicLength = 20
  public static let fdLength = 76

  public var echoID: UInt32
  /// The identifier with the extended, remote and error bits in its top three bits.
  public var canID: UInt32
  public var dlc: UInt8
  public var channel: UInt8
  public var flags: UInt8
  public var data: [UInt8]
  public var timestamp: UInt32?

  public var isEcho: Bool { echoID != Self.receivedEchoID }

  /// The data frame this carries, or nil for remote and error frames and impossible identifiers.
  public var frame: CANFrame? {
    guard canID & (Self.remoteFlag | Self.errorFlag) == 0 else { return nil }
    let extended = canID & Self.extendedFlag != 0
    let id = canID & 0x1FFF_FFFF
    guard extended || id <= 0x7FF else { return nil }
    let isFD = flags & Self.fd != 0
    let length = isFD ? CANFrame.fdLengths[Int(dlc & 0x0F)] : min(Int(dlc), 8)
    guard data.count >= length else { return nil }
    return CANFrame(id: id, data: Array(data.prefix(length)), extended: extended, fd: isFD)
  }

  /// Bytes for the bulk-out endpoint. A channel started in CAN FD mode takes every frame in the long layout.
  public static func encode(_ frame: CANFrame, echoID: UInt32, channel: UInt8 = 0, fdLayout: Bool, bitRateSwitch: Bool = true) -> [UInt8]? {
    guard frame.isValid, fdLayout || !frame.isFD else { return nil }
    let dlc = frame.isFD ? CANFrame.fdLengths.firstIndex(of: frame.data.count) ?? 0 : frame.data.count
    let flags = frame.isFD ? Self.fd | (bitRateSwitch ? Self.bitRateSwitch : 0) : 0
    let payload = fdLayout ? 64 : 8
    return GSUSB.le(echoID) + GSUSB.le(frame.id | (frame.isExtended ? extendedFlag : 0)) + [UInt8(dlc), channel, flags, 0]
      + frame.data + Array(repeating: 0, count: payload - frame.data.count)
  }
}

/// Rebuilds host frames from bulk-in data, which may arrive split or with several frames in one read.
public struct GSUSBFrameAssembler: Sendable {
  private var pending: [UInt8] = []
  private let trailer: Int
  private let fdChannel: Bool
  /// Bytes thrown away because they could not start a frame.
  public private(set) var discarded = 0

  /// `fdChannel` accepts a classic frame that the device sent zero-padded to the CAN FD size.
  public init(hardwareTimestamps: Bool = false, fdChannel: Bool = false) {
    trailer = hardwareTimestamps ? 4 : 0
    self.fdChannel = fdChannel
  }

  public var hasPartialFrame: Bool { !pending.isEmpty }
  /// Drops an unfinished frame. A frame never straddles an idle bus, so this resynchronises.
  public mutating func reset() {
    discarded += pending.count
    pending = []
  }

  public mutating func append(_ bytes: [UInt8]) -> [GSUSBHostFrame] {
    pending.append(contentsOf: bytes)
    var frames: [GSUSBHostFrame] = []
    var offset = 0
    while pending.count - offset >= GSUSBHostFrame.headerLength {
      let dlc = pending[offset + 8]
      let flags = pending[offset + 10]
      let isFD = flags & GSUSBHostFrame.fd != 0
      // A length code above 15, or above 8 without the FD flag being plausible, cannot start a frame.
      guard dlc <= 15, flags & 0xF0 == 0 else {
        discarded += pending.count - offset
        offset = pending.count
        break
      }
      let payload = isFD ? 64 : 8
      let total = GSUSBHostFrame.headerLength + payload + trailer
      guard pending.count - offset >= total else { break }
      let body = offset + GSUSBHostFrame.headerLength
      frames.append(.init(echoID: GSUSB.u32(pending, offset), canID: GSUSB.u32(pending, offset + 4), dlc: dlc,
        channel: pending[offset + 9], flags: flags, data: Array(pending[body..<(body + payload)]),
        timestamp: trailer > 0 ? GSUSB.u32(pending, body + payload) : nil))
      offset += total
      // Some firmware sends every frame of a CAN FD channel in the long layout. The filler of a
      // classic frame then runs exactly to the end of the transfer and is not a frame of its own.
      let filler = GSUSBHostFrame.fdLength - GSUSBHostFrame.classicLength
      if fdChannel, !isFD, pending.count - offset == filler, pending[offset...].allSatisfy({ $0 == 0 }) { offset += filler }
    }
    pending.removeFirst(offset)
    return frames
  }
}

// MARK: - Bus

/// The USB side of a gs_usb interface: vendor control requests to the interface and its two bulk endpoints.
public protocol GSUSBDevice: Sendable {
  func open() async throws
  func controlOut(request: UInt8, value: UInt16, data: [UInt8]) async throws
  func controlIn(request: UInt8, value: UInt16, length: Int) async throws -> [UInt8]
  /// One bulk-in transfer, or empty when nothing arrived within `timeout`.
  func bulkRead(timeout: Duration) async throws -> [UInt8]
  func bulkWrite(_ bytes: [UInt8], timeout: Duration) async throws
  func close() async
}

/// A CAN bus on a gs_usb interface. Carries 11-bit and 29-bit frames, and CAN FD when a data bit rate is set.
public actor GSUSBBus: CANBus {
  /// Frames the device may hold unconfirmed, as in the Linux driver.
  static let transmitSlots: UInt32 = 10
  private let device: any GSUSBDevice
  private let bitrate: Int
  private let dataBitrate: Int?
  private let channel: UInt8
  private let listenOnly: Bool
  private var assembler = GSUSBFrameAssembler()
  private var frames: [CANFrame] = []
  private var inFlight: Set<UInt32> = []
  private var opened = false
  public private(set) var capabilities: GSUSBCapabilities?
  public private(set) var timing: GSUSBBitTiming?
  public private(set) var dataTiming: GSUSBBitTiming?

  public init(device: any GSUSBDevice, bitsPerSecond: Int, dataBitsPerSecond: Int? = nil, channel: UInt8 = 0, listenOnly: Bool = false) {
    self.device = device
    self.bitrate = bitsPerSecond
    self.dataBitrate = dataBitsPerSecond
    self.channel = channel
    self.listenOnly = listenOnly
  }
  public init(device: any GSUSBDevice, bitrate: CANBitrate = .kbit500, fdDataBitrate: CANFDDataBitrate? = nil, channel: UInt8 = 0) {
    self.init(device: device, bitsPerSecond: bitrate.bitsPerSecond, dataBitsPerSecond: fdDataBitrate?.bitsPerSecond, channel: channel)
  }

  public func open() async throws {
    try await device.open()
    do {
      try await configure()
      opened = true
    } catch {
      await device.close()
      throw error
    }
  }

  private func configure() async throws {
    assembler = GSUSBFrameAssembler(fdChannel: dataBitrate != nil)
    frames = []
    inFlight = []
    let value = UInt16(channel)
    try await device.controlOut(request: GSUSB.Request.hostFormat.rawValue, value: 1, data: GSUSB.hostFormat)
    let config = try await device.controlIn(request: GSUSB.Request.deviceConfig.rawValue, value: 1, length: GSUSB.deviceConfigLength)
    guard let channels = GSUSB.channelCount(deviceConfig: config) else { throw CANInterfaceError.invalidReply }
    guard Int(channel) < channels else { throw CANInterfaceError.channelUnavailable(Int(channel)) }
    let basic = try await device.controlIn(request: GSUSB.Request.bitTimingConstants.rawValue, value: value, length: GSUSB.constantsLength)
    guard var capabilities = GSUSBCapabilities(constants: basic) else { throw CANInterfaceError.invalidReply }
    if dataBitrate != nil {
      guard capabilities.features.contains(.fd) else { throw CANInterfaceError.fdUnsupported }
      if capabilities.features.contains(.extendedConstants) {
        let extended = try await device.controlIn(request: GSUSB.Request.bitTimingConstantsExtended.rawValue, value: value,
          length: GSUSB.extendedConstantsLength)
        guard extended.count >= GSUSB.extendedConstantsLength, let parsed = GSUSBCapabilities(constants: extended) else {
          throw CANInterfaceError.invalidReply
        }
        capabilities = parsed
      }
    }
    guard let timing = GSUSBBitTiming.calculate(clock: capabilities.clock, bitrate: bitrate,
      samplePoint: GSUSBBitTiming.nominalSamplePoint, limits: capabilities.nominal)
    else { throw CANInterfaceError.unsupportedBitrate(bitrate) }
    var dataTiming: GSUSBBitTiming?
    if let dataBitrate {
      dataTiming = GSUSBBitTiming.calculate(clock: capabilities.clock, bitrate: dataBitrate,
        samplePoint: GSUSBBitTiming.dataSamplePoint(for: dataBitrate), limits: capabilities.data)
      guard dataTiming != nil else { throw CANInterfaceError.unsupportedBitrate(dataBitrate) }
    }
    // Stopping first makes the timing requests valid whatever state the channel was left in.
    try await device.controlOut(request: GSUSB.Request.mode.rawValue, value: value, data: GSUSB.modePayload(start: false))
    try await device.controlOut(request: GSUSB.Request.bitTiming.rawValue, value: value, data: timing.encoded)
    if let dataTiming {
      try await device.controlOut(request: GSUSB.Request.dataBitTiming.rawValue, value: value, data: dataTiming.encoded)
    }
    var flags: GSUSB.Flags = dataTiming == nil ? [] : .fd
    if listenOnly {
      guard capabilities.features.contains(.listenOnly) else { throw CANInterfaceError.invalidReply }
      flags.insert(.listenOnly)
    }
    try await device.controlOut(request: GSUSB.Request.mode.rawValue, value: value, data: GSUSB.modePayload(start: true, flags: flags))
    self.capabilities = capabilities
    self.timing = timing
    self.dataTiming = dataTiming
  }

  public func send(_ frame: CANFrame) async throws {
    guard opened else { throw TransportError.notConnected }
    guard !listenOnly, frame.isValid, !frame.isFD || dataBitrate != nil else { throw TransportError.prohibitedCommand }
    // The device confirms each frame by echoing it. Waiting for a free slot keeps a long
    // multi-frame request from overrunning its transmit buffer.
    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
    while inFlight.count >= Int(Self.transmitSlots) {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw TransportError.timedOut }
      try await pump(timeout: .milliseconds(5))
    }
    guard let slot = (0..<Self.transmitSlots).first(where: { !inFlight.contains($0) }),
      let bytes = GSUSBHostFrame.encode(frame, echoID: slot, channel: channel, fdLayout: dataBitrate != nil)
    else { throw TransportError.prohibitedCommand }
    try await device.bulkWrite(bytes, timeout: .seconds(1))
    inFlight.insert(slot)
  }

  public func receive(timeout: Duration) async throws -> CANFrame? {
    guard opened else { throw TransportError.notConnected }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while frames.isEmpty {
      try Task.checkCancellation()
      // One read always happens, so a zero timeout still drains what the interface buffered.
      let remaining = clock.now.duration(to: deadline)
      try await pump(timeout: max(.zero, min(remaining, .milliseconds(20))))
      if frames.isEmpty, remaining <= .zero { return nil }
    }
    return frames.removeFirst()
  }

  public func close() async {
    if opened {
      try? await device.controlOut(request: GSUSB.Request.mode.rawValue, value: UInt16(channel), data: GSUSB.modePayload(start: false))
    }
    opened = false
    inFlight = []
    frames = []
    await device.close()
  }

  private func pump(timeout: Duration) async throws {
    let bytes = try await device.bulkRead(timeout: timeout)
    guard !bytes.isEmpty else {
      assembler.reset()
      return
    }
    guard bytes.count <= 65_536 else { throw TransportError.responseTooLarge }
    for host in assembler.append(bytes) where host.channel == channel {
      if host.isEcho {
        inFlight.remove(host.echoID)
      } else if let frame = host.frame {
        // A reader that stopped listening must not grow the queue without limit.
        if frames.count >= 4096 { frames.removeFirst() }
        frames.append(frame)
      }
    }
  }
}

// MARK: - macOS USB layer (compiles and is defensive, but has not been run against hardware)

public struct GSUSBDeviceInfo: Sendable, Hashable, Identifiable {
  public let vendorID: UInt16
  public let productID: UInt16
  /// The port the device is plugged into. Stable while it stays connected.
  public let locationID: UInt32
  public let name: String
  public let serialNumber: String?
  public var id: String { String(format: "%04x:%04x@%08x", vendorID, productID, locationID) }

  public init(vendorID: UInt16, productID: UInt16, locationID: UInt32, name: String, serialNumber: String? = nil) {
    self.vendorID = vendorID
    self.productID = productID
    self.locationID = locationID
    self.name = name
    self.serialNumber = serialNumber
  }

  /// Parses the text produced by `id`.
  public init?(identifier: String, name: String = "") {
    let parts = identifier.split(whereSeparator: { $0 == ":" || $0 == "@" })
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 4, parts[2].count == 8,
      let vendor = UInt16(parts[0], radix: 16), let product = UInt16(parts[1], radix: 16), let location = UInt32(parts[2], radix: 16)
    else { return nil }
    self.init(vendorID: vendor, productID: product, locationID: location, name: name)
  }
}

public enum GSUSBDiscovery {
  /// USB identifiers the Linux gs_usb driver binds to.
  public static let knownIDs: [(vendor: UInt16, product: UInt16)] = [
    (0x1D50, 0x606F),  // candleLight, CANable and CANtact with gs_usb firmware
    (0x1209, 0x2323),  // candleLight
    (0x1CD2, 0x606F),  // CES CANext FD
    (0x16D0, 0x10B8),  // ABE CANdebugger FD
    (0x16D0, 0x0F30),  // Xylanta SAINT3
    (0x1209, 0xCA01)  // CANnectivity
  ]
  public static func isKnown(vendor: UInt16, product: UInt16) -> Bool { knownIDs.contains { $0.vendor == vendor && $0.product == product } }

  /// Connected gs_usb interfaces. Empty when none is attached or the registry cannot be read.
  public static func devices() -> [GSUSBDeviceInfo] {
    var found: [GSUSBDeviceInfo] = []
    forEachDevice { _, info in
      found.append(info)
      return found.count < 32
    }
    return found.sorted { $0.id < $1.id }
  }

  /// Calls `body` for each attached gs_usb device until it returns false. The service is only valid inside the call.
  static func forEachDevice(_ body: (io_service_t, GSUSBDeviceInfo) -> Bool) {
    var iterator: io_iterator_t = 0
    guard let matching = IOServiceMatching("IOUSBHostDevice"),
      IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
    else { return }
    defer { IOObjectRelease(iterator) }
    var proceed = true
    while proceed {
      let service = IOIteratorNext(iterator)
      guard service != 0 else { break }
      defer { IOObjectRelease(service) }
      guard let vendor = number(service, "idVendor"), let product = number(service, "idProduct"),
        let location = number(service, "locationID"), vendor <= 0xFFFF, product <= 0xFFFF,
        isKnown(vendor: UInt16(vendor), product: UInt16(product))
      else { continue }
      let name = string(service, "USB Product Name") ?? L10n.text("USB CAN interface", table: "CANInterfaces")
      proceed = body(service, .init(vendorID: UInt16(vendor), productID: UInt16(product), locationID: UInt32(truncatingIfNeeded: location),
        name: String(name.prefix(64)), serialNumber: string(service, "USB Serial Number").map { String($0.prefix(64)) }))
    }
  }

  static func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
    (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
  }
  static func string(_ entry: io_registry_entry_t, _ key: String) -> String? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
  }
}

/// A gs_usb interface reached through IOUSBHost. Needs no entitlement outside the App Sandbox.
/// The blocking USB calls run on a private queue, and a dedicated thread keeps one bulk read pending.
public final class IOKitGSUSBDevice: GSUSBDevice, @unchecked Sendable {
  private let info: GSUSBDeviceInfo
  private let queue = DispatchQueue(label: "vector.gsusb.io")
  private let lock = NSLock()
  private var connection: Connection?

  public init(_ info: GSUSBDeviceInfo) { self.info = info }
  deinit { connection?.shutDown() }

  public func open() async throws {
    await close()
    let info = self.info
    let opened = try await run { try Connection(info) }
    lock.withLock { connection = opened }
  }

  public func controlOut(request: UInt8, value: UInt16, data: [UInt8]) async throws {
    let connection = try current()
    try await run { _ = try connection.control(type: 0x41, request: request, value: value, data: data, length: data.count) }
  }

  public func controlIn(request: UInt8, value: UInt16, length: Int) async throws -> [UInt8] {
    guard (0...4096).contains(length) else { throw CANInterfaceError.invalidReply }
    let connection = try current()
    return try await run { try connection.control(type: 0xC1, request: request, value: value, data: [], length: length) }
  }

  public func bulkRead(timeout: Duration) async throws -> [UInt8] {
    let connection = try current()
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while true {
      try Task.checkCancellation()
      if let transfer = try connection.nextTransfer() { return transfer }
      guard ContinuousClock.now < deadline else { return [] }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  public func bulkWrite(_ bytes: [UInt8], timeout: Duration) async throws {
    let connection = try current()
    let seconds = min(max(Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18, 0.05), 10)
    try await run { try connection.write(bytes, timeout: seconds) }
  }

  public func close() async {
    let closing = lock.withLock { () -> Connection? in
      defer { connection = nil }
      return connection
    }
    guard let closing else { return }
    _ = try? await run { closing.shutDown() }
  }

  private func current() throws -> Connection {
    guard let connection = lock.withLock({ connection }) else { throw TransportError.notConnected }
    return connection
  }

  private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try work() }) }
    }
  }

  /// The opened interface and its pipes. IOUSBHost objects are not Sendable; every use is serialised
  /// by the owner's queue except the reader thread, which owns the bulk-in pipe alone.
  private final class Connection: @unchecked Sendable {
    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    private let number: UInt16
    private let lock = NSLock()
    private var transfers: [[UInt8]] = []
    private var failure: Int32?
    private var stopped = false

    init(_ info: GSUSBDeviceInfo) throws {
      var opened: IOUSBHostInterface?
      GSUSBDiscovery.forEachDevice { service, candidate in
        guard candidate.id == info.id else { return true }
        opened = Self.openInterface(of: service)
        return false
      }
      guard let opened else {
        throw GSUSBDiscovery.devices().contains(where: { $0.id == info.id }) ? CANInterfaceError.interfaceUnusable : CANInterfaceError.deviceNotFound
      }
      let configuration = opened.configurationDescriptor
      let total = Int(configuration.pointee.wTotalLength)
      let number = opened.interfaceDescriptor.pointee.bInterfaceNumber
      guard (9...4096).contains(total) else {
        opened.destroy()
        throw CANInterfaceError.interfaceUnusable
      }
      let bytes = [UInt8](UnsafeRawBufferPointer(start: UnsafeRawPointer(configuration), count: total))
      guard let endpoints = GSUSB.bulkEndpoints(configuration: bytes, interface: number),
        let input = try? opened.copyPipe(withAddress: Int(endpoints.input)),
        let output = try? opened.copyPipe(withAddress: Int(endpoints.output))
      else {
        opened.destroy()
        throw CANInterfaceError.interfaceUnusable
      }
      self.interface = opened
      self.input = input
      self.output = output
      self.number = UInt16(number)
      let thread = Thread { [self] in readLoop() }
      thread.name = "vector.gsusb.read"
      thread.start()
    }

    /// The vendor-specific interface of the device. Firmware also exposes a DFU interface, which is skipped.
    private static func openInterface(of device: io_service_t) -> IOUSBHostInterface? {
      var children: io_iterator_t = 0
      guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { return nil }
      defer { IOObjectRelease(children) }
      while true {
        let child = IOIteratorNext(children)
        guard child != 0 else { return nil }
        defer { IOObjectRelease(child) }
        guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0, GSUSBDiscovery.number(child, "bInterfaceClass") == 0xFF else { continue }
        if let interface = try? IOUSBHostInterface(__ioService: child, options: [], queue: nil, interestHandler: nil) { return interface }
      }
    }

    func control(type: UInt8, request: UInt8, value: UInt16, data: [UInt8], length: Int) throws -> [UInt8] {
      guard !lock.withLock({ stopped }) else { throw TransportError.notConnected }
      let setup = IOUSBDeviceRequest(bmRequestType: type, bRequest: request, wValue: value, wIndex: number, wLength: UInt16(clamping: length))
      let buffer = NSMutableData(length: length) ?? NSMutableData()
      if !data.isEmpty { buffer.replaceBytes(in: NSRange(location: 0, length: min(data.count, length)), withBytes: data) }
      var transferred = 0
      do {
        try interface.__send(setup, data: length > 0 ? buffer : nil, bytesTransferred: &transferred, completionTimeout: 1)
      } catch { throw CANInterfaceError.usbFailure(Int32(truncatingIfNeeded: (error as NSError).code)) }
      guard type & 0x80 != 0 else { return [] }
      return Array([UInt8](buffer as Data).prefix(max(0, min(transferred, length))))
    }

    func write(_ bytes: [UInt8], timeout: TimeInterval) throws {
      guard !lock.withLock({ stopped }) else { throw TransportError.notConnected }
      let buffer = NSMutableData(bytes: bytes, length: bytes.count)
      var transferred = 0
      do {
        try output.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: timeout)
      } catch { throw CANInterfaceError.usbFailure(Int32(truncatingIfNeeded: (error as NSError).code)) }
      guard transferred == bytes.count else { throw TransportError.timedOut }
    }

    func nextTransfer() throws -> [UInt8]? {
      try lock.withLock {
        if !transfers.isEmpty { return transfers.removeFirst() }
        if let failure { throw failure == kIOReturnNotResponding || failure == kIOReturnNoDevice ? TransportError.disconnected : CANInterfaceError.usbFailure(failure) }
        if stopped { throw TransportError.notConnected }
        return nil
      }
    }

    /// Keeps one read pending without a timeout, so no transfer is cut short. `shutDown` aborts it.
    private func readLoop() {
      var errors = 0
      while !lock.withLock({ stopped }) {
        guard let buffer = NSMutableData(length: 4096) else { break }
        var transferred = 0
        do {
          try input.__sendIORequest(with: buffer, bytesTransferred: &transferred, completionTimeout: 0)
          errors = 0
        } catch {
          let code = Int32(truncatingIfNeeded: (error as NSError).code)
          if lock.withLock({ stopped }) || code == kIOReturnAborted { break }
          errors += 1
          // A stalled endpoint is cleared once; a device that keeps failing is gone.
          if errors > 3 || (try? input.clearStall()) == nil {
            lock.withLock { failure = code }
            break
          }
        }
        guard transferred > 0 else { continue }
        let bytes = Array([UInt8](buffer as Data).prefix(min(transferred, 4096)))
        lock.withLock {
          // The bus drains this continuously. A stalled reader loses the oldest data, not memory.
          if transfers.count >= 2048 { transfers.removeFirst() }
          transfers.append(bytes)
        }
      }
    }

    func shutDown() {
      let already = lock.withLock { () -> Bool in
        defer { stopped = true }
        return stopped
      }
      guard !already else { return }
      try? input.__abort(with: .synchronous)
      try? output.__abort(with: .synchronous)
      interface.destroy()
    }
  }
}
