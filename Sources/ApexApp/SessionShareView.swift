import AppKit
import ApexCore
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

enum SessionShareQRCode {
    /// Rendered as hard pixels: a smoothed code scans poorly from a laptop screen.
    static func image(for text: String, side: CGFloat = 320) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        let scale = max(1, (side / output.extent.width).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let rendered = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: rendered, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

/// Start, stop and hand out the link for the read-only browser view of the running session.
struct SessionSharePanel: View {
    @ObservedObject private var controller: SessionShareController
    @State private var selection: URL?
    @State private var copied = false

    init(controller: SessionShareController) {
        self.controller = controller
    }

    private var link: URL? {
        if let selection, controller.links.contains(selection) { return selection }
        return controller.links.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    InstrumentCaption(shareText("Share session"), tint: Palette.accent)
                    Text(shareText("Let someone watch")).font(.system(size: 22, weight: .medium)).tracking(-0.5)
                    Text(shareText("A second person opens a link in any browser and follows live values, fault codes and the module scan. They can only watch."))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if controller.isSharing {
                    WorkspaceTag(text: shareText("Sharing active"))
                }
            }
            if let error = controller.errorText {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
            }
            if controller.isSharing, let link {
                active(link)
            }
            privacy
            HStack(spacing: 12) {
                Toggle(shareText("Hide VIN for viewers"), isOn: $controller.hideVIN)
                    .toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
                Spacer()
                if controller.isSharing || controller.isStarting {
                    Button(shareText("Stop sharing")) { controller.stop() }.buttonStyle(ControlSurface())
                } else {
                    Button(shareText(controller.isStarting ? "Starting …" : "Start sharing")) {
                        Task { await controller.start() }
                    }
                    .buttonStyle(ControlSurface(appearance: .solid))
                }
            }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
        .foregroundStyle(Palette.text)
        .onChange(of: controller.links) { _, _ in selection = nil; copied = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }

    private func active(_ link: URL) -> some View {
        HStack(alignment: .top, spacing: 18) {
            if let code = SessionShareQRCode.image(for: link.absoluteString) {
                Image(nsImage: code).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 132, height: 132).padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(shareText("QR code of the link"))
            }
            VStack(alignment: .leading, spacing: 11) {
                InstrumentCaption(shareText("Link"))
                Text(link.absoluteString)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link.absoluteString, forType: .string)
                        copied = true
                    } label: {
                        Label(shareText(copied ? "Copied" : "Copy link"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(ControlSurface())
                    if controller.links.count > 1 {
                        VectorSegments(
                            shareText("Address"), selection: Binding(get: { link }, set: { selection = $0; copied = false }),
                            options: controller.links.map { VectorOption($0, $0.host() ?? $0.absoluteString) }
                        )
                        .help(shareText("This Mac has several addresses. Pick the one in the network the viewer is on."))
                    }
                }
                HStack(spacing: 7) {
                    Image(systemName: controller.viewerCount > 0 ? "eye" : "eye.slash").accessibilityHidden(true)
                    Text(viewerText)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(controller.viewerCount > 0 ? Palette.accent : Palette.muted)
                if controller.isLoopbackOnly {
                    Text(shareText("No network address found. This link only works on this Mac until it joins a network."))
                        .font(.system(size: 11)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var viewerText: String {
        switch controller.viewerCount {
        case 0: shareText("Nobody is watching")
        case 1: shareText("1 person is watching")
        default: shareFormat("%d people are watching", controller.viewerCount)
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentCaption(shareText("What a viewer can see"))
            ForEach([
                "Anyone who has the link and is in the same network sees the status, the vehicle name, the VIN (masked if you choose so), live values, fault codes and the module scan summary.",
                "Viewers cannot change anything: no commands, no clearing, no access to files or other parts of the app.",
                "The page is served by this Mac itself over plain HTTP in the local network. It is not encrypted and there is no cloud service. For someone outside your network you need your own VPN or tunnel.",
                "Sharing ends when you stop it or quit OBDVektor. Every start creates a new link; old links stop working."
            ], id: \.self) { key in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("–").foregroundStyle(Palette.muted)
                    Text(shareText(key)).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
    }
}
