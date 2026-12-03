import XCTest
@testable import ApexCore

/// Regenerates the bundled OBDb packs. It runs only when asked:
///
///     scripts/import-obdb.py --output data/obdb
///     VECTOR_OBDB_SOURCE=$PWD/data/obdb swift test --filter OBDbBundleGenerator
///
/// The conversion is the same code the app uses for a signal set in the Definitions folder,
/// so bundled and user-imported packs cannot drift apart.
final class OBDbBundleGenerator: XCTestCase {
  func testGenerateBundledPacks() throws {
    guard let source = ProcessInfo.processInfo.environment["VECTOR_OBDB_SOURCE"], !source.isEmpty else {
      throw XCTSkip("Set VECTOR_OBDB_SOURCE to a folder of OBDb signal sets to regenerate the bundled packs.")
    }
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/ApexCore/Resources")
    let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: source), includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    XCTAssertFalse(files.isEmpty)
    for old in try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
    where old.lastPathComponent.hasPrefix("pack-obdb-") {
      try FileManager.default.removeItem(at: old)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var vehicles = 0, values = 0, skipped = 0, bytes = 0
    var index: [BrandPackLibrary.CatalogEntry] = []
    for file in files {
      guard let result = try? OBDbImport.pack(from: try Data(contentsOf: file), fileName: file.deletingPathExtension().lastPathComponent) else { continue }
      var pack = result.pack
      pack.source = OBDbImport.credit + " Adapted for OBDVektor: \(result.converted) whole-byte read values kept, \(result.skipped) signals left out."
      let data = try encoder.encode(pack)
      // What is written must load exactly as the app will load it.
      XCTAssertEqual(try BrandPack.decode(data, trusted: true), pack)
      try data.write(to: resources.appendingPathComponent("pack-\(pack.id).json"), options: [.atomic])
      index.append(.init(id: pack.id, name: pack.name, modules: pack.modules.count, values: result.converted))
      vehicles += 1
      values += result.converted
      skipped += result.skipped
      bytes += data.count
    }
    // The app reads only this index at launch and loads a pack when the user switches it on.
    try encoder.encode(index.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
      .write(to: resources.appendingPathComponent("obdb-index.json"), options: [.atomic])
    print("OBDB-BUNDLE vehicles \(vehicles) values \(values) skipped \(skipped) bytes \(bytes)")
  }
}
