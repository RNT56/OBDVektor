import XCTest
@testable import ApexCore

final class ModuleScanTests: XCTestCase {
  func testPolicyAdmitsScanReadsAndRejectsEveryWritingService() {
    for command in [
      "ATSH714", "ATSH7DF", "ATFCSH7E0", "ATFCSD300000", "ATFCSM1", "ATFCSM0", "ATCF700",
      "ATCM700", "ATAR", "22F186", "22F190", "22F19F", "19020D", "1902FF",
    ] {
      XCTAssertTrue(AdapterCommandPolicy.allows(command), command)
    }
    for command in [
      // Addresses outside the diagnostic range, and filters other than the scan window.
      "ATSH123", "ATSH6FF", "ATSH800", "ATSH7E", "ATSH7E00", "ATFCSH123", "ATCF000", "ATCM000",
      "ATFCSD300A00", "ATFCSM2", "ATCRA7E8", "ATCEA10", "ATMA", "ATBD",
      // Reads beyond identification, and every service that changes module state.
      "22F1", "22F19000", "22F190F187", "1901FF", "1904000000FF", "190A", "19",
      "1001", "1003", "1101", "14FFFFFF", "2701", "2702", "2EF19000", "2F010003", "3101FF00",
      "3400", "3601", "37", "3E00", "8501", "04",
    ] {
      XCTAssertFalse(AdapterCommandPolicy.allows(command), command)
    }
  }

  func testSweepCoversDiagnosticRangeWithoutBroadcastOrResponseIdentifiers() {
    let ids = ModuleScanPlan.requestIDs
    XCTAssertEqual(ids.count, 247)
    XCTAssertEqual(ids.first, 0x700)
    XCTAssertEqual(ids.last, 0x7FF)
    XCTAssertFalse(ids.contains(0x7DF))
    XCTAssertTrue(ids.filter { (0x7E8...0x7EF).contains($0) }.isEmpty)
    XCTAssertTrue(ids.contains(0x7E0))
  }

  func testCodesKeepRawBytesStatusAndIgnoreTruncatedRecord() {
    // Availability mask, two records, then a truncated third.
    let codes = ModuleScanDecoder.codes([0xFF, 0x01, 0x71, 0x00, 0x09, 0xC1, 0x00, 0x87, 0x8C, 0x42, 0x10])
    XCTAssertEqual(codes.map(\.display), ["P0171-00", "U0100-87"])
    XCTAssertTrue(codes[0].isConfirmed)
    XCTAssertTrue(codes[0].testFailed)
    XCTAssertFalse(codes[0].isPending)
    XCTAssertTrue(codes[1].isPending && codes[1].isConfirmed && codes[1].warningIndicatorRequested)
    XCTAssertEqual(codes[1].raw, 0xC10087)
    XCTAssertTrue(ModuleScanDecoder.codes([0xFF]).isEmpty)
    XCTAssertTrue(ModuleScanDecoder.codes([]).isEmpty)
  }

  func testReplySkipsPendingFramesForeignModulesAndUnrelatedServices() {
    let pendingThenPositive = OBDDecoder.messages("77E 03 7F 22 78\r77E 04 62 F1 86 01")
    XCTAssertEqual(
      ModuleScanDecoder.reply(pendingThenPositive, requestID: 0x714, prefix: [0x22, 0xF1, 0x86]),
      .positive(ecu: "77E", payload: [0x01]))
    let negative = OBDDecoder.messages("77E 03 7F 22 31")
    XCTAssertEqual(
      ModuleScanDecoder.reply(negative, requestID: 0x714, prefix: [0x22, 0xF1, 0x86]),
      .negative(ecu: "77E", code: 0x31))
    // A different record, another service's rejection, and another module are not answers.
    for text in ["77E 04 62 F1 87 01", "77E 03 7F 19 11", "7E8 06 41 00 BE 3F A8 13"] {
      XCTAssertNil(
        ModuleScanDecoder.reply(
          OBDDecoder.messages(text), requestID: 0x714, prefix: [0x22, 0xF1, 0x86]), text)
    }
    XCTAssertNil(
      ModuleScanDecoder.reply(
        OBDDecoder.messages("7E8 04 62 F1 86 01"), requestID: 0x714, prefix: [0x22, 0xF1, 0x86],
        from: "77E"))
  }

  func testIdentificationTextRequiresPrintableBytes() {
    XCTAssertEqual(ModuleIdentificationRecord(did: 0xF187, bytes: Array("3D0907551 ".utf8) + [0, 0xFF]).text, "3D0907551")
    XCTAssertNil(ModuleIdentificationRecord(did: 0xF18C, bytes: [0x01, 0x02, 0xA0]).text)
    XCTAssertNil(ModuleIdentificationRecord(did: 0xF18C, bytes: [0, 0, 0xFF]).text)
    XCTAssertEqual(ModuleIdentificationRecord(did: 0xF18C, bytes: [0x01, 0xA0]).hex, "01 A0")
  }

