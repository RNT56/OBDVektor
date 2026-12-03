import XCTest
@testable import ApexCore

final class GSUSBTests: XCTestCase {
  private let stm32 = GSUSBTimingLimits(tseg1: 1...16, tseg2: 1...8, sjwMax: 4, brp: 1...1024)
  private let fdNominal = GSUSBTimingLimits(tseg1: 1...256, tseg2: 1...128, sjwMax: 128, brp: 1...512)
  private let fdData = GSUSBTimingLimits(tseg1: 1...32, tseg2: 1...16, sjwMax: 16, brp: 1...32)

  func testNominalTimingHitsEveryStandardRateAtTheTargetSamplePoint() throws {
    for clock in [48_000_000, 42_000_000, 80_000_000, 40_000_000] {
      for rate in [125_000, 250_000, 500_000, 1_000_000] {
        let timing = try XCTUnwrap(GSUSBBitTiming.calculate(clock: clock, bitrate: rate, samplePoint: 0.875, limits: stm32), "\(clock) \(rate)")
        XCTAssertEqual(timing.bitrate(clock: clock), rate)
        XCTAssertEqual(clock % (timing.brp * timing.quanta), 0)
        XCTAssertEqual(timing.samplePoint, 0.875, accuracy: 0.03, "\(clock) \(rate)")
        XCTAssertTrue(stm32.tseg1.contains(timing.propSeg + timing.phaseSeg1))
        XCTAssertTrue(stm32.tseg2.contains(timing.phaseSeg2))
        XCTAssertTrue((1...stm32.sjwMax).contains(timing.sjw))
        XCTAssertLessThanOrEqual(timing.sjw, timing.phaseSeg2)
      }
    }
    let classic = try XCTUnwrap(GSUSBBitTiming.calculate(clock: 48_000_000, bitrate: 500_000, samplePoint: 0.875, limits: stm32))
    XCTAssertEqual(classic, GSUSBBitTiming(propSeg: 6, phaseSeg1: 7, phaseSeg2: 2, sjw: 2, brp: 6))
    XCTAssertEqual(classic.encoded, [6, 0, 0, 0, 7, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 6, 0, 0, 0])
  }

  func testDataPhaseTimingAndImpossibleRates() throws {
    for (rate, low, high) in [(2_000_000, 0.75, 0.8), (5_000_000, 0.75, 0.8)] {
      for clock in [80_000_000, 40_000_000] {
        let timing = try XCTUnwrap(GSUSBBitTiming.calculate(clock: clock, bitrate: rate,
          samplePoint: GSUSBBitTiming.dataSamplePoint(for: rate), limits: fdData))
        XCTAssertEqual(timing.bitrate(clock: clock), rate)
        XCTAssertGreaterThanOrEqual(timing.samplePoint, low - 0.001)
        XCTAssertLessThanOrEqual(timing.samplePoint, high + 0.001)
      }
    }
    // 48 MHz has no integer divisor for 5 Mbit/s.
    XCTAssertNil(GSUSBBitTiming.calculate(clock: 48_000_000, bitrate: 5_000_000, samplePoint: 0.75, limits: fdData))
    XCTAssertNil(GSUSBBitTiming.calculate(clock: 0, bitrate: 500_000, samplePoint: 0.875, limits: stm32))
    XCTAssertNil(GSUSBBitTiming.calculate(clock: 48_000_000, bitrate: 0, samplePoint: 0.875, limits: stm32))
    XCTAssertNil(GSUSBBitTiming.calculate(clock: 48_000_000, bitrate: 500_000, samplePoint: 1.2, limits: stm32))
    // A prescaler step the clock cannot use, and a hostile range that must not hang.
    XCTAssertNil(GSUSBBitTiming.calculate(clock: 48_000_000, bitrate: 500_000, samplePoint: 0.875,
      limits: .init(tseg1: 1...16, tseg2: 1...8, sjwMax: 4, brp: 7...7)))
    XCTAssertNil(GSUSBBitTiming.calculate(clock: 1_000_000_000, bitrate: 1, samplePoint: 0.875,
      limits: .init(tseg1: 1...2, tseg2: 1...2, sjwMax: 1, brp: 1...Int(UInt32.max))))
  }

