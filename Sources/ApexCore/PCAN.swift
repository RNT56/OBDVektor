import Darwin
import Foundation

/// Constants of the PEAK PCANBasic API, which the MacCAN PCBUSB library implements on macOS.
public enum PCAN {
  /// Channel handles PCAN_USBBUS1 … PCAN_USBBUS8.
  public static let usbChannels: [UInt16] = Array(0x51...0x58)
  public static let installURL = "https://www.mac-can.com"
  /// The only places the library is loaded from. Never the working directory or a search path.
  public static let libraryPaths = ["/usr/local/lib/libPCBUSB.dylib", "/opt/homebrew/lib/libPCBUSB.dylib"]

  public enum Status {
    public static let ok: UInt32 = 0
    public static let transmitBufferFull: UInt32 = 0x0001
    public static let overrun: UInt32 = 0x0002
    public static let busLight: UInt32 = 0x0004
    public static let busHeavy: UInt32 = 0x0008
    public static let busOff: UInt32 = 0x0010
    public static let receiveQueueEmpty: UInt32 = 0x0020
    public static let receiveQueueOverrun: UInt32 = 0x0040
    public static let transmitQueueFull: UInt32 = 0x0080
    public static let noDriver: UInt32 = 0x0200
    public static let hardwareInUse: UInt32 = 0x0400
    public static let illegalHardware: UInt32 = 0x1400
    public static let notInitialized: UInt32 = 0x400_0000
    public static let illegalOperation: UInt32 = 0x800_0000
  }

  public enum MessageType {
    public static let standard: UInt8 = 0x00
    public static let remote: UInt8 = 0x01
    public static let extended: UInt8 = 0x02
    public static let fd: UInt8 = 0x04
    public static let bitRateSwitch: UInt8 = 0x08
    public static let echo: UInt8 = 0x20
    public static let errorFrame: UInt8 = 0x40
    public static let status: UInt8 = 0x80
  }

  static let channelCondition: UInt8 = 0x0D
  static let channelAvailable: UInt32 = 0x01

  /// BTR0BTR1 register values for the classic SJA1000 timing (sample point 87.5 %).
  public static func btr0btr1(bitsPerSecond: Int) -> UInt16? {
    switch bitsPerSecond {
    case 1_000_000: 0x0014
    case 500_000: 0x001C
    case 250_000: 0x011C
    case 125_000: 0x031C
    default: nil
    }
  }

  /// The bit-rate text of `CAN_InitializeFD` for the 80 MHz clock of PCAN-USB FD interfaces:
  /// 16 quanta per nominal bit sampled at 87.5 %, data phase at 80 % (2 Mbit/s) or 75 % (5 Mbit/s).
  public static func fdBitrate(bitsPerSecond: Int, dataBitsPerSecond: Int) -> String? {
    guard [125_000, 250_000, 500_000, 1_000_000].contains(bitsPerSecond) else { return nil }
    let data: String
    switch dataBitsPerSecond {
    case 2_000_000: data = "data_brp=4,data_tseg1=7,data_tseg2=2,data_sjw=1"
    case 5_000_000: data = "data_brp=2,data_tseg1=5,data_tseg2=2,data_sjw=1"
    default: return nil
    }
    return "f_clock_mhz=80,nom_brp=\(5_000_000 / bitsPerSecond),nom_tseg1=13,nom_tseg2=2,nom_sjw=1," + data
  }

  /// The number in "PCAN-USB 1" for a channel handle.
  public static func channelNumber(_ channel: UInt16) -> Int? { usbChannels.firstIndex(of: channel).map { $0 + 1 } }
}

public enum PCANError: LocalizedError, Equatable, Sendable {
  case libraryMissing
  case incompatibleLibrary(String)
  case unsupportedBitrate
  case status(UInt32)

