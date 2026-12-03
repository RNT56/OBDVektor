import SwiftUI
import ApexCore

/// Coding as bytes and bits. The module defines what a bit means; this only makes each one
/// visible and changeable, and shows exactly what differs from the value read from the car.
enum CodingBits {
    /// The bytes a draft describes, or nil when it is not complete hexadecimal.
    static func bytes(from text: String) -> [UInt8]? { HexBytes(text: text)?.bytes }
    static func text(_ bytes: [UInt8]) -> String { HexBytes(bytes).text }

    static func isSet(_ bytes: [UInt8], byte: Int, bit: Int) -> Bool {
        bytes.indices.contains(byte) && (0...7).contains(bit) && bytes[byte] & (1 << UInt8(bit)) != 0
    }
    static func toggled(_ bytes: [UInt8], byte: Int, bit: Int) -> [UInt8] {
        guard bytes.indices.contains(byte), (0...7).contains(bit) else { return bytes }
        var result = bytes
        result[byte] ^= 1 << UInt8(bit)
        return result
    }
    /// Every bit that differs, as (byte, bit, new state), lowest byte first.
    static func changes(from original: [UInt8], to edited: [UInt8]) -> [(byte: Int, bit: Int, set: Bool)] {
        guard original.count == edited.count else { return [] }
        var result: [(Int, Int, Bool)] = []
        for index in original.indices where original[index] != edited[index] {
            for bit in (0...7).reversed() where (original[index] ^ edited[index]) & (1 << UInt8(bit)) != 0 {
                result.append((index, bit, edited[index] & (1 << UInt8(bit)) != 0))
            }
        }
        return result
    }
}

struct CodingBitEditor: View {
    @Binding var text: String
    let original: [UInt8]

    var body: some View {
        // A draft of another length cannot be shown bit by bit; the text field stays the editor.
        if let bytes = CodingBits.bytes(from: text), bytes.count == original.count, !bytes.isEmpty {
            let changes = CodingBits.changes(from: original, to: bytes)
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 6) {
                        ForEach(bytes.indices, id: \.self) { index in row(index, bytes) }
                    }
                }
                .frame(maxHeight: 190)
                if changes.isEmpty {
                    Text(accessText("coding.bits.unchanged")).font(.system(size: 10)).foregroundStyle(Palette.muted)
                } else {
                    Text(accessFormat("coding.bits.changed", changes.count) + " " + changes.prefix(12).map {
                        accessFormat("coding.bits.change", $0.byte, $0.bit, $0.set ? 1 : 0)
                    }.joined(separator: ", ") + (changes.count > 12 ? " …" : ""))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
                    Button(accessText("coding.bits.reset")) { text = CodingBits.text(original) }.buttonStyle(ControlSurface(appearance: .quiet))
                }
            }
        }
    }

    private func row(_ index: Int, _ bytes: [UInt8]) -> some View {
        HStack(spacing: 5) {
            Text(accessFormat("coding.bits.byte", index)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                .frame(width: 52, alignment: .leading)
            Text(String(format: "%02X", bytes[index])).font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(bytes[index] == original[index] ? Palette.text : Palette.amber).frame(width: 22)
            ForEach((0...7).reversed(), id: \.self) { bit in
                let on = CodingBits.isSet(bytes, byte: index, bit: bit)
                let changed = on != CodingBits.isSet(original, byte: index, bit: bit)
                Button { text = CodingBits.text(CodingBits.toggled(bytes, byte: index, bit: bit)) } label: {
                    Text(on ? "1" : "0").font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .frame(width: 20, height: 20)
                        .foregroundStyle(on ? Palette.onAccent : Palette.muted)
                        .background(on ? (changed ? Palette.amber : Palette.accent) : Palette.bg, in: RoundedRectangle(cornerRadius: 4))
                        .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(changed ? Palette.amber : Palette.line) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessFormat("coding.bits.label", index, bit, on ? 1 : 0))
            }
        }
    }
}
