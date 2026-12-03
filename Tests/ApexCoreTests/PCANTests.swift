import XCTest
@testable import ApexCore

final class PCANTests: XCTestCase {
  func testMessageLayoutsMatchThePCANBasicStructs() throws {
    let classic = try XCTUnwrap(PCANLayout.encode(.init(id: 0x18DA_10F1, type: PCAN.MessageType.extended, data: [1, 2, 3]), fd: false))
    XCTAssertEqual(classic, [0xF1, 0x10, 0xDA, 0x18, 0x02, 3, 1, 2, 3, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(PCANLayout.decode(classic, fd: false), PCANMessage(id: 0x18DA_10F1, type: 0x02, data: [1, 2, 3]))
    let fd = try XCTUnwrap(PCANLayout.encode(.init(id: 0x123, type: 0x0C, data: Array(0..<20)), fd: true))
    XCTAssertEqual(fd.count, 72)
    XCTAssertEqual(fd[5], 11)  // length code for 20 bytes
    XCTAssertEqual(PCANLayout.decode(fd, fd: true)?.data, Array(0..<20))
    XCTAssertNil(PCANLayout.encode(.init(id: 1, type: 0, data: Array(repeating: 0, count: 9)), fd: false))
    XCTAssertNil(PCANLayout.encode(.init(id: 1, type: 4, data: Array(repeating: 0, count: 9)), fd: true))
    XCTAssertNil(PCANLayout.decode(Array(classic.prefix(15)), fd: false))
    var overlong = classic
    overlong[5] = 9
    XCTAssertNil(PCANLayout.decode(overlong, fd: false))
    var badCode = fd
    badCode[5] = 16
    XCTAssertNil(PCANLayout.decode(badCode, fd: true))
  }

  func testBitrateConstantsAndFrameConversion() throws {
    XCTAssertEqual(PCAN.btr0btr1(bitsPerSecond: 500_000), 0x001C)
    XCTAssertEqual(PCAN.btr0btr1(bitsPerSecond: 250_000), 0x011C)
    XCTAssertEqual(PCAN.btr0btr1(bitsPerSecond: 125_000), 0x031C)
    XCTAssertEqual(PCAN.btr0btr1(bitsPerSecond: 1_000_000), 0x0014)
    XCTAssertNil(PCAN.btr0btr1(bitsPerSecond: 333_333))
    XCTAssertEqual(PCAN.fdBitrate(bitsPerSecond: 500_000, dataBitsPerSecond: 2_000_000),
      "f_clock_mhz=80,nom_brp=10,nom_tseg1=13,nom_tseg2=2,nom_sjw=1,data_brp=4,data_tseg1=7,data_tseg2=2,data_sjw=1")
    // Every combination produces the requested rates from the 80 MHz clock.
    for nominal in [125_000, 250_000, 500_000, 1_000_000] {
      for data in [2_000_000, 5_000_000] {
        let text = try XCTUnwrap(PCAN.fdBitrate(bitsPerSecond: nominal, dataBitsPerSecond: data))
        var fields: [String: Int] = [:]
        for pair in text.split(separator: ",") {
          let parts = pair.split(separator: "=")
          fields[String(parts[0])] = Int(parts[1])
        }
        let value = { (key: String) in fields[key] ?? 0 }
        XCTAssertEqual(80_000_000 / (value("nom_brp") * (1 + value("nom_tseg1") + value("nom_tseg2"))), nominal)
        XCTAssertEqual(80_000_000 / (value("data_brp") * (1 + value("data_tseg1") + value("data_tseg2"))), data)
        let point = Double(1 + value("data_tseg1")) / Double(1 + value("data_tseg1") + value("data_tseg2"))
        XCTAssertTrue((0.75...0.8).contains(point))
      }
    }
    XCTAssertNil(PCAN.fdBitrate(bitsPerSecond: 500_000, dataBitsPerSecond: 8_000_000))
    XCTAssertEqual(PCAN.usbChannels.first, 0x51)
    XCTAssertEqual(PCAN.channelNumber(0x58), 8)

    XCTAssertEqual(PCANMessage(.init(id: 0x7DF, data: [1]), fdChannel: false), PCANMessage(id: 0x7DF, type: 0x00, data: [1]))
    XCTAssertEqual(PCANMessage(.init(id: 0x18DB_33F1, data: [1], extended: true), fdChannel: false)?.type, 0x02)
    XCTAssertEqual(PCANMessage(.init(id: 0x18DB_33F1, data: Array(repeating: 0, count: 12), extended: true, fd: true), fdChannel: true)?.type, 0x0E)
    XCTAssertNil(PCANMessage(.init(id: 0x123, data: [], fd: true), fdChannel: false))
    XCTAssertNil(PCANMessage(.init(id: 0x800, data: []), fdChannel: true))
    XCTAssertNil(PCANMessage(id: 0x123, type: PCAN.MessageType.status, data: []).frame)
    XCTAssertNil(PCANMessage(id: 0x123, type: PCAN.MessageType.errorFrame, data: []).frame)
    XCTAssertNil(PCANMessage(id: 0x123, type: PCAN.MessageType.remote, data: []).frame)
    XCTAssertNil(PCANMessage(id: 0x123, type: PCAN.MessageType.echo, data: []).frame)
    XCTAssertNil(PCANMessage(id: 0x800, type: PCAN.MessageType.standard, data: []).frame)
    XCTAssertEqual(PCANMessage(id: 0x7E8, type: 0x0E, data: Array(0..<16)).frame, CANFrame(id: 0x7E8, data: Array(0..<16), extended: true, fd: true))
  }

  func testClassicBusInitialisesExchangesAndUninitialises() async throws {
    let library = FakePCANLibrary()
    let bus = PCANBus(channel: 0x52, bitrate: .kbit250, library: library)
    try await bus.open()
    XCTAssertEqual(library.calls, ["init 52 011C"])
    try await bus.send(.init(id: 0x7DF, data: [0x02, 0x01, 0x00]))
    try await bus.send(.init(id: 0x18DB_33F1, data: [0x02, 0x01, 0x00], extended: true))
    XCTAssertEqual(library.written, [PCANMessage(id: 0x7DF, type: 0, data: [2, 1, 0]), PCANMessage(id: 0x18DB_33F1, type: 2, data: [2, 1, 0])])
    XCTAssertEqual(library.usedFD, [false, false])
    // A status message and an error frame precede the data and are skipped.
    library.queue(.init(id: 0, type: PCAN.MessageType.status, data: [0, 0, 0, 4]))
    library.queue(.init(id: 4, type: PCAN.MessageType.errorFrame, data: [0, 0, 0, 0, 0, 0, 0, 0]))
    library.queue(.init(id: 0x7E8, type: 0, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13]))
    library.queue(.init(id: 0x18DA_F110, type: 2, data: [1]), status: PCAN.Status.busLight)
    let first = try await bus.receive(timeout: .milliseconds(200))
    XCTAssertEqual(first, CANFrame(id: 0x7E8, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13]))
    let second = try await bus.receive(timeout: .milliseconds(200))
    XCTAssertEqual(second, CANFrame(id: 0x18DA_F110, data: [1], extended: true))
    let none = try await bus.receive(timeout: .milliseconds(20))
    XCTAssertNil(none)
    do {
      try await bus.send(.init(id: 0x123, data: Array(repeating: 0, count: 12), fd: true))
      XCTFail("Sent CAN FD on a classic channel")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
    await bus.close()
    XCTAssertEqual(library.calls.last, "uninit 52")
    do {
      try await bus.send(.init(id: 0x7DF, data: []))
      XCTFail("Sent on a closed bus")
    } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
  }

  func testFDBusUsesTheFDFunctions() async throws {
    let library = FakePCANLibrary()
    let bus = PCANBus(bitrate: .kbit500, fdDataBitrate: .mbit5, library: library)
    try await bus.open()
    XCTAssertEqual(library.calls, ["initFD 51 f_clock_mhz=80,nom_brp=10,nom_tseg1=13,nom_tseg2=2,nom_sjw=1,data_brp=2,data_tseg1=5,data_tseg2=2,data_sjw=1"])
    let long = CANFrame(id: 0x7E0, data: Array(0..<64), fd: true)
    try await bus.send(long)
    try await bus.send(.init(id: 0x7E0, data: [1]))
    XCTAssertEqual(library.usedFD, [true, true])
    XCTAssertEqual(library.written.map(\.type), [0x0C, 0x00])
    library.queue(.init(id: 0x7E8, type: 0x0C, data: Array(0..<64)))
    let reply = try await bus.receive(timeout: .milliseconds(200))
    XCTAssertEqual(reply, CANFrame(id: 0x7E8, data: Array(0..<64), fd: true))
  }

  func testFailuresFromTheLibrary() async throws {
    let absent = FakePCANLibrary()
    absent.initializeStatus = PCAN.Status.illegalHardware
    do {
      try await PCANBus(library: absent).open()
      XCTFail("Opened a channel without hardware")
    } catch { XCTAssertEqual(error as? PCANError, .status(0x1400)) }

    let library = FakePCANLibrary()
    let bus = PCANBus(library: library)
    try await bus.open()
    library.queue(.init(id: 0, type: PCAN.MessageType.status, data: []), status: PCAN.Status.busOff)
    do {
      _ = try await bus.receive(timeout: .milliseconds(50))
      XCTFail("Received while bus-off")
    } catch { XCTAssertEqual(error as? PCANError, .status(PCAN.Status.busOff)) }

    // A full transmit queue is retried; one that never drains times out.
    library.writeStatuses = [PCAN.Status.transmitQueueFull, PCAN.Status.transmitQueueFull]
    try await bus.send(.init(id: 0x7DF, data: [1]))
    XCTAssertEqual(library.written.count, 1)
    library.stuckWriteStatus = PCAN.Status.transmitQueueFull
    do {
      try await bus.send(.init(id: 0x7DF, data: [2]))
      XCTFail("Sent into a queue that never drains")
    } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
    library.stuckWriteStatus = PCAN.Status.busOff
    do {
      try await bus.send(.init(id: 0x7DF, data: [3]))
      XCTFail("Sent while bus-off")
    } catch { XCTAssertEqual(error as? PCANError, .status(PCAN.Status.busOff)) }

    let waiting = Task { try await bus.receive(timeout: .seconds(20)) }
    try await Task.sleep(for: .milliseconds(30))
    waiting.cancel()
    do {
      _ = try await waiting.value
      XCTFail("Receive ignored cancellation")
    } catch { XCTAssertTrue(error is CancellationError) }
  }

  func testMissingAndIncompatibleLibrary() async throws {
    XCTAssertTrue(PCAN.libraryPaths.allSatisfy { $0.hasPrefix("/") && $0.hasSuffix("/libPCBUSB.dylib") })
    XCTAssertThrowsError(try DynamicPCANLibrary.load(paths: ["/nonexistent/vector-test/libPCBUSB.dylib"])) {
      XCTAssertEqual($0 as? PCANError, .libraryMissing)
    }
    // Relative names are never handed to the loader, so the working directory cannot supply the library.
    XCTAssertThrowsError(try DynamicPCANLibrary.load(paths: ["libPCBUSB.dylib", "./libz.1.dylib", "libz.1.dylib"])) {
      XCTAssertEqual($0 as? PCANError, .libraryMissing)
    }
    // A real library without the PCANBasic functions is refused before any call.
    XCTAssertThrowsError(try DynamicPCANLibrary.load(paths: ["/usr/lib/libz.1.dylib"])) {
      XCTAssertEqual($0 as? PCANError, .incompatibleLibrary("/usr/lib/libz.1.dylib"))
    }
    let bus = PCANBus(bitsPerSecond: 500_000, libraryPaths: ["/nonexistent/vector-test/libPCBUSB.dylib"])
    do {
      try await bus.open()
      XCTFail("Opened without the library")
    } catch { XCTAssertEqual(error as? PCANError, .libraryMissing) }
    let previous = L10n.language
    defer { L10n.language = previous }
    L10n.language = .german
    let german = try XCTUnwrap(PCANError.libraryMissing.errorDescription)
    XCTAssertTrue(german.contains("https://www.mac-can.com") && german.contains("/usr/local/lib") && german.contains("benötigen"))
    L10n.language = .english
    let english = try XCTUnwrap(PCANError.libraryMissing.errorDescription)
    XCTAssertTrue(english.contains("https://www.mac-can.com") && english.contains("not installed"))
    let texts = [PCANError.status(0x10), .status(0x400), .status(0x1400), .status(0x800_0000), .status(0x4_0000), .unsupportedBitrate,
      .incompatibleLibrary("/usr/local/lib/libPCBUSB.dylib")].compactMap(\.errorDescription)
    XCTAssertEqual(Set(texts).count, 7)
  }

  func testUnifiedDiscoveryAndFactory() async throws {
    let library = FakePCANLibrary()
    library.conditions = [0x51: 1, 0x52: 2, 0x53: 0, 0x54: 3]
    let previous = L10n.language
    defer { L10n.language = previous }
    L10n.language = .english
    let devices = CANInterfaceDiscovery.devices(
      serial: [.init(path: "/dev/cu.usbmodem1101", name: "usbmodem1101")],
      usb: [.init(vendorID: 0x1D50, productID: 0x606F, locationID: 0x0123_0000, name: "candleLight USB to CAN", serialNumber: "0042")],
      pcan: library)
    XCTAssertEqual(devices.map(\.kind), [.gsusb, .pcan, .pcan, .slcan])
    XCTAssertEqual(devices.map(\.identifier), ["1d50:606f@01230000", "51", "54", "/dev/cu.usbmodem1101"])
    XCTAssertEqual(devices.map(\.name), ["candleLight USB to CAN (0042)", "PCAN-USB channel 1", "PCAN-USB channel 4", "usbmodem1101"])
    XCTAssertEqual(Set(devices.map(\.id)).count, 4)
    XCTAssertEqual(CANInterfaceDiscovery.devices(serial: [], usb: [], pcan: nil), [])
    XCTAssertEqual(Set(CANInterfaceDevice.Kind.allCases.map(\.title)).count, 3)
    // The live enumeration runs without hardware and without the library.
    _ = CANInterfaceDiscovery.devices()

    XCTAssertTrue(try CANInterfaceDiscovery.makeBus(devices[0], bitrate: .kbit500, fdDataBitrate: .mbit2) is GSUSBBus)
    XCTAssertTrue(try CANInterfaceDiscovery.makeBus(devices[3], bitrate: .kbit250) is SLCANBus)
    let bus = try CANInterfaceDiscovery.makeBus(devices[2], bitrate: .kbit500, pcanLibrary: library)
    XCTAssertTrue(bus is PCANBus)
    try await bus.open()
    XCTAssertEqual(library.calls, ["init 54 001C"])
    for bad in [CANInterfaceDevice(kind: .pcan, name: "", identifier: "99"), .init(kind: .pcan, name: "", identifier: "x"),
      .init(kind: .gsusb, name: "", identifier: "/dev/cu.usbmodem1")] {
      XCTAssertThrowsError(try CANInterfaceDiscovery.makeBus(bad, bitrate: .kbit500)) {
        XCTAssertEqual($0 as? CANInterfaceError, .deviceNotFound)
      }
    }
  }
}

/// PCANBasic as documented: a receive queue that reports "empty", per-call status words, and a call log.
final class FakePCANLibrary: PCANLibrary, @unchecked Sendable {
  private let lock = NSLock()
  private var state = State()
  private struct State {
    var calls: [String] = []
    var written: [PCANMessage] = []
    var usedFD: [Bool] = []
    var incoming: [(UInt32, PCANMessage)] = []
    var initializeStatus: UInt32 = 0
    var writeStatuses: [UInt32] = []
    var stuckWriteStatus: UInt32?
    var conditions: [UInt16: UInt32] = [:]
  }
  var calls: [String] { lock.withLock { state.calls } }
  var written: [PCANMessage] { lock.withLock { state.written } }
  var usedFD: [Bool] { lock.withLock { state.usedFD } }
  var initializeStatus: UInt32 {
    get { lock.withLock { state.initializeStatus } }
    set { lock.withLock { state.initializeStatus = newValue } }
  }
  var writeStatuses: [UInt32] {
    get { lock.withLock { state.writeStatuses } }
    set { lock.withLock { state.writeStatuses = newValue } }
  }
  var stuckWriteStatus: UInt32? {
    get { lock.withLock { state.stuckWriteStatus } }
    set { lock.withLock { state.stuckWriteStatus = newValue } }
  }
  var conditions: [UInt16: UInt32] {
    get { lock.withLock { state.conditions } }
    set { lock.withLock { state.conditions = newValue } }
  }
  func queue(_ message: PCANMessage, status: UInt32 = 0) { lock.withLock { state.incoming.append((status, message)) } }