  public var errorDescription: String? {
    switch self {
    case .libraryMissing:
      return L10n.format("PCAN interfaces need the MacCAN PCBUSB library, which is not installed. Download it from %@ and install libPCBUSB.dylib into /usr/local/lib.", table: "CANInterfaces", PCAN.installURL)
    case .incompatibleLibrary(let path):
      return L10n.format("The PCBUSB library at %@ could not be loaded or lacks required functions. Install a current version from %@.", table: "CANInterfaces", path, PCAN.installURL)
    case .unsupportedBitrate: return L10n.text("The PCAN interface does not support this bit rate.", table: "CANInterfaces")
    case .status(let code):
      if code & PCAN.Status.busOff != 0 { return L10n.text("The PCAN interface went bus-off. Check the bit rate and the wiring.", table: "CANInterfaces") }
      // The "illegal" codes share bits with "in use", so the whole field is compared.
      if code & 0x1C00 == PCAN.Status.hardwareInUse { return L10n.text("The PCAN interface is in use by another program.", table: "CANInterfaces") }
      if code & 0x1C00 == PCAN.Status.illegalHardware || code & PCAN.Status.noDriver != 0 {
        return L10n.text("The PCAN interface was not found. Check the USB connection.", table: "CANInterfaces")
      }
      if code & PCAN.Status.illegalOperation != 0 { return L10n.text("The PCAN interface does not support this operation. CAN FD needs a PCAN-USB FD interface.", table: "CANInterfaces") }
      return L10n.format("The PCAN interface reported an error (0x%X).", table: "CANInterfaces", Int(code))
    }
  }
}

/// A CAN message as PCANBasic describes it. `type` holds the PCAN_MESSAGE_* bits.
public struct PCANMessage: Sendable, Equatable {
  public var id: UInt32
  public var type: UInt8
  public var data: [UInt8]
  public init(id: UInt32, type: UInt8, data: [UInt8]) {
    self.id = id
    self.type = type
    self.data = data
  }

  public init?(_ frame: CANFrame, fdChannel: Bool) {
    guard frame.isValid, fdChannel || !frame.isFD else { return nil }
    var type = frame.isExtended ? PCAN.MessageType.extended : PCAN.MessageType.standard
    if frame.isFD { type |= PCAN.MessageType.fd | PCAN.MessageType.bitRateSwitch }
    self.init(id: frame.id, type: type, data: frame.data)
  }

  /// The data frame this carries, or nil for status, error, echo and remote messages.
  public var frame: CANFrame? {
    let skipped = PCAN.MessageType.status | PCAN.MessageType.errorFrame | PCAN.MessageType.echo | PCAN.MessageType.remote
    guard type & skipped == 0 else { return nil }
    let frame = CANFrame(id: id, data: data, extended: type & PCAN.MessageType.extended != 0, fd: type & PCAN.MessageType.fd != 0)
    return frame.isValid ? frame : nil
  }
}

/// The C layouts of `TPCANMsg` and `TPCANMsgFD` (32-bit `DWORD` identifier, as in PCBUSB 0.9 and later).
public enum PCANLayout {
  /// `{ DWORD ID; BYTE MSGTYPE; BYTE LEN; BYTE DATA[8]; }` padded to its 4-byte alignment.
  public static let messageSize = 16
  /// `{ DWORD ID; BYTE MSGTYPE; BYTE DLC; BYTE DATA[64]; }` padded to its 4-byte alignment.
  public static let fdMessageSize = 72
  /// `{ DWORD millis; WORD millis_overflow; WORD micros; }`
  public static let timestampSize = 8

  public static func encode(_ message: PCANMessage, fd: Bool) -> [UInt8]? {
    let capacity = fd ? 64 : 8
    guard message.data.count <= capacity else { return nil }
    let length: Int
    if fd {
      guard let code = CANFrame.fdLengths.firstIndex(of: message.data.count) else { return nil }
      length = code
    } else {
      length = message.data.count
    }
    var bytes = GSUSB.le(message.id) + [message.type, UInt8(length)] + message.data
    bytes += Array(repeating: 0, count: (fd ? fdMessageSize : messageSize) - bytes.count)
    return bytes
  }

  public static func decode(_ bytes: [UInt8], fd: Bool) -> PCANMessage? {
    guard bytes.count >= (fd ? fdMessageSize : messageSize) else { return nil }
    let code = Int(bytes[5])
    guard code <= (fd ? 15 : 8) else { return nil }
    let length = fd ? CANFrame.fdLengths[code] : code
    return PCANMessage(id: GSUSB.u32(bytes, 0), type: bytes[4], data: Array(bytes[6..<(6 + length)]))
  }
}

/// The PCANBasic functions the bus needs. Tests replace the real library with a fake one.
public protocol PCANLibrary: Sendable {
  func initialize(channel: UInt16, btr0btr1: UInt16) -> UInt32
  func initializeFD(channel: UInt16, bitrate: String) -> UInt32
  func uninitialize(channel: UInt16) -> UInt32
  func read(channel: UInt16, fd: Bool) -> (status: UInt32, message: PCANMessage?)
  func write(channel: UInt16, message: PCANMessage, fd: Bool) -> UInt32
  func status(channel: UInt16) -> UInt32
  /// PCAN_CHANNEL_CONDITION of a channel, or nil when the library cannot tell.
  func channelCondition(channel: UInt16) -> UInt32?
}

