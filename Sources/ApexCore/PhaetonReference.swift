import Foundation

/// Published factory engine specifications attached to an explicitly selected catalog reference.
public struct VehicleTechnicalReference: Codable, Equatable, Sendable {
  public let engineDesignation: String
  public let productionYears: ClosedRange<Int>
  public let displacementCC: Int
  public let peakPowerKW: Int
  /// Metric horsepower (PS), as published by Volkswagen.
  public let peakPowerPS: Int
  public let peakPowerRPM: Int
  public let peakTorqueNM: Int
  public let peakTorqueRPM: ClosedRange<Int>
  public let sourceURL: String
}

/// The two published family wheelbases. The selected vehicle's actual body requires its build specification.
public struct VehicleFamilyDimensions: Codable, Equatable, Sendable {
  public let standardWheelbaseMM: Int
  public let longWheelbaseMM: Int
  public let sourceURL: String
}

extension CatalogVehicle {
  public var technicalReference: VehicleTechnicalReference? {
    let components = id.split(separator: ":")
    guard components.count == 4, components[0] == "vw", components[1] == "phaeton",
      make == "Volkswagen", model == "Phaeton",
      let index = Int(components[2]), let reference = PhaetonFactoryReference.engines[index],
      Int(components[3]) == year, reference.productionYears.contains(year),
      engine == "\(reference.engineDesignation) · \(reference.peakPowerKW) kW",
      source == reference.sourceURL
    else { return nil }
    return reference
  }

  public var familyDimensions: VehicleFamilyDimensions? {
    guard make == "Volkswagen", model == "Phaeton", (2002...2016).contains(year) else { return nil }
    return PhaetonFactoryReference.dimensions
  }
}

private enum PhaetonFactoryReference {
  static let source = "https://www.volkswagen-newsroom.com/en/engine-versions-phaeton-profile-19709"
  // Keys match the ten stable factory variant identifiers in import-vehicle-data.py.
  // Values are factual transcriptions of Volkswagen Classic's engine table.
  static let engines: [Int: VehicleTechnicalReference] = [
    0: .init(
      engineDesignation: "3.2 V6", productionYears: 2002...2008, displacementCC: 3189,
      peakPowerKW: 177, peakPowerPS: 241, peakPowerRPM: 6200,
      peakTorqueNM: 315, peakTorqueRPM: 2400...2400, sourceURL: source),
    1: .init(
      engineDesignation: "3.6 V6 FSI", productionYears: 2008...2015, displacementCC: 3597,
      peakPowerKW: 206, peakPowerPS: 280, peakPowerRPM: 6250,
      peakTorqueNM: 370, peakTorqueRPM: 2500...2500, sourceURL: source),
    2: .init(
      engineDesignation: "4.2 V8", productionYears: 2003...2016, displacementCC: 4172,
      peakPowerKW: 246, peakPowerPS: 335, peakPowerRPM: 6500,
      peakTorqueNM: 430, peakTorqueRPM: 3500...3500, sourceURL: source),
    3: .init(
      engineDesignation: "6.0 W12", productionYears: 2002...2005, displacementCC: 5998,
      peakPowerKW: 309, peakPowerPS: 420, peakPowerRPM: 6000,
      peakTorqueNM: 550, peakTorqueRPM: 3000...3000, sourceURL: source),
    4: .init(
      engineDesignation: "6.0 W12", productionYears: 2005...2016, displacementCC: 5998,
      peakPowerKW: 331, peakPowerPS: 450, peakPowerRPM: 6050,
      peakTorqueNM: 560, peakTorqueRPM: 2750...5200, sourceURL: source),
    5: .init(
      engineDesignation: "3.0 V6 TDI", productionYears: 2004...2007, displacementCC: 2967,
      peakPowerKW: 165, peakPowerPS: 224, peakPowerRPM: 4000,
      peakTorqueNM: 450, peakTorqueRPM: 1400...3250, sourceURL: source),
    6: .init(
      engineDesignation: "3.0 V6 TDI", productionYears: 2007...2008, displacementCC: 2967,
      peakPowerKW: 171, peakPowerPS: 233, peakPowerRPM: 4000,
      peakTorqueNM: 450, peakTorqueRPM: 1500...3500, sourceURL: source),
    7: .init(
      engineDesignation: "3.0 V6 TDI", productionYears: 2008...2013, displacementCC: 2967,
      peakPowerKW: 176, peakPowerPS: 240, peakPowerRPM: 4000,
      peakTorqueNM: 500, peakTorqueRPM: 1500...3000, sourceURL: source),
    8: .init(
      engineDesignation: "3.0 V6 TDI", productionYears: 2013...2015, displacementCC: 2967,
      peakPowerKW: 180, peakPowerPS: 245, peakPowerRPM: 4000,
      peakTorqueNM: 500, peakTorqueRPM: 1500...3000, sourceURL: source),
    9: .init(
      engineDesignation: "5.0 V10 TDI", productionYears: 2002...2006, displacementCC: 4921,
      peakPowerKW: 230, peakPowerPS: 313, peakPowerRPM: 3750,
      peakTorqueNM: 750, peakTorqueRPM: 2000...2000, sourceURL: source),
  ]

  static let dimensions = VehicleFamilyDimensions(
    standardWheelbaseMM: 2881, longWheelbaseMM: 3001,
    sourceURL:
      "https://www.volkswagen-newsroom.com/en/the-new-phaeton-international-driving-presentation-in-sanya-china-3029"
  )
}
