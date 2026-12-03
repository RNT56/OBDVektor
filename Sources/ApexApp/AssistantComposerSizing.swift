import AppKit
import Foundation

@MainActor
enum AssistantComposerSizing {
    static func editorHeight(text: String, composerWidth: CGFloat, maximum: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 70 }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        paragraph.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14),
            .paragraphStyle: paragraph
        ]
        let measuringText = text.hasSuffix("\n") ? text + " " : text
        let contentWidth = max(80, composerWidth - 44)
        let bounds = (measuringText as NSString).boundingRect(
            with: NSSize(width: contentWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
        return min(maximum, max(70, ceil(bounds.height) + 16))
    }
}