/// libPCBUSB loaded at run time, so the app has no link-time dependency on software the user installs.
/// Bound with the published PCANBasic signatures; not verified against hardware.
public final class DynamicPCANLibrary: PCANLibrary {
  private typealias Initialize = @convention(c) (UInt16, UInt16, UInt8, UInt32, UInt16) -> UInt32
  private typealias InitializeFD = @convention(c) (UInt16, UnsafePointer<CChar>) -> UInt32
  private typealias Channel = @convention(c) (UInt16) -> UInt32
  private typealias Read = @convention(c) (UInt16, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> UInt32
  private typealias Write = @convention(c) (UInt16, UnsafeMutableRawPointer) -> UInt32
  private typealias GetValue = @convention(c) (UInt16, UInt8, UnsafeMutableRawPointer, UInt32) -> UInt32

  private let canInitialize: Initialize
  private let canInitializeFD: InitializeFD
  private let canUninitialize: Channel
  private let canRead: Read
  private let canReadFD: Read
  private let canWrite: Write
  private let canWriteFD: Write
  private let canGetStatus: Channel
  private let canGetValue: GetValue?
  public let path: String

  /// Loads the first library found at one of `paths`, which must be absolute.
  public static func load(paths: [String] = PCAN.libraryPaths) throws -> DynamicPCANLibrary {
    for path in paths where path.hasPrefix("/") && !path.contains("/../") {
      // A missing file is the common case and gets the install hint; a file that will not load is a different fault.
      guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else {
        if FileManager.default.fileExists(atPath: path) { throw PCANError.incompatibleLibrary(path) }
        continue
      }
      guard let library = DynamicPCANLibrary(handle: handle, path: path) else {
        dlclose(handle)
        throw PCANError.incompatibleLibrary(path)
      }
      return library
    }
    throw PCANError.libraryMissing
  }

  private init?(handle: UnsafeMutableRawPointer, path: String) {
    func symbol<T>(_ name: String, as type: T.Type) -> T? { dlsym(handle, name).map { unsafeBitCast($0, to: type) } }
    guard let initialize = symbol("CAN_Initialize", as: Initialize.self),
      let initializeFD = symbol("CAN_InitializeFD", as: InitializeFD.self),
      let uninitialize = symbol("CAN_Uninitialize", as: Channel.self),
      let read = symbol("CAN_Read", as: Read.self), let readFD = symbol("CAN_ReadFD", as: Read.self),
      let write = symbol("CAN_Write", as: Write.self), let writeFD = symbol("CAN_WriteFD", as: Write.self),
      let getStatus = symbol("CAN_GetStatus", as: Channel.self)
    else { return nil }
    canInitialize = initialize
    canInitializeFD = initializeFD
    canUninitialize = uninitialize
    canRead = read
    canReadFD = readFD
    canWrite = write
    canWriteFD = writeFD
    canGetStatus = getStatus
    canGetValue = symbol("CAN_GetValue", as: GetValue.self)
    self.path = path
  }

  public func initialize(channel: UInt16, btr0btr1: UInt16) -> UInt32 { canInitialize(channel, btr0btr1, 0, 0, 0) }
  public func initializeFD(channel: UInt16, bitrate: String) -> UInt32 { bitrate.withCString { canInitializeFD(channel, $0) } }
  public func uninitialize(channel: UInt16) -> UInt32 { canUninitialize(channel) }
  public func status(channel: UInt16) -> UInt32 { canGetStatus(channel) }

  public func read(channel: UInt16, fd: Bool) -> (status: UInt32, message: PCANMessage?) {
    // Larger than either struct, so a library built with wider fields cannot write past the end.
    var buffer = [UInt8](repeating: 0, count: 128)
    var timestamp = [UInt8](repeating: 0, count: 32)
    let status = buffer.withUnsafeMutableBytes { message in
      timestamp.withUnsafeMutableBytes { time in
        (fd ? canReadFD : canRead)(channel, message.baseAddress!, time.baseAddress)
      }
    }
    guard status & PCAN.Status.receiveQueueEmpty == 0 else { return (status, nil) }
    return (status, PCANLayout.decode(buffer, fd: fd))
  }

  public func write(channel: UInt16, message: PCANMessage, fd: Bool) -> UInt32 {
    guard var bytes = PCANLayout.encode(message, fd: fd) else { return PCAN.Status.illegalOperation }
    bytes += Array(repeating: 0, count: 128 - bytes.count)
    return bytes.withUnsafeMutableBytes { (fd ? canWriteFD : canWrite)(channel, $0.baseAddress!) }
  }

  public func channelCondition(channel: UInt16) -> UInt32? {
    guard let canGetValue else { return nil }
    var value = [UInt8](repeating: 0, count: 16)
    let status = value.withUnsafeMutableBytes { canGetValue(channel, PCAN.channelCondition, $0.baseAddress!, 4) }
    return status == PCAN.Status.ok ? GSUSB.u32(value, 0) : nil
  }
}

/// A CAN bus on a PEAK PCAN-USB interface. CAN FD needs a PCAN-USB FD and a data bit rate.
public actor PCANBus: CANBus {
  private let injected: (any PCANLibrary)?
  private let paths: [String]
  private var library: (any PCANLibrary)?
  private let channel: UInt16
  private let bitrate: Int
  private let dataBitrate: Int?
  private var opened = false

  /// `library` nil loads libPCBUSB when the bus opens.
  public init(channel: UInt16 = PCAN.usbChannels[0], bitsPerSecond: Int, dataBitsPerSecond: Int? = nil, library: (any PCANLibrary)? = nil,
    libraryPaths: [String] = PCAN.libraryPaths) {
    self.channel = channel
    self.bitrate = bitsPerSecond
    self.dataBitrate = dataBitsPerSecond
    self.injected = library
    self.paths = libraryPaths
  }
  public init(channel: UInt16 = PCAN.usbChannels[0], bitrate: CANBitrate = .kbit500, fdDataBitrate: CANFDDataBitrate? = nil,
    library: (any PCANLibrary)? = nil) {
    self.init(channel: channel, bitsPerSecond: bitrate.bitsPerSecond, dataBitsPerSecond: fdDataBitrate?.bitsPerSecond, library: library)
  }

  private var isFD: Bool { dataBitrate != nil }

  public func open() async throws {
    await close()
    let library = try injected ?? DynamicPCANLibrary.load(paths: paths)
    let status: UInt32
    if let dataBitrate {
      guard let text = PCAN.fdBitrate(bitsPerSecond: bitrate, dataBitsPerSecond: dataBitrate) else { throw PCANError.unsupportedBitrate }
      status = library.initializeFD(channel: channel, bitrate: text)
    } else {
      guard let code = PCAN.btr0btr1(bitsPerSecond: bitrate) else { throw PCANError.unsupportedBitrate }
      status = library.initialize(channel: channel, btr0btr1: code)
    }
    guard status == PCAN.Status.ok else { throw PCANError.status(status) }
    self.library = library
    opened = true
  }

  public func send(_ frame: CANFrame) async throws {
    guard opened, let library else { throw TransportError.notConnected }
    guard let message = PCANMessage(frame, fdChannel: isFD) else { throw TransportError.prohibitedCommand }
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
    while true {
      try Task.checkCancellation()
      let status = library.write(channel: channel, message: message, fd: isFD)
      if status & ~Self.warnings == 0 { return }
      // A full transmit queue drains by itself while the bus acknowledges frames.
      guard status & (PCAN.Status.transmitQueueFull | PCAN.Status.transmitBufferFull) != 0, status & PCAN.Status.busOff == 0 else {
        throw PCANError.status(status)
      }
      guard ContinuousClock.now < deadline else { throw TransportError.timedOut }
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  public func receive(timeout: Duration) async throws -> CANFrame? {
    guard opened, let library else { throw TransportError.notConnected }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    // The library queues at most a few thousand messages; the bound keeps a flood of status messages from starving the caller.
    var skipped = 0
    while true {
      try Task.checkCancellation()
      let (status, message) = library.read(channel: channel, fd: isFD)
      if status & PCAN.Status.receiveQueueEmpty != 0 {
        guard ContinuousClock.now < deadline else { return nil }
        try await Task.sleep(for: .milliseconds(1))
        continue
      }
      guard status & ~Self.warnings == 0 else { throw PCANError.status(status) }
      if let frame = message?.frame { return frame }
      skipped += 1
      if skipped.isMultiple(of: 64) {
        guard ContinuousClock.now < deadline else { return nil }
        await Task.yield()
      }
    }
  }

  public func close() async {
    if opened { _ = library?.uninitialize(channel: channel) }
    opened = false
    library = nil
  }

  /// Conditions reported alongside a successful call. Error-passive and overrun states do not stop the bus.
  private static let warnings = PCAN.Status.busLight | PCAN.Status.busHeavy | PCAN.Status.overrun | PCAN.Status.receiveQueueOverrun
}