  func testScanReadsIdentificationAndFaultMemoryThenRestoresAddressing() async throws {
    let adapter = ScanAdapter(modules: [
      0x7E0: [
        "22F186": "7E8 04 62 F1 86 01",
        "22F190": "7E8 10 14 62 F1 90 57 56 57\r7E8 21 5A 5A 5A 33 44 5A 38\r7E8 22 38 30 30 31 32 33 34",
        "22F187": "7E8 10 0C 62 F1 87 33 44 30\r7E8 21 39 30 37 35 35 31 AA",
        "19020D": "7E8 07 59 02 FF 01 71 00 09",
      ],
      0x714: [
        "22F186": "77E 03 7F 22 31",
        "22F197": "77E 07 62 F1 97 4B 4F 4D 42",
        "19020D": "77E 03 7F 19 11",
      ],
      0x740: [
        "22F186": "748 04 62 F1 86 01",
        "19020D": "748 03 59 02 FF",
      ],
    ])
    let recorder = ProgressRecorder()
    let result = try await ELM327Session(transport: adapter).scanModules { progress in
      await recorder.append(progress)
      return true
    }
    XCTAssertEqual(result.modules.map(\.requestID), [0x714, 0x740, 0x7E0])
    XCTAssertEqual(result.modules.map(\.responseID), ["77E", "748", "7E8"])
    XCTAssertTrue(result.isComplete)
    XCTAssertTrue(result.flowControlConfigured)
    XCTAssertEqual(result.probedAddresses, 247)

    let engine = try XCTUnwrap(result.modules.last)
    XCTAssertEqual(engine.record(0xF190)?.text, "WVWZZZ3DZ88001234")
    XCTAssertEqual(engine.record(0xF187)?.text, "3D0907551")
    XCTAssertEqual(engine.faultMemory, .read)
    XCTAssertEqual(engine.codes.map(\.display), ["P0171-00"])

    let body = result.modules[0]
    XCTAssertEqual(body.record(0xF197)?.text, "KOMB")
    XCTAssertEqual(body.faultMemory, .unsupported)
    XCTAssertEqual(body.negativeResponseCode, 0x11)
    XCTAssertTrue(body.codes.isEmpty)

    XCTAssertEqual(result.modules[1].faultMemory, .read)
    XCTAssertTrue(result.modules[1].codes.isEmpty)
    XCTAssertEqual(result.codeCount, 1)

    let commands = await adapter.commands
    XCTAssertTrue(commands.allSatisfy(AdapterCommandPolicy.allows))
    XCTAssertEqual(Array(commands.prefix(4)), ["ATDPN", "ATCF700", "ATCM700", "ATST19"])
    XCTAssertEqual(Array(commands.suffix(4)), ["ATFCSM0", "ATAR", "ATSH7DF", "ATST32"])
    XCTAssertFalse(commands.contains("ATSH7DF22F186"))
    XCTAssertEqual(commands.filter { $0 == "ATFCSM1" }.count, 1)
    let header = await adapter.header
    XCTAssertEqual(header, 0x7DF)

    let progress = await recorder.values
    XCTAssertEqual(progress.filter { $0.phase == .discovering }.count, 247)
    XCTAssertEqual(progress.last, .init(phase: .reading, completed: 3, total: 3, found: 3))
  }

  func testNonCANAndUnconfirmedProtocolsSendNoModuleRequests() async throws {
    for (reply, expectUnsupported) in [("A3", true), ("5", true), ("A0", false), ("?", false)] {
      let adapter = ScanAdapter(modules: [:], protocolReply: reply)
      do {
        _ = try await ELM327Session(transport: adapter).scanModules()
        XCTFail("Expected the scan to refuse \(reply)")
      } catch let error as ModuleScanError {
        if expectUnsupported {
          guard case .unsupportedBus = error else { return XCTFail("\(error)") }
        } else {
          guard case .unavailableProtocol = error else { return XCTFail("\(error)") }
        }
      }
      let commands = await adapter.commands
      XCTAssertEqual(commands, ["ATDPN"])
    }
  }

  func testStoppedSweepReadsFoundModulesAndReportsIncomplete() async throws {
    let adapter = ScanAdapter(modules: [
      0x701: ["22F186": "709 04 62 F1 86 01", "19020D": "709 07 59 02 FF C1 00 87 08"],
      0x7E0: ["22F186": "7E8 04 62 F1 86 01"],
    ])
    let result = try await ELM327Session(transport: adapter).scanModules { progress in
      !(progress.phase == .discovering && progress.completed == 5)
        && progress.phase == .discovering
    }
    XCTAssertFalse(result.isComplete)
    XCTAssertEqual(result.probedAddresses, 5)
    XCTAssertEqual(result.modules.map(\.requestID), [0x701])
    XCTAssertEqual(result.modules[0].codes.map(\.display), ["U0100-87"])
    let commands = await adapter.commands
    XCTAssertEqual(Array(commands.suffix(4)), ["ATFCSM0", "ATAR", "ATSH7DF", "ATST32"])
  }

