import ApexCore
import SwiftUI

struct BenchDiagnostics: View {
    @EnvironmentObject private var store: Workbench
    let height: CGFloat
    @State private var section = Section.codes
    @State private var page = 0

    private enum Section: CaseIterable {
        case codes, readiness, responses
        var title: String {
            switch self {
            case .codes: L10n.text("Fault codes")
            case .readiness: L10n.text("Readiness")
            case .responses: DeskCopy.text("bench.responses")
            }
        }
    }

    private struct Row: Identifiable {
        let id: String
        let title: String
        let detail: String
        let status: String
        var attention: Bool
    }

    private var snapshot: DiagnosticDeskSnapshot {
        DiagnosticDeskSnapshot(faults: store.faults, coverage: store.diagnosticCoverage, readiness: store.readinessCoverage,
            scannedAt: store.diagnosticsScannedAt, isConnected: store.status.isConnected, isReading: store.isScanning,
            origin: store.isReplay ? .replay : (store.status == .demo ? .simulation : .vehicle))
    }

    private var rows: [Row] {
        switch section {
        case .codes:
            store.faults.map { Row(id: $0.id, title: $0.code, detail: $0.localizedTitle,
                status: "ECU " + $0.ecu + " · " + $0.localizedStatus + " · " + snapshot.evidence(for: $0).title, attention: true) }
        case .readiness:
            store.readiness.sorted { $0.complete == $1.complete ? $0.id < $1.id : !$0.complete }.map {
                Row(id: $0.id, title: $0.localizedName, detail: "ECU " + $0.ecu,
                    status: diagnosticText($0.complete ? "readiness.complete" : "readiness.incomplete"), attention: !$0.complete)
            }
        case .responses:
            store.diagnosticCoverage.sorted { $0.ecu == $1.ecu ? $0.service.rawValue < $1.service.rawValue : $0.ecu < $1.ecu }.map {
                Row(id: $0.id, title: "ECU " + $0.ecu, detail: $0.service.deskTitle + " · " + $0.service.rawValue,
                    status: $0.state.deskTitle, attention: $0.state != .success)
            }
        }
    }

    var body: some View {
        let results = rows
        let perPage = min(7, max(1, Int((height - 170) / 72)))
        let pages = max(1, (results.count + perPage - 1) / perPage)
        let current = min(page, pages - 1)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                ForEach(Section.allCases, id: \.self) { item in
                    Button { section = item; page = 0 } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 18, weight: .semibold))
                            Text(summary(for: item)).font(.system(size: min(62, max(42, height * 0.1)), weight: .medium, design: .rounded)).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 6)
                        .overlay(alignment: .bottomLeading) {
                            Rectangle().fill(item == section ? Palette.accent : Palette.line).frame(height: item == section ? 3 : 1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(item == section ? .isSelected : [])
                }
            }
            HStack {
                Text(store.benchScan.title).font(.title3.weight(.semibold))
                if let time = store.diagnosticsScannedAt {
                    Text(time, style: .time).font(.callout.monospacedDigit()).foregroundStyle(Palette.muted)
                }
                Spacer()
                if pages > 1 { BenchPager(index: $page, count: pages) }
                Button(diagnosticText(store.isScanning ? "action.reading" : "action.readMemory")) { store.scanDiagnostics() }
                    .buttonStyle(ControlSurface()).disabled(store.isScanning)
            }
            if results.isEmpty {
                Text(section == .codes ? store.benchScan.title : diagnosticText(section == .readiness ? "readiness.notRead" : "coverage.notRead"))
                    .font(.system(size: 27, weight: .medium)).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(Array(results.dropFirst(current * perPage).prefix(perPage))) { row in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                            Text(row.detail).font(.callout).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(row.status).font(.system(size: 16, weight: .medium))
                            .foregroundStyle(row.attention ? Palette.amber : Palette.text).multilineTextAlignment(.trailing)
                    }.accessibilityElement(children: .combine)
                    Divider()
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 12)
        .onChange(of: pages) { _, count in page = min(page, count - 1) }
    }

    private func summary(for section: Section) -> String {
        switch section {
        case .codes:
            return snapshot.respondedCount > 0 || !store.faults.isEmpty ? String(store.faults.count) : "—"
        case .readiness:
            return store.readiness.isEmpty ? "—" : "\(store.completedMonitorCount) / \(store.readiness.count)"
        case .responses:
            let coverage = store.diagnosticCoverage
            return coverage.isEmpty ? "—" : "\(coverage.filter { $0.state == .success }.count) / \(coverage.count)"
        }
    }
}