  func initialize(channel: UInt16, btr0btr1: UInt16) -> UInt32 {
    lock.withLock {
      state.calls.append(String(format: "init %02X %04X", channel, btr0btr1))
      return state.initializeStatus
    }
  }
  func initializeFD(channel: UInt16, bitrate: String) -> UInt32 {
    lock.withLock {
      state.calls.append(String(format: "initFD %02X ", channel) + bitrate)
      return state.initializeStatus
    }
  }
  func uninitialize(channel: UInt16) -> UInt32 {
    lock.withLock {
      state.calls.append(String(format: "uninit %02X", channel))
      return 0
    }
  }
  func read(channel: UInt16, fd: Bool) -> (status: UInt32, message: PCANMessage?) {
    lock.withLock {
      guard !state.incoming.isEmpty else { return (PCAN.Status.receiveQueueEmpty, nil) }
      let (status, message) = state.incoming.removeFirst()
      return (status, message)
    }
  }
  func write(channel: UInt16, message: PCANMessage, fd: Bool) -> UInt32 {
    lock.withLock {
      if let stuck = state.stuckWriteStatus { return stuck }
      if !state.writeStatuses.isEmpty { return state.writeStatuses.removeFirst() }
      state.written.append(message)
      state.usedFD.append(fd)
      return 0
    }
  }
  func status(channel: UInt16) -> UInt32 { 0 }
  func channelCondition(channel: UInt16) -> UInt32? { lock.withLock { state.conditions[channel] } }
}