  func testConstantsAndDeviceConfigParsing() throws {
    let basic = FakeGSUSBDevice.constants(features: [.listenOnly, .fd, .extendedConstants], clock: 80_000_000, extended: false)
    let parsed = try XCTUnwrap(GSUSBCapabilities(constants: basic))
    XCTAssertEqual(parsed.clock, 80_000_000)
    XCTAssertTrue(parsed.features.contains(.fd))
    XCTAssertEqual(parsed.nominal, fdNominal)
    XCTAssertEqual(parsed.data, fdNominal)
    let extended = try XCTUnwrap(GSUSBCapabilities(constants: FakeGSUSBDevice.constants(features: .fd, clock: 80_000_000, extended: true)))
    XCTAssertEqual(extended.data, fdData)
    XCTAssertNil(GSUSBCapabilities(constants: Array(basic.prefix(39))))
    var zeroClock = basic
    zeroClock.replaceSubrange(4..<8, with: [0, 0, 0, 0])
    XCTAssertNil(GSUSBCapabilities(constants: zeroClock))
    var inverted = basic
    inverted.replaceSubrange(8..<12, with: [0xFF, 0xFF, 0, 0])
    XCTAssertNil(GSUSBCapabilities(constants: inverted))
    XCTAssertEqual(GSUSB.channelCount(deviceConfig: [0, 0, 0, 1, 2, 0, 0, 0, 1, 0, 0, 0]), 2)
    XCTAssertNil(GSUSB.channelCount(deviceConfig: [0, 0, 0]))
    XCTAssertEqual(GSUSB.modePayload(start: true, flags: [.fd, .listenOnly]), [1, 0, 0, 0, 0x01, 0x01, 0, 0])
    XCTAssertEqual(GSUSB.modePayload(start: false), [0, 0, 0, 0, 0, 0, 0, 0])
  }

  func testHostFrameEncodingForClassicExtendedAndFD() throws {
    let classic = try XCTUnwrap(GSUSBHostFrame.encode(.init(id: 0x7DF, data: [0x02, 0x01, 0x00]), echoID: 3, fdLayout: false))
    XCTAssertEqual(classic, [3, 0, 0, 0, 0xDF, 0x07, 0, 0, 3, 0, 0, 0, 0x02, 0x01, 0x00, 0, 0, 0, 0, 0])
    let extended = try XCTUnwrap(GSUSBHostFrame.encode(.init(id: 0x18DA_10F1, data: [1], extended: true), echoID: 0, channel: 1, fdLayout: false))
    XCTAssertEqual(Array(extended[4..<12]), [0xF1, 0x10, 0xDA, 0x98, 1, 1, 0, 0])
    let fd = try XCTUnwrap(GSUSBHostFrame.encode(.init(id: 0x123, data: Array(repeating: 0xAB, count: 12), fd: true), echoID: 9, fdLayout: true))
    XCTAssertEqual(fd.count, 76)
    XCTAssertEqual(fd[8], 9)  // length code for 12 bytes
    XCTAssertEqual(fd[10], GSUSBHostFrame.fd | GSUSBHostFrame.bitRateSwitch)
    XCTAssertEqual(Array(fd[12..<24]), Array(repeating: 0xAB, count: 12))
    // A classic frame on an FD channel uses the long layout without the FD flag.
    let padded = try XCTUnwrap(GSUSBHostFrame.encode(.init(id: 0x7E0, data: [1, 2]), echoID: 1, fdLayout: true))
    XCTAssertEqual(padded.count, 76)
    XCTAssertEqual(padded[10], 0)
    XCTAssertNil(GSUSBHostFrame.encode(.init(id: 0x123, data: [], fd: true), echoID: 0, fdLayout: false))
    XCTAssertNil(GSUSBHostFrame.encode(.init(id: 0x800, data: []), echoID: 0, fdLayout: false))
    XCTAssertNil(GSUSBHostFrame.encode(.init(id: 0x123, data: Array(repeating: 0, count: 9)), echoID: 0, fdLayout: true))
    XCTAssertNil(GSUSBHostFrame.encode(.init(id: 0x123, data: Array(repeating: 0, count: 13), fd: true), echoID: 0, fdLayout: true))
  }

