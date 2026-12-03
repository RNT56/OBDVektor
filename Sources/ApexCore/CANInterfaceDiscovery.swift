import Foundation

/// One CAN interface the connection sheet can offer.
public struct CANInterfaceDevice: Identifiable, Hashable, Sendable {
  public enum Kind: String, Sendable, CaseIterable {
    /// A serial port. Whether SLCAN firmware answers on it is only known after opening.
    case slcan
    case gsusb
    case pcan

    public var title: String {
      switch self {
      case .slcan: L10n.text("Serial CAN interface (SLCAN)", table: "CANInterfaces")
      case .gsusb: L10n.text("USB CAN interface (gs_usb)", table: "CANInterfaces")
      case .pcan: L10n.text("PEAK PCAN-USB", table: "CANInterfaces")
      }
    }
  }

  public let kind: Kind
  public let name: String
  /// The serial device path, the gs_usb `vendor:product@location` text, or the PCAN channel handle in hex.
  public let identifier: String
  public var id: String { "\(kind.rawValue):\(identifier)" }

  public init(kind: Kind, name: String, identifier: String) {
    self.kind = kind
    self.name = name
    self.identifier = identifier
  }
}

public enum CANInterfaceDiscovery {
  /// Everything that may be a CAN interface right now. PCAN channels appear only when the PCBUSB library is installed.
  public static func devices() -> [CANInterfaceDevice] {
    devices(serial: SerialDiscovery.devices(), usb: GSUSBDiscovery.devices(), pcan: try? DynamicPCANLibrary.load())
  }

  static func devices(serial: [SerialDevice], usb: [GSUSBDeviceInfo], pcan: (any PCANLibrary)?) -> [CANInterfaceDevice] {
    var found = usb.map { info in
      CANInterfaceDevice(kind: .gsusb, name: info.serialNumber.map { "\(info.name) (\($0))" } ?? info.name, identifier: info.id)
    }
    if let pcan {
      for channel in PCAN.usbChannels {
        // Only channels with an interface plugged in and not claimed by another program.
        guard let condition = pcan.channelCondition(channel: channel), condition & PCAN.channelAvailable != 0,
          let number = PCAN.channelNumber(channel)
        else { continue }
        found.append(.init(kind: .pcan, name: L10n.format("PCAN-USB channel %d", table: "CANInterfaces", number),
          identifier: String(format: "%02X", channel)))
      }
    }
    return found + serial.map { .init(kind: .slcan, name: $0.name, identifier: $0.path) }
  }

  /// A bus for `device`. Nothing is opened or sent until the caller opens it.
  public static func makeBus(_ device: CANInterfaceDevice, bitrate: CANBitrate, fdDataBitrate: CANFDDataBitrate? = nil,
    pcanLibrary: (any PCANLibrary)? = nil) throws -> any CANBus {
    switch device.kind {
    case .slcan:
      return SLCANBus(stream: POSIXByteStream(endpoint: .serial(path: device.identifier, baudRate: 115200)), bitrate: bitrate,
        fdDataBitrate: fdDataBitrate)
    case .gsusb:
      guard let info = GSUSBDeviceInfo(identifier: device.identifier, name: device.name) else { throw CANInterfaceError.deviceNotFound }
      return GSUSBBus(device: IOKitGSUSBDevice(info), bitrate: bitrate, fdDataBitrate: fdDataBitrate)
    case .pcan:
      guard let channel = UInt16(device.identifier, radix: 16), PCAN.usbChannels.contains(channel) else {
        throw CANInterfaceError.deviceNotFound
      }
      return PCANBus(channel: channel, bitrate: bitrate, fdDataBitrate: fdDataBitrate, library: pcanLibrary)
    }
  }
}