  func testRejectedFlowControlStillReadsSingleFrameAnswers() async throws {
    let adapter = ScanAdapter(
      modules: [0x7E0: ["22F186": "7E8 04 62 F1 86 01", "19020D": "7E8 03 59 02 FF"]],
      rejected: ["ATFCSH7E0", "ATFCSM0"])
    let result = try await ELM327Session(transport: adapter).scanModules()
    XCTAssertFalse(result.flowControlConfigured)
    XCTAssertEqual(result.modules.first?.faultMemory, .read)
    let commands = await adapter.commands
    XCTAssertFalse(commands.contains("ATFCSM1"))
    let header = await adapter.header
    XCTAssertEqual(header, 0x7DF)
  }

  func testCancellationRestoresFunctionalAddressing() async throws {
    let adapter = ScanAdapter(modules: [:], cancelAfterProbes: 3)
    let session = ELM327Session(transport: adapter)
    let task = Task { try await session.scanModules() }
    await adapter.setCanceller { task.cancel() }
    do {
      _ = try await task.value
      XCTFail("Expected cancellation")
    } catch { XCTAssertTrue(error is CancellationError) }
    let commands = await adapter.commands
    XCTAssertEqual(Array(commands.suffix(4)), ["ATFCSM0", "ATAR", "ATSH7DF", "ATST32"])
    let closed = await adapter.closed
    XCTAssertFalse(closed)
  }

  func testFailedRestoreClosesConnection() async throws {
    let adapter = ScanAdapter(modules: [:], rejected: ["ATAR"])
    do {
      _ = try await ELM327Session(transport: adapter).scanModules()
      XCTFail("Expected the restore failure to surface")
    } catch { XCTAssertTrue(error is DiagnosticError) }
    let closed = await adapter.closed
    XCTAssertTrue(closed)
  }

  func testBusFailureStopsSweepAndRestores() async throws {
    let adapter = ScanAdapter(modules: [0x700: ["22F186": "CAN ERROR"]])
    do {
      _ = try await ELM327Session(transport: adapter).scanModules()
      XCTFail("Expected a vehicle failure")
    } catch { XCTAssertTrue(error is DiagnosticError) }
    let commands = await adapter.commands
    XCTAssertEqual(commands.filter { $0 == "22F186" }.count, 1)
    XCTAssertEqual(Array(commands.suffix(4)), ["ATFCSM0", "ATAR", "ATSH7DF", "ATST32"])
  }

  func testIdentifierReadsAreOmittedFromDefaultCaptures() {
    XCTAssertTrue(AdapterExchange(request: "22F190", response: "").containsIdentifiers)
    XCTAssertFalse(AdapterExchange(request: "19020D", response: "").containsIdentifiers)
  }
}

private actor ProgressRecorder {
  var values: [ModuleScanProgress] = []
  func append(_ value: ModuleScanProgress) { values.append(value) }
}

/// Answers requests according to the header most recently set with ATSH.
private actor ScanAdapter: ELMTransport {
  private let modules: [UInt16: [String: String]]
  private let protocolReply: String
  private let rejected: Set<String>
  private let cancelAfterProbes: Int?
  private var canceller: (@Sendable () -> Void)?
  private var probes = 0
  var commands: [String] = []
  var header: UInt16 = 0x7DF
  var closed = false

  init(
    modules: [UInt16: [String: String]], protocolReply: String = "A6", rejected: Set<String> = [],
    cancelAfterProbes: Int? = nil
  ) {
    self.modules = modules
    self.protocolReply = protocolReply
    self.rejected = rejected
    self.cancelAfterProbes = cancelAfterProbes
  }

  func setCanceller(_ canceller: @escaping @Sendable () -> Void) { self.canceller = canceller }
  func open() async throws {}
  func close() async { closed = true }

  func exchange(_ command: String, timeout: Duration) async throws -> String {
    try Task.checkCancellation()
    commands.append(command)
    if command == "ATDPN" { return protocolReply }
    if rejected.contains(command) { return "?" }
    if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) {
      header = value
      return "OK"
    }
    if command.hasPrefix("AT") { return "OK" }
    if command == "22F186" {
      probes += 1
      if let cancelAfterProbes, probes == cancelAfterProbes {
        while canceller == nil { await Task.yield() }
        canceller?()
      }
    }
    return modules[header]?[command] ?? "NO DATA"
  }
}