  func testAssemblerHandlesSplitJoinedAndMixedFrames() throws {
    let a = FakeGSUSBDevice.received(.init(id: 0x7E8, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13]))
    let b = FakeGSUSBDevice.received(.init(id: 0x18DA_F110, data: Array(0..<48), extended: true, fd: true))
    let c = FakeGSUSBDevice.received(.init(id: 0x7E9, data: []))
    XCTAssertEqual([a.count, b.count], [20, 76])
    var assembler = GSUSBFrameAssembler()
    let stream = a + b + c
    var frames: [GSUSBHostFrame] = []
    // Every cut position, including inside the header.
    for chunk in stride(from: 0, to: stream.count, by: 7) { frames += assembler.append(Array(stream[chunk..<min(chunk + 7, stream.count)])) }
    XCTAssertFalse(assembler.hasPartialFrame)
    XCTAssertEqual(frames.map(\.frame), [
      CANFrame(id: 0x7E8, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13]),
      CANFrame(id: 0x18DA_F110, data: Array(0..<48), extended: true, fd: true),
      CANFrame(id: 0x7E9, data: [])
    ])
    XCTAssertTrue(frames.allSatisfy { !$0.isEcho })

    // Hardware timestamps add four bytes to each frame.
    var stamped = GSUSBFrameAssembler(hardwareTimestamps: true)
    let withStamp = stamped.append(a + [0x78, 0x56, 0x34, 0x12] + a)
    XCTAssertEqual(withStamp.count, 1)
    XCTAssertEqual(withStamp.first?.timestamp, 0x1234_5678)
    XCTAssertTrue(stamped.hasPartialFrame)

    // Garbage is dropped instead of being read as a frame, and a truncated frame is forgotten on reset.
    var broken = GSUSBFrameAssembler()
    XCTAssertTrue(broken.append(Array(repeating: 0xFF, count: 30)).isEmpty)
    XCTAssertEqual(broken.discarded, 30)
    XCTAssertTrue(broken.append(Array(a.prefix(15))).isEmpty)
    broken.reset()
    XCTAssertEqual(broken.append(a).count, 1)

    // A classic frame padded to the CAN FD size is one frame on an FD channel, with the next transfer intact.
    var padded = GSUSBFrameAssembler(fdChannel: true)
    XCTAssertEqual(padded.append(a + Array(repeating: 0, count: 56)).map(\.frame), [CANFrame(id: 0x7E8, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13])])
    XCTAssertFalse(padded.hasPartialFrame)
    XCTAssertEqual(padded.append(a + b).count, 2)
  }

  func testHostFrameDecodingSkipsRemoteErrorAndImpossibleFrames() {
    func host(_ canID: UInt32, dlc: UInt8 = 2, flags: UInt8 = 0, echo: UInt32 = GSUSBHostFrame.receivedEchoID) -> GSUSBHostFrame {
      .init(echoID: echo, canID: canID, dlc: dlc, channel: 0, flags: flags, data: Array(repeating: 0x11, count: flags & GSUSBHostFrame.fd != 0 ? 64 : 8), timestamp: nil)
    }
    XCTAssertEqual(host(0x123).frame, CANFrame(id: 0x123, data: [0x11, 0x11]))
    XCTAssertEqual(host(0x8000_0123).frame, CANFrame(id: 0x123, data: [0x11, 0x11], extended: true))
    XCTAssertNil(host(0x4000_0123).frame)
    XCTAssertNil(host(0x2000_0004).frame)
    XCTAssertNil(host(0x0000_0800).frame)
    // Classic length codes above eight mean eight bytes.
    XCTAssertEqual(host(0x123, dlc: 15).frame?.data.count, 8)
    XCTAssertEqual(host(0x123, dlc: 15, flags: GSUSBHostFrame.fd).frame?.data.count, 64)
    XCTAssertTrue(host(0x123, echo: 4).isEcho)
  }

  func testBulkEndpointsFromConfigurationDescriptor() {
    let configuration: [UInt8] = [9, 2, 50, 0, 2, 1, 0, 0x80, 75]
      + [9, 4, 0, 0, 2, 0xFF, 0xFF, 0xFF, 0] + [7, 5, 0x81, 2, 64, 0, 0] + [7, 5, 0x02, 2, 64, 0, 0]
      + [9, 4, 1, 0, 0, 0xFE, 1, 1, 0] + [9, 0x21, 0x0B, 0xFF, 0, 0, 8, 0x1A, 1]
    XCTAssertEqual(GSUSB.bulkEndpoints(configuration: configuration, interface: 0).map { [$0.input, $0.output] }, [0x81, 0x02])
    XCTAssertNil(GSUSB.bulkEndpoints(configuration: configuration, interface: 1))
    XCTAssertNil(GSUSB.bulkEndpoints(configuration: Array(configuration.prefix(27)), interface: 0))
    // Zero-length and overlong descriptors end the walk.
    XCTAssertNil(GSUSB.bulkEndpoints(configuration: [9, 2, 50, 0, 2, 1, 0, 0x80, 75, 0, 4, 0, 0], interface: 0))
    XCTAssertNil(GSUSB.bulkEndpoints(configuration: [200, 4, 0], interface: 0))
    XCTAssertNil(GSUSB.bulkEndpoints(configuration: [], interface: 0))
  }

  func testBusConfiguresClassicChannelAndExchangesFrames() async throws {
    let device = FakeGSUSBDevice(features: [.listenOnly], clock: 48_000_000)
    let bus = GSUSBBus(device: device, bitrate: .kbit500)
    try await bus.open()
    let control = await device.controls
    XCTAssertEqual(control.map(\.request), [0, 5, 4, 2, 1, 2])
    XCTAssertEqual(control[0].data, [0xEF, 0xBE, 0, 0])
    XCTAssertEqual(control[3].data, [0, 0, 0, 0, 0, 0, 0, 0])
    let timing = await bus.timing
    XCTAssertEqual(control[4].data, timing?.encoded)
    XCTAssertEqual(timing?.bitrate(clock: 48_000_000), 500_000)
    XCTAssertEqual(timing?.samplePoint ?? 0, 0.875, accuracy: 0.001)
    XCTAssertEqual(control[5].data, [1, 0, 0, 0, 0, 0, 0, 0])

    try await bus.send(.init(id: 0x7DF, data: [0x02, 0x01, 0x00, 0, 0, 0, 0, 0]))
    try await bus.send(.init(id: 0x18DB_33F1, data: [0x02, 0x01, 0x00], extended: true))
    let written = await device.written
    XCTAssertEqual(written.map(\.count), [20, 20])
    XCTAssertEqual(Array(written[0][0..<12]), [0, 0, 0, 0, 0xDF, 0x07, 0, 0, 8, 0, 0, 0])
    XCTAssertEqual(Array(written[1][0..<8]), [1, 0, 0, 0, 0xF1, 0x33, 0xDB, 0x98])

    // The echoes of both frames come back first and are not delivered as traffic.
    let reply = CANFrame(id: 0x7E8, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13, 0x00])
    let bytes = FakeGSUSBDevice.received(reply)
    await device.push(Array(bytes.prefix(9)))
    await device.push(Array(bytes.dropFirst(9)) + FakeGSUSBDevice.received(.init(id: 0x18DA_F110, data: [1], extended: true)))
    let first = try await bus.receive(timeout: .milliseconds(300))
    XCTAssertEqual(first, reply)
    let second = try await bus.receive(timeout: .milliseconds(300))
    XCTAssertEqual(second, CANFrame(id: 0x18DA_F110, data: [1], extended: true))
    let none = try await bus.receive(timeout: .milliseconds(30))
    XCTAssertNil(none)

    // Error frames, remote frames and another channel's traffic are not data.
    await device.push(FakeGSUSBDevice.host(canID: 0x2000_0004, data: [0, 0, 0, 0, 0, 0, 0, 0]))
    await device.push(FakeGSUSBDevice.host(canID: 0x4000_0123, data: []))
    await device.push(FakeGSUSBDevice.host(canID: 0x123, data: [9], channel: 1))
    let filtered = try await bus.receive(timeout: .milliseconds(40))
    XCTAssertNil(filtered)

    do {
      try await bus.send(.init(id: 0x123, data: Array(repeating: 0, count: 12), fd: true))
      XCTFail("Sent CAN FD on a classic channel")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
    await bus.close()
    let last = await device.controls.last
    XCTAssertEqual(last?.request, 2)
    XCTAssertEqual(last?.data, [0, 0, 0, 0, 0, 0, 0, 0])
    let closed = await device.closed
    XCTAssertTrue(closed)
    do {
      _ = try await bus.receive(timeout: .zero)
      XCTFail("Received on a closed bus")
    } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
  }

  func testBusStartsCANFDWithDataTiming() async throws {
    let device = FakeGSUSBDevice(features: [.fd, .extendedConstants], clock: 80_000_000)
    let bus = GSUSBBus(device: device, bitrate: .kbit500, fdDataBitrate: .mbit2)
    try await bus.open()
    let control = await device.controls
    XCTAssertEqual(control.map(\.request), [0, 5, 4, 11, 2, 1, 10, 2])
    XCTAssertEqual(control[7].data, [1, 0, 0, 0, 0x00, 0x01, 0, 0])
    let nominal = await bus.timing
    let data = await bus.dataTiming
    XCTAssertEqual(nominal?.bitrate(clock: 80_000_000), 500_000)
    XCTAssertEqual(nominal?.samplePoint ?? 0, 0.875, accuracy: 0.001)
    XCTAssertEqual(data?.bitrate(clock: 80_000_000), 2_000_000)
    XCTAssertEqual(data?.samplePoint ?? 0, 0.8, accuracy: 0.001)
    XCTAssertEqual(control[6].data, data?.encoded)

    let long = CANFrame(id: 0x18DA_10F1, data: Array(0..<64), extended: true, fd: true)
    try await bus.send(long)
    try await bus.send(.init(id: 0x7E0, data: [0x02, 0x3E, 0x00]))
    let written = await device.written
    XCTAssertEqual(written.map(\.count), [76, 76])
    XCTAssertEqual(written[0][10], GSUSBHostFrame.fd | GSUSBHostFrame.bitRateSwitch)
    XCTAssertEqual(written[1][10], 0)
    // A classic reply in the short layout followed by an FD reply in the long one.
    await device.push(FakeGSUSBDevice.received(.init(id: 0x7E8, data: [0x02, 0x7E, 0x00])) + FakeGSUSBDevice.received(long))
    let first = try await bus.receive(timeout: .milliseconds(300))
    let second = try await bus.receive(timeout: .milliseconds(300))
    XCTAssertEqual(first, CANFrame(id: 0x7E8, data: [0x02, 0x7E, 0x00]))
    XCTAssertEqual(second, long)
  }

  func testOpenFailuresCloseTheDevice() async throws {
    let noFD = FakeGSUSBDevice(features: [], clock: 48_000_000)
    await expect(.fdUnsupported, from: GSUSBBus(device: noFD, bitrate: .kbit500, fdDataBitrate: .mbit2), device: noFD)
    let oddClock = FakeGSUSBDevice(features: [.fd], clock: 48_000_000)
    await expect(.unsupportedBitrate(5_000_000), from: GSUSBBus(device: oddClock, bitrate: .kbit500, fdDataBitrate: .mbit5), device: oddClock)
    let short = FakeGSUSBDevice(features: [], clock: 48_000_000, truncateConstants: true)
    await expect(.invalidReply, from: GSUSBBus(device: short), device: short)
    let single = FakeGSUSBDevice(features: [], clock: 48_000_000)
    await expect(.channelUnavailable(1), from: GSUSBBus(device: single, bitrate: .kbit500, channel: 1), device: single)
    let rate = FakeGSUSBDevice(features: [], clock: 48_000_000)
    await expect(.unsupportedBitrate(333_333), from: GSUSBBus(device: rate, bitsPerSecond: 333_333), device: rate)
    // No channel is started after a failed setup.
    let started = await rate.controls.contains { $0.request == 2 && $0.data.first == 1 }
    XCTAssertFalse(started)

    let stalled = FakeGSUSBDevice(features: [], clock: 48_000_000, failRequest: 1)
    do {
      try await GSUSBBus(device: stalled).open()
      XCTFail("Opened although the timing request failed")
    } catch { XCTAssertEqual(error as? CANInterfaceError, .usbFailure(-1)) }
    let closed = await stalled.closed
    XCTAssertTrue(closed)
    let unopened = GSUSBBus(device: FakeGSUSBDevice(features: [], clock: 48_000_000))
    do {
      try await unopened.send(.init(id: 0x7DF, data: []))
      XCTFail("Sent on an unopened bus")
    } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
  }

  func testSendWaitsForEchoSlotsAndTimesOutWhenTheDeviceStopsConfirming() async throws {
    let echoing = FakeGSUSBDevice(features: [], clock: 48_000_000)
    let bus = GSUSBBus(device: echoing)
    try await bus.open()
    // Far more frames than slots, as in a long multi-frame request with no receive in between.
    for index in 0..<40 { try await bus.send(.init(id: 0x7E0, data: [UInt8(index)])) }
    let sent = await echoing.written.count
    XCTAssertEqual(sent, 40)
    let ids = await echoing.written.map { GSUSB.u32($0, 0) }
    XCTAssertTrue(ids.allSatisfy { $0 < GSUSBBus.transmitSlots })

    let silent = FakeGSUSBDevice(features: [], clock: 48_000_000, echo: false)
    let blocked = GSUSBBus(device: silent)
    try await blocked.open()
    for _ in 0..<Int(GSUSBBus.transmitSlots) { try await blocked.send(.init(id: 0x7E0, data: [])) }
    do {
      try await blocked.send(.init(id: 0x7E0, data: []))
      XCTFail("Sent beyond the device's transmit slots")
    } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
  }

  func testReadFailureSurfacesAndCancellationStopsReceive() async throws {
    let device = FakeGSUSBDevice(features: [], clock: 48_000_000)
    let bus = GSUSBBus(device: device)
    try await bus.open()
    let waiting = Task { try await bus.receive(timeout: .seconds(20)) }
    try await Task.sleep(for: .milliseconds(30))
    waiting.cancel()
    do {
      _ = try await waiting.value
      XCTFail("Receive ignored cancellation")
    } catch { XCTAssertTrue(error is CancellationError) }
    await device.unplug()
    do {
      _ = try await bus.receive(timeout: .milliseconds(50))
      XCTFail("Received from an unplugged device")
    } catch { XCTAssertEqual(error as? TransportError, .disconnected) }
  }

  func testDiscoveryIdentifiersAndErrorTexts() {
    XCTAssertTrue(GSUSBDiscovery.isKnown(vendor: 0x1D50, product: 0x606F))
    XCTAssertTrue(GSUSBDiscovery.isKnown(vendor: 0x1209, product: 0x2323))
    XCTAssertTrue(GSUSBDiscovery.isKnown(vendor: 0x16D0, product: 0x10B8))
    XCTAssertFalse(GSUSBDiscovery.isKnown(vendor: 0x0403, product: 0x6001))
    let info = GSUSBDeviceInfo(vendorID: 0x1D50, productID: 0x606F, locationID: 0x1420_0000, name: "candleLight")
    XCTAssertEqual(info.id, "1d50:606f@14200000")
    XCTAssertEqual(GSUSBDeviceInfo(identifier: info.id, name: "candleLight"), info)
    for bad in ["", "1d50:606f", "1d50:606f@1420", "zzzz:606f@14200000", "1d50:606f@14200000@1", "/dev/cu.usbmodem1"] {
      XCTAssertNil(GSUSBDeviceInfo(identifier: bad), bad)
    }
    // Enumeration must not crash or hang whether or not an interface is attached.
    XCTAssertLessThanOrEqual(GSUSBDiscovery.devices().count, 32)
    let previous = L10n.language
    defer { L10n.language = previous }
    for language in [AppLanguage.german, .english] {
      L10n.language = language
      let errors: [CANInterfaceError] = [.deviceNotFound, .interfaceUnusable, .usbFailure(-536_870_163), .unsupportedBitrate(5_000_000),
        .fdUnsupported, .channelUnavailable(1), .invalidReply]
      XCTAssertEqual(Set(errors.compactMap(\.errorDescription)).count, errors.count)
    }
    L10n.language = .german
    XCTAssertEqual(CANInterfaceError.fdUnsupported.errorDescription, "Dieses CAN-Interface unterstützt kein CAN FD.")
  }

  func testOpeningAnAbsentUSBDeviceFailsCleanly() async {
    let device = IOKitGSUSBDevice(.init(vendorID: 0x1D50, productID: 0x606F, locationID: 0xFFFF_FFFE, name: "absent"))
    do {
      try await device.open()
      XCTFail("Opened a device that is not attached")
    } catch { XCTAssertEqual(error as? CANInterfaceError, .deviceNotFound) }
    do {
      _ = try await device.bulkRead(timeout: .zero)
      XCTFail("Read from a device that is not open")
    } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
    await device.close()
  }

  private func expect(_ expected: CANInterfaceError, from bus: GSUSBBus, device: FakeGSUSBDevice, line: UInt = #line) async {
    do {
      try await bus.open()
      XCTFail("Opened", line: line)
    } catch { XCTAssertEqual(error as? CANInterfaceError, expected, line: line) }
    let closed = await device.closed
    XCTAssertTrue(closed, line: line)
  }
}

