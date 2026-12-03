import SwiftUI
import AppKit
import ApexCore

extension Workbench {
    /// Names for a report: what the module reports about itself, else what a definition calls it.
    func moduleNames(for scan: ModuleScanResult) -> [UInt16: String] {
        var names: [UInt16: String] = [:]
        for module in scan.modules {
            let address = ModuleAddress(request: module.requestID, response: UInt16(module.responseID, radix: 16) ?? module.requestID)
            names[module.requestID] = module.record(0xF197)?.text ?? activeLibrary.capabilities(for: address).name?.text ?? module.displayName
        }
        return names
    }

    /// Keeps the current scan as the "before" picture. The next scan is then reported against it.
    func keepScanAsBaseline() {
        guard let moduleScan else { return }
        baselineModuleScan = moduleScan
    }
    func discardScanBaseline() { baselineModuleScan = nil }

    /// The baseline when it is an earlier scan than the one on screen.
    var comparableBaseline: ModuleScanResult? {
        guard let baseline = baselineModuleScan, let current = moduleScan, baseline.completedAt < current.completedAt else { return nil }
        return baseline
    }

    func scanReportHTML() -> String? {
        guard let scan = moduleScan else { return nil }
        // The VIN and serial numbers stay out of a file that is meant to be handed on.
        return ModuleScanReport.html(before: comparableBaseline, after: scan, vehicle: vehicle.isDemo ? nil : vehicle.localizedName, vin: nil, names: moduleNames(for: scan))
    }

    func exportScanReport() {
        guard let html = scanReportHTML() else { return }
        let panel = NSSavePanel()
        panel.title = moduleText("report.export")
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "OBDVektor-Scan-\(Date().formatted(.iso8601.year().month().day())).html"
        NativeMenuLocalization.localizePanel(panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(html.utf8).write(to: url, options: [.atomic]) } catch { notification = L10n.error(error) }
    }
}

/// Where each module sits on the drawing. Pure geometry, so it can be tested.
enum ModuleTopologyLayout {
    /// The module the others are drawn around: the gateway when the scan found one.
    static func hub(in modules: [ScannedModule], names: [UInt16: String]) -> UInt16? {
        modules.first { module in
            let name = (names[module.requestID] ?? "").lowercased()
            return name.contains("gateway") || name.contains("datenbus")
        }?.requestID
    }

    /// Unit positions in -1...1. Up to 14 modules share one ring, more are split over two.
    static func positions(count: Int) -> [CGPoint] {
        guard count > 0 else { return [] }
        let outer = count > 14 ? Int((Double(count) * 0.6).rounded(.up)) : count
        var points: [CGPoint] = []
        for index in 0..<count {
            let onOuter = index < outer
            let total = onOuter ? outer : count - outer
            let position = onOuter ? index : index - outer
            let radius = onOuter ? 1.0 : 0.56
            let angle = (Double(position) + (onOuter ? 0 : 0.5)) / Double(total) * 2 * Double.pi - Double.pi / 2
            points.append(CGPoint(x: cos(angle) * radius, y: sin(angle) * radius))
        }
        return points
    }
}

/// The scanned modules as a map: one node each, coloured by what its fault memory said.
struct ModuleTopologyView: View {
    @EnvironmentObject private var store: Workbench
    let result: ModuleScanResult

    private func color(_ module: ScannedModule) -> Color {
        guard module.faultMemory == .read else { return Palette.muted }
        return module.codes.isEmpty ? Palette.accent : Palette.amber
    }

    var body: some View {
        let names = store.moduleNames(for: result)
        let hubID = ModuleTopologyLayout.hub(in: result.modules, names: names)
        let ring = result.modules.filter { $0.requestID != hubID }
        let units = ModuleTopologyLayout.positions(count: ring.count)
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                let reach = CGSize(width: geometry.size.width / 2 - 62, height: geometry.size.height / 2 - 30)
                let points = units.map { CGPoint(x: center.x + $0.x * reach.width, y: center.y + $0.y * reach.height) }
                ZStack {
                    Canvas { context, _ in
                        for (index, point) in points.enumerated() {
                            var path = Path()
                            path.move(to: center)
                            path.addLine(to: point)
                            context.stroke(path, with: .color(color(ring[index]).opacity(0.35)), lineWidth: 1)
                        }
                    }
                    .accessibilityHidden(true)
                    hubNode(result.modules.first { $0.requestID == hubID }, names: names).position(center)
                    ForEach(Array(ring.enumerated()), id: \.element.id) { index, module in
                        node(module, name: names[module.requestID] ?? module.displayName).position(points[index])
                    }
                }
            }
            .frame(height: 400)
            HStack(spacing: 16) {
                legend(Palette.accent, moduleText("map.legend.clear"))
                legend(Palette.amber, moduleText("map.legend.faults"))
                legend(Palette.muted, moduleText("map.legend.unread"))
            }
            Text(moduleText("map.note")).font(.system(size: 10)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).font(.system(size: 10)).foregroundStyle(Palette.muted)
        }
    }

    private func hubNode(_ module: ScannedModule?, names: [UInt16: String]) -> some View {
        Group {
            if let module {
                node(module, name: names[module.requestID] ?? module.displayName, emphasized: true)
            } else {
                VStack(spacing: 2) {
                    Image(systemName: "cable.connector").font(.system(size: 14)).accessibilityHidden(true)
                    Text(moduleText("map.connector")).font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(Palette.muted).padding(10)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line) }
            }
        }
    }

    private func node(_ module: ScannedModule, name: String, emphasized: Bool = false) -> some View {
        let tint = color(module)
        return Button { store.openModule(module) } label: {
            VStack(spacing: 2) {
                Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 5) {
                    Text(module.requestAddress).font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
                    if module.faultMemory == .read, !module.codes.isEmpty {
                        Text(L10n.integer(module.codes.count)).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Palette.amber)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5).frame(width: emphasized ? 128 : 112)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(emphasized ? 0.9 : 0.6), lineWidth: emphasized ? 1.5 : 1) }
        }
        .buttonStyle(.plain).foregroundStyle(Palette.text)
        .disabled(!store.status.reachesModules || store.isReplay)
        .accessibilityLabel(moduleFormat("map.node", name, module.requestAddress, module.faultMemory == .read ? module.codes.count : 0))
    }
}

/// The scan sheet's tools: list or map, keeping a pre-scan, and exporting the report.
struct ModuleScanTools: View {
    @EnvironmentObject private var store: Workbench
    @Binding var showsMap: Bool

    var body: some View {
        HStack(spacing: 10) {
            VectorSegments(moduleText("view.title"), selection: $showsMap, options: [
                VectorOption(false, moduleText("view.list")), VectorOption(true, moduleText("view.map"))
            ])
            Spacer(minLength: 8)
            if let baseline = store.baselineModuleScan {
                Text(moduleFormat("report.baseline", L10n.date(baseline.completedAt, dateStyle: .omitted, timeStyle: .shortened)))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                Button(moduleText("report.discard")) { store.discardScanBaseline() }.buttonStyle(ControlSurface(appearance: .quiet))
            } else {
                Button(moduleText("report.keep")) { store.keepScanAsBaseline() }.buttonStyle(ControlSurface(appearance: .quiet))
                    .help(moduleText("report.keep.help"))
            }
            Button(moduleText(store.comparableBaseline == nil ? "report.export" : "report.exportCompare")) { store.exportScanReport() }
                .buttonStyle(ControlSurface())
        }
    }
}
