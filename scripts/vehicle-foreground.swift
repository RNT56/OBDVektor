import AppKit
import CoreImage
import Vision

// Produce a single foreground instance per source photograph, at its native resolution.
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: vehicle-foreground INPUT_DIRECTORY MASK_DIRECTORY\n".utf8))
    exit(2)
}
let input = URL(fileURLWithPath: arguments[0])
let output = URL(fileURLWithPath: arguments[1])
let manager = FileManager.default
try manager.createDirectory(at: output, withIntermediateDirectories: true)
let context = CIContext(options: [.cacheIntermediates: false])
let colorSpace = CGColorSpaceCreateDeviceGray()
var failures = 0
for file in try manager.contentsOfDirectory(at: input, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path })
where file.pathExtension.lowercased() == "jpg" {
    let maskFile = output.appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".png")
    if manager.fileExists(atPath: maskFile.path) { continue }
    do {
        try autoreleasepool {
            let handler = VNImageRequestHandler(url: file)
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            guard let observation = request.results?.first else { throw CocoaError(.fileReadCorruptFile) }
            let instances = observation.instanceMask
            CVPixelBufferLockBaseAddress(instances, .readOnly)
            var scores = [UInt8: Double]()
            let w = CVPixelBufferGetWidth(instances), h = CVPixelBufferGetHeight(instances)
            let stride = CVPixelBufferGetBytesPerRow(instances)
            let bytes = CVPixelBufferGetBaseAddress(instances)!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let label = bytes[y * stride + x]
                    if label == 0 { continue }
                    let dx = (Double(x) / Double(w) - 0.5) * 2
                    let dy = (Double(y) / Double(h) - 0.54) * 2
                    scores[label, default: 0] += 1.25 - min(1, dx * dx + dy * dy)
                }
            }
            CVPixelBufferUnlockBaseAddress(instances, .readOnly)
            guard let label = scores.max(by: { $0.value < $1.value })?.key else { throw CocoaError(.fileReadCorruptFile) }
            let mask = try observation.generateScaledMaskForImage(forInstances: IndexSet(integer: Int(label)), from: handler)
            try context.writePNGRepresentation(of: CIImage(cvPixelBuffer: mask), to: maskFile, format: .L8, colorSpace: colorSpace)
        }
    } catch {
        failures += 1
        FileHandle.standardError.write(Data("\(file.lastPathComponent) \(error.localizedDescription)\n".utf8))
    }
}
print("Foreground masks complete. Unresolved images: \(failures)")