/// A gs_usb interface as the protocol describes it: answers the control requests and echoes transmitted frames.
actor FakeGSUSBDevice: GSUSBDevice {
  struct Control: Equatable { let request: UInt8, value: UInt16, data: [UInt8] }
  private let features: GSUSB.Flags
  private let clock: UInt32
  private let truncateConstants: Bool
  private let failRequest: UInt8?
  private let echo: Bool
  private var incoming: [[UInt8]] = []
  private var unplugged = false
  var controls: [Control] = []
  var written: [[UInt8]] = []
  var closed = false

  init(features: GSUSB.Flags, clock: UInt32, truncateConstants: Bool = false, failRequest: UInt8? = nil, echo: Bool = true) {
    self.features = features
    self.clock = clock
    self.truncateConstants = truncateConstants
    self.failRequest = failRequest
    self.echo = echo
  }

  static func constants(features: GSUSB.Flags, clock: UInt32, extended: Bool) -> [UInt8] {
    let nominal: [UInt32] = [1, 256, 1, 128, 128, 1, 512, 1]
    let data: [UInt32] = [1, 32, 1, 16, 16, 1, 32, 1]
    return ([features.rawValue, clock] + nominal + (extended ? data : [])).flatMap { GSUSB.le($0) }
  }
  static func host(canID: UInt32, data: [UInt8], channel: UInt8 = 0, flags: UInt8 = 0, echo: UInt32 = GSUSBHostFrame.receivedEchoID) -> [UInt8] {
    let fd = flags & GSUSBHostFrame.fd != 0
    let code = fd ? CANFrame.fdLengths.firstIndex(of: data.count) ?? 0 : data.count
    return GSUSB.le(echo) + GSUSB.le(canID) + [UInt8(code), channel, flags, 0] + data + Array(repeating: 0, count: (fd ? 64 : 8) - data.count)
  }
  static func received(_ frame: CANFrame) -> [UInt8] {
    host(canID: frame.id | (frame.isExtended ? GSUSBHostFrame.extendedFlag : 0), data: frame.data,
      flags: frame.isFD ? GSUSBHostFrame.fd | GSUSBHostFrame.bitRateSwitch : 0)
  }

  func push(_ bytes: [UInt8]) { incoming.append(bytes) }
  func unplug() { unplugged = true }
  func open() async throws { closed = false }
  func close() async { closed = true }

  func controlOut(request: UInt8, value: UInt16, data: [UInt8]) async throws {
    controls.append(.init(request: request, value: value, data: data))
    if request == failRequest { throw CANInterfaceError.usbFailure(-1) }
  }

  func controlIn(request: UInt8, value: UInt16, length: Int) async throws -> [UInt8] {
    controls.append(.init(request: request, value: value, data: []))
    switch request {
    case 5: return [0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0]
    case 4:
      // The real device clock stays in a plain FD-capable range for both layouts.
      let reply = Self.constants(features: features, clock: clock, extended: false)
      return truncateConstants ? Array(reply.prefix(20)) : Array(reply.prefix(length))
    case 11: return Array(Self.constants(features: features, clock: clock, extended: true).prefix(length))
    default: throw CANInterfaceError.usbFailure(-2)
    }
  }

  func bulkRead(timeout: Duration) async throws -> [UInt8] {
    if unplugged { throw TransportError.disconnected }
    if incoming.isEmpty { try await Task.sleep(for: min(timeout, .milliseconds(5))) }
    return incoming.isEmpty ? [] : incoming.removeFirst()
  }

  func bulkWrite(_ bytes: [UInt8], timeout: Duration) async throws {
    written.append(bytes)
    // The device returns each transmitted frame with its echo identifier once it is on the bus.
    if echo { incoming.append(bytes) }
  }
}
