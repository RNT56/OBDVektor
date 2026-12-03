import Foundation
import XCTest

final class DropdownAdoptionTests: XCTestCase {
    func testProductChoiceControlsUseSharedSurfacesAndMeaningfulTriggerLabels() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent("Sources/ApexApp", isDirectory: true)
        let enumeration = try XCTUnwrap(FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))
        let files = enumeration.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty, "The product sources must be available to check dropdown adoption.")

        // CommandMenu, CommandGroup and .contextMenu remain native. Their names
        // do not match these constructors. VectorSegments owns the native segmented picker.
        let nativeConstructor = try NSRegularExpression(pattern: #"\b(?:Picker|Menu)\s*[({]"#)
        let blankTriggerLabel = try NSRegularExpression(
            pattern: #"\bVector(?:Select|Segments|ActionMenu)\s*\(\s*"\s*""#)
        let comments = try NSRegularExpression(pattern: #"/\*[\s\S]*?\*/|//[^\n]*"#)
        let commentsAndStrings = try NSRegularExpression(
            pattern: #"/\*[\s\S]*?\*/|//[^\n]*|"(?:\\.|[^"\\])*""#)
        var violations: [String] = []

        for file in files.sorted(by: { $0.path < $1.path }) {
            let source = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            let code = commentsAndStrings.stringByReplacingMatches(in: source, range: range, withTemplate: " ")
            let labels = comments.stringByReplacingMatches(in: source, range: range, withTemplate: " ")
            let constructors = nativeConstructor.matches(in: code, range: NSRange(code.startIndex..., in: code))
            if constructors.contains(where: { match in
                let constructor = (code as NSString).substring(with: match.range)
                return file.lastPathComponent != "VectorSegments.swift" || !constructor.hasPrefix("Picker")
            }) {
                violations.append("\(file.lastPathComponent) uses a native product Picker/Menu constructor.")
            }
            if blankTriggerLabel.firstMatch(in: labels, range: NSRange(labels.startIndex..., in: labels)) != nil {
                violations.append("\(file.lastPathComponent) gives a shared selector/action trigger an empty accessible title.")
            }
        }
        XCTAssertTrue(violations.isEmpty, violations.joined(separator: "\n"))
    }
}
