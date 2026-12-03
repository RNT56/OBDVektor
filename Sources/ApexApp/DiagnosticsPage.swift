import SwiftUI
import ApexCore

struct DiagnosticsPage: View {
  @EnvironmentObject private var store: Workbench
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var selectedFaultID: String?
  @State private var statusFilter: DiagnosticFindingStatus?
  @State private var query = ""
  @State private var readinessQuery = ""
  private enum Section { case findings, coverage }
  @State private var section = Section.findings
  @State private var showCodeReference = false
  @FocusState private var searching: Bool

  init(initialFaultID: String? = nil) {
    _selectedFaultID = State(initialValue: initialFaultID)
  }

  private var snapshot: DiagnosticDeskSnapshot {
    DiagnosticDeskSnapshot(
      faults: store.faults, coverage: store.diagnosticCoverage,
      readiness: store.readinessCoverage, scannedAt: store.diagnosticsScannedAt,
      isConnected: store.status.isConnected, isReading: store.isScanning,
      origin: store.isReplay ? .replay : (store.status.isDemo ? .simulation : .vehicle))
  }
  private var filteredFaults: [VehicleFault] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return store.faults.filter { fault in
      (statusFilter == nil || DiagnosticFindingStatus(fault.status) == statusFilter)
        && (term.isEmpty || fault.code.localizedCaseInsensitiveContains(term)
          || fault.ecu.localizedCaseInsensitiveContains(term)
          || fault.localizedTitle.localizedCaseInsensitiveContains(term))
    }.sorted {
      if $0.code != $1.code { return $0.code < $1.code }
      if $0.ecu != $1.ecu { return $0.ecu < $1.ecu }
      return (DiagnosticFindingStatus($0.status).service?.rawValue ?? "FF")
        < (DiagnosticFindingStatus($1.status).service?.rawValue ?? "FF")
    }
  }
  private var selectedFault: VehicleFault? {
    DiagnosticDeskSnapshot.finding(id: selectedFaultID, in: filteredFaults)
  }
  private var canRead: Bool { store.status.isConnected && !store.isScanning }

  var body: some View {
    GeometryReader { geometry in
      let panelWidth = max(0, geometry.size.width - 56)
      let columnSpacing: CGFloat = 16
      let minimumListWidth: CGFloat = 300
      let minimumDetailWidth: CGFloat = 430
      let listWidth = min(350, max(minimumListWidth, panelWidth * 0.32))
      let detailWidth = max(0, panelWidth - listWidth - columnSpacing)
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          if !store.status.reachesModules && snapshot.state == .notRead {
            heading
            WorkspaceFeature(title: DeskCopy.text("diagnostics.start"), detail: DeskCopy.text("diagnostics.startDetail"),
                             illustration: .faultMemory) {
              Button { store.showConnection = true } label: {
                Label(L10n.text("Connect a vehicle"), systemImage: "cable.connector")
              }.buttonStyle(ControlSurface(appearance: .solid))
            }
            Text(DeskCopy.text("landing.offline")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            VehicleFilterLayout(minimumWidth: 240, spacing: 12) {
              WorkspaceRoute(title: diagnosticText("action.reference"), detail: DeskCopy.text("route.codes"),
                             symbol: "book.pages", tint: AppPage.diagnostics.tint) { showCodeReference = true }
              WorkspaceRoute(title: AppPage.cases.navigationTitle, detail: DeskCopy.text("route.cases"),
                             symbol: AppPage.cases.symbolName, tint: AppPage.cases.tint) { store.selectedPage = .cases }
              WorkspaceRoute(title: moduleText("action.open"), detail: DeskCopy.text("route.modules"),
                             symbol: "point.3.connected.trianglepath.dotted", tint: AppPage.vehicle.tint,
                             action: store.openModuleScan)
            }
          } else {
            WorkspaceHeaderLayout {
              heading
              actions
            }
            DiagnosticScanSummary(snapshot: snapshot)
            VectorSegments(L10n.text("Diagnostics"), selection: $section, options: [
              VectorOption(Section.findings, diagnosticText("memory.title"), icon: "list.bullet"),
              VectorOption(Section.coverage, DeskCopy.text("diagnostics.coverage"), icon: "checklist")
            ]).controlSize(.large)
            if section == .findings {
              if store.faults.isEmpty {
                faultMemory
              } else if panelWidth >= minimumListWidth + minimumDetailWidth + columnSpacing {
                HStack(alignment: .top, spacing: columnSpacing) {
                  faultMemory.frame(width: listWidth, alignment: .topLeading)
                  investigation.frame(width: detailWidth, alignment: .topLeading)
                }
              } else {
                faultMemory
                investigation
              }
            } else {
              responseCoverage
              readinessCoverage
            }
          }
        }
        .frame(width: panelWidth, alignment: .leading)
        .padding(.horizontal, 28).padding(.vertical, 24)
      }
    }
    .foregroundStyle(Palette.text)
    .sheet(isPresented: $showCodeReference) {
      FaultReferenceSheet(initialCode: selectedFault?.code)
    }
    .sheet(isPresented: $store.showFreezeFrame) { FreezeFrameSheet().environmentObject(store) }
    .sheet(isPresented: $store.showMonitorTests) { MonitorTestsSheet().environmentObject(store) }
    .sheet(isPresented: $store.showModuleScan) { ModuleScanSheet().environmentObject(store) }
    .modifier(FaultClearConfirmation(emission: true))
    .onChange(of: filteredFaults.map(\.id)) { _, ids in
      selectedFaultID = DiagnosticDeskSnapshot.reconciledSelection(selectedFaultID, availableIDs: ids)
    }
    .background {
      Button("") { searching = true }
        .keyboardShortcut("f", modifiers: .command)
        .hidden().accessibilityHidden(true)
    }
  }

  private var heading: some View {
    WorkspaceHeading(title: L10n.text("Diagnostics"), subtitle: diagnosticText("page.subtitle"), page: .diagnostics)
  }
  private var actions: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 9) {
        referenceActions
        readActions
      }
      VStack(alignment: .leading, spacing: 9) {
        HStack(spacing: 9) { referenceActions }
        HStack(spacing: 9) { readActions }
      }
      VStack(alignment: .leading, spacing: 9) {
        referenceActions
        readActions
      }
    }
  }
  @ViewBuilder private var referenceActions: some View {
    Button { store.selectedPage = .cases } label: {
      Label(CaseCopy.text("open"), systemImage: "folder")
    }
    .buttonStyle(ControlSurface())
    VectorActionMenu(diagnosticText("report.export"), icon: "square.and.arrow.up", items: [
      VectorMenuAction(diagnosticText("report.txt"), enabled: store.diagnosticsChecked) {
        DiagnosticExports.save(store, filename: "dtc_log.txt") { DiagnosticExports.faultText(store) }
      },
      VectorMenuAction(diagnosticText("report.json"), enabled: store.canExportFaultRows) {
        DiagnosticExports.save(store, filename: "dtc_log.json") { try DiagnosticExports.json(DiagnosticExports.faultRows(store)) }
      },
      VectorMenuAction(diagnosticText("report.readiness"), enabled: !store.readinessCoverage.isEmpty) {
        DiagnosticExports.save(store, filename: "readiness_tests.json") { try DiagnosticExports.json(DiagnosticExports.readinessRows(store.readinessCoverage)) }
      }
    ]).fixedSize()
    Button { showCodeReference = true } label: {
      Label(diagnosticText("action.reference"), systemImage: "book.closed")
    }
    .buttonStyle(ControlSurface())
    Button(action: store.openModuleScan) {
      Label(moduleText("action.open"), systemImage: "point.3.connected.trianglepath.dotted")
    }
    .buttonStyle(ControlSurface())
  }
  @ViewBuilder private var readActions: some View {
    if store.accessCeiling >= .clear {
      Button { store.requestFaultClear(.emission) } label: {
        Label(
          accessText(store.clearInProgress ? "action.clearing" : "action.clearEmission"),
          systemImage: "trash")
      }
      .buttonStyle(ControlSurface())
      .disabled(!store.canClearFaults || store.isScanning)
      .help(store.status == .live && !store.isReplay ? "" : accessText("help.live"))
    }
    Button(action: store.scanDiagnostics) {
      Label(
        diagnosticText(store.isScanning ? "action.reading" : "action.readMemory"),
        systemImage: "waveform.path.ecg")
    }
    .buttonStyle(ControlSurface(appearance: .solid))
    .disabled(!canRead)
  }
  private var faultMemory: some View {
    WorkspacePanel {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text(diagnosticText("memory.title")).font(.system(size: 16, weight: .semibold))
          Spacer()
          Text(L10n.integer(store.faults.count)).font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Palette.muted)
        }
        if store.faults.isEmpty {
          emptyMemory
        } else {
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
            TextField(diagnosticText("memory.search"), text: $query)
              .focused($searching).textFieldStyle(.plain).font(.system(size: 12))
              .accessibilityLabel(diagnosticText("memory.search"))
            if !query.isEmpty {
              Button { query = ""; searching = true } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
              }
              .buttonStyle(.plain).accessibilityLabel(L10n.text("Clear search"))
            }
          }
          .searchFieldSurface(focused: searching)
          VectorSelect(
            diagnosticText("memory.filter"), selection: $statusFilter,
            options: [VectorOption<DiagnosticFindingStatus?>(nil, diagnosticText("memory.all"))]
              + DiagnosticFindingStatus.allCases.filter { $0 != .unknown }.map {
                VectorOption(Optional($0), $0.title)
              },
            icon: "line.3.horizontal.decrease", expands: true
          )
          if filteredFaults.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
              Text(diagnosticText("memory.noMatches")).font(.system(size: 12))
                .foregroundStyle(Palette.muted)
              Button(diagnosticText("memory.resetFilters")) {
                query = ""
                statusFilter = nil
                searching = true
              }.buttonStyle(ControlSurface())
            }.padding(.vertical, 20)
          } else {
            ScrollView {
              LazyVStack(spacing: 7) {
                ForEach(filteredFaults) { fault in
                  DiagnosticFindingRow(
                    fault: fault, evidence: snapshot.evidence(for: fault),
                    selected: selectedFault?.id == fault.id
                  ) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                      selectedFaultID = fault.id
                    }
                  }
                }
              }
            }.frame(maxHeight: 470)
          }
        }
      }
    }
  }
  private var emptyMemory: some View {
    VStack(alignment: .leading, spacing: 12) {
      Image(systemName: snapshot.state == .reported ? "checkmark.circle" : "waveform.path")
        .font(.system(size: 27, weight: .light)).foregroundStyle(
          snapshot.state == .reported ? Palette.accent : Palette.muted
        )
        .accessibilityHidden(true)
      Text(diagnosticText(emptyMemoryKey)).font(.system(size: 17, weight: .medium))
      Text(diagnosticText(emptyMemoryKey + ".detail")).font(.system(size: 12)).foregroundStyle(
        Palette.muted
      ).fixedSize(horizontal: false, vertical: true)
      if !store.status.isConnected {
        Button(diagnosticText("action.connect")) { store.showConnection = true }.buttonStyle(
          ControlSurface())
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 13)
  }
  private var emptyMemoryKey: String {
    switch snapshot.state {
    case .reported: "memory.empty"
    case .partial: "memory.partialEmpty"
    case .reading: "memory.reading"
    case .notRead: "memory.notRead"
    case .unavailable: "memory.unavailable"
    case .historic: "memory.historic"
    }
  }
  @ViewBuilder private var investigation: some View {
    if let fault = selectedFault {
      DiagnosticInvestigation(fault: fault, snapshot: snapshot)
    } else {
      WorkspacePanel {
        VStack(alignment: .leading, spacing: 10) {
          Text(diagnosticText("selection.title")).font(.system(size: 17, weight: .medium))
          Text(diagnosticText("selection.detail")).font(.system(size: 12)).foregroundStyle(
            Palette.muted)
        }.padding(.vertical, 35)
      }
    }
  }
  private var responseCoverage: some View {
    WorkspacePanel {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text(diagnosticText("coverage.title")).font(.system(size: 16, weight: .semibold))
          Spacer()
          if store.isScanning {
            ProgressView().controlSize(.small).accessibilityLabel(diagnosticText("action.reading"))
          }
        }
        if snapshot.controlUnits.isEmpty {
          Text(diagnosticText("coverage.notRead")).font(.system(size: 12)).foregroundStyle(
            Palette.muted)
        } else {
          let units = snapshot.controlUnits
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 265), spacing: 12)], spacing: 12) {
            ForEach(units, id: \.self) { ecu in
              DiagnosticResponseUnit(
                ecu: ecu, responses: snapshot.memoryCoverage.filter { $0.ecu == ecu },
                showingPrevious: !store.status.isConnected || store.isScanning)
            }
          }
        }
      }
    }
  }
  private var readinessCoverage: some View {
    WorkspacePanel {
      VStack(alignment: .leading, spacing: 18) {
        ViewThatFits(in: .horizontal) {
          HStack {
            readinessHeading
            Spacer()
            monitorAction
          }
          VStack(alignment: .leading, spacing: 12) {
            readinessHeading
            monitorAction
          }
        }
        TextField(diagnosticText("filter.readiness"), text: $readinessQuery).textFieldStyle(.roundedBorder)
        if snapshot.readiness.isEmpty {
          Text(diagnosticText("readiness.notRead")).font(.system(size: 12)).foregroundStyle(
            Palette.muted)
        } else {
          ForEach(snapshot.readiness.sorted { $0.ecu < $1.ecu }, id: \.ecu) { evidence in
            DiagnosticReadinessUnit(
              query: readinessQuery, evidence: evidence, showingPrevious: !store.status.isConnected || store.isScanning)
          }
        }
      }
    }
  }
  private var readinessHeading: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(diagnosticText("readiness.title")).font(.system(size: 16, weight: .semibold))
      Text(diagnosticText("readiness.meaning")).font(.system(size: 11)).foregroundStyle(
        Palette.muted)
    }
  }
  private var monitorAction: some View {
    Button(action: store.openMonitorTests) {
      Label(diagnosticText("action.monitorTests"), systemImage: "list.bullet.rectangle")
    }
    .buttonStyle(ControlSurface()).disabled(!canRead || store.monitorLoading)
  }
}

private struct DiagnosticScanSummary: View {
  @Environment(\.locale) private var locale
  let snapshot: DiagnosticDeskSnapshot
  private var positive: Bool { snapshot.state == .reported }
  var body: some View {
    WorkspacePanel {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .top, spacing: 14) {
          Image(
            systemName: snapshot.state == .reading
              ? "arrow.triangle.2.circlepath" : "waveform.path.ecg"
          )
          .font(.system(size: 20, weight: .light)).foregroundStyle(
            positive ? Palette.accent : Palette.muted
          ).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 6) {
            Text(snapshot.state.title).font(.system(size: 17, weight: .medium))
            Text(snapshot.state.detail).font(.system(size: 12)).foregroundStyle(Palette.muted)
          }
          Spacer(minLength: 0)
          WorkspaceTag(text: snapshot.origin.title, color: Palette.muted)
        }
        if let date = snapshot.scannedAt {
          Text(
            diagnosticFormat(
              snapshot.isReading ? "scan.previous" : "scan.retrieved",
              L10n.date(date, timeStyle: .standard))
          )
          .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
        }
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 170), spacing: 20)], alignment: .leading,
          spacing: 16
        ) {
          statistic(
            "summary.findings",
            value: snapshot.respondedCount > 0 && snapshot.isConnected && !snapshot.isReading
              ? L10n.integer(snapshot.reportedFaults.count) : "—")
          statistic(
            snapshot.isReading || !snapshot.isConnected
              ? "summary.previousResponses" : "summary.responses",
            value: snapshot.memoryCoverage.isEmpty
              ? "—"
              : diagnosticFormat(
                "summary.fraction", snapshot.respondedCount, snapshot.memoryCoverage.count))
          statistic(
            "summary.readiness",
            value: snapshot.supportedReadiness.isEmpty
              ? "—"
              : diagnosticFormat(
                "summary.fraction", snapshot.completedMonitorCount,
                snapshot.supportedReadiness.count))
        }
      }
    }
    .environment(\.locale, locale)
  }
  private func statistic(_ key: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(diagnosticText(key)).font(.caption.weight(.semibold))
        .foregroundStyle(Palette.muted)
      Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
    }.accessibilityElement(children: .combine)
  }
}

private struct DiagnosticFindingRow: View {
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let fault: VehicleFault
  let evidence: DiagnosticFindingEvidence
  let selected: Bool
  let action: () -> Void
  @State private var hovered = false
  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text(fault.code).font(.system(size: 16, weight: .medium, design: .monospaced))
            .foregroundStyle(selected ? Palette.accent : Palette.text)
          Spacer()
          Text(DiagnosticFindingStatus(fault.status).title).font(.system(size: 10, weight: .medium))
            .foregroundStyle(Palette.muted)
        }
        Text(fault.localizedTitle).font(.system(size: 12)).foregroundStyle(Palette.text)
          .multilineTextAlignment(.leading).lineLimit(2)
        HStack {
          Text(L10n.format("ECU %@", fault.ecu))
          Spacer()
          Text(evidence.title)
        }.font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
      }
      .padding(13).frame(maxWidth: .infinity, alignment: .leading)
      .background(
        selected ? Palette.selectionWash.opacity(0.055) : Palette.bg.opacity(hovered ? 0.45 : 0.75),
        in: RoundedRectangle(cornerRadius: 8)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8).strokeBorder(
          selected ? Palette.selectionWash.opacity(0.5) : Palette.line.opacity(hovered ? 1 : 0.45)))
    }
    .buttonStyle(.plain)
    .onHover { value in
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { hovered = value }
    }
    .accessibilityLabel(
      diagnosticFormat(
        "finding.accessibility", fault.code, fault.localizedTitle,
        DiagnosticFindingStatus(fault.status).title, fault.ecu, evidence.title)
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
    .environment(\.locale, locale)
  }
}

private struct DiagnosticInvestigation: View {
  @EnvironmentObject private var store: Workbench
  let fault: VehicleFault
  let snapshot: DiagnosticDeskSnapshot
  private var status: DiagnosticFindingStatus { .init(fault.status) }
  private var freezeEvidence: DiagnosticFreezeFrameEvidence {
    .resolve(
      fault: fault, result: store.freezeFrame, isReading: store.freezeFrameLoading,
      error: store.freezeFrameError)
  }
  var body: some View {
    let reference = FaultReference.shared.entry(code: fault.code)
    return VStack(spacing: 16) {
      WorkspacePanel {
        VStack(alignment: .leading, spacing: 19) {
          HStack(alignment: .firstTextBaseline) {
            Text(fault.code).font(.system(size: 29, weight: .medium, design: .monospaced))
              .foregroundStyle(Palette.accent)
            Spacer()
            Button {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(fault.code, forType: .string)
            } label: { Label(diagnosticText("finding.copy"), systemImage: "doc.on.doc") }
              .buttonStyle(.borderless)
            WorkspaceTag(text: snapshot.evidence(for: fault).title, color: Palette.muted)
          }
          Text(reference?.title ?? fault.localizedTitle).font(.system(size: 19, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 130), spacing: 14)], alignment: .leading,
            spacing: 14
          ) {
            metadata("finding.source", value: L10n.format("ECU %@", fault.ecu))
            metadata("finding.memory", value: status.title)
            if let kind = FaultClassification(fault.code) {
              metadata("finding.system", value: diagnosticText("system." + kind.system))
              if let area = kind.area { metadata("finding.area", value: diagnosticText("area." + area)) }
              metadata("finding.definition", value: diagnosticText(kind.generic ? "finding.generic" : "finding.manufacturer"))
            }
            metadata(
              "finding.service",
              value: status.service.map { diagnosticFormat("source.service", $0.rawValue) } ?? "—")
            metadata("finding.origin", value: snapshot.origin.title)
          }
          if let date = snapshot.responseDate(for: fault) {
            Text(diagnosticFormat("scan.lastResponse", L10n.date(date, timeStyle: .standard)))
              .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
          }
          Text(status.meaning).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(
            horizontal: false, vertical: true)
          Rectangle().fill(Palette.line).frame(height: 1)
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Image(systemName: "book.closed").foregroundStyle(Palette.muted).accessibilityHidden(
                true)
              Text(diagnosticText("reference.title")).font(.system(size: 12, weight: .semibold))
              Spacer()
              Text(diagnosticText("reference.offline")).font(.system(size: 9, design: .monospaced))
                .foregroundStyle(Palette.muted)
            }
            Text(
              reference.map {
                $0.explanation.isEmpty ? diagnosticText("reference.unavailable") : $0.explanation
              } ?? diagnosticText("reference.unavailable")
            )
            .font(.system(size: 12)).foregroundStyle(Palette.muted).lineSpacing(3).textSelection(
              .enabled)
            if let reference, !reference.sources.isEmpty {
              ForEach(reference.sources, id: \.absoluteString) { source in
                Link(
                  diagnosticFormat("reference.source", source.host ?? source.absoluteString),
                  destination: source
                )
                .font(.system(size: 10)).foregroundStyle(Palette.accent)
              }
            }
          }
        }
      }
      if !store.hideAI {
        WorkspacePanel {
          VStack(alignment: .leading, spacing: 9) {
            if let saved = store.explanation(for: fault) {
              Text(saved.model + " · " + L10n.date(saved.date, timeStyle: .standard)).font(.caption).foregroundStyle(Palette.muted)
              let explanation = saved.explanation
              Text(explanation.summary).textSelection(.enabled)
              explanationField("finding.severity", [explanation.severity])
              explanationField("finding.drivingAdvice", [explanation.drivingAdvice])
              explanationField("finding.possibleCauses", explanation.possibleCauses)
              explanationField("finding.nextChecks", explanation.nextChecks)
              explanationField("finding.vehicleNotes", [explanation.vehicleNotes].compactMap { $0 })
              explanationField("finding.confidence", [explanation.confidence].compactMap { $0 })
            }
            HStack {
              Button(diagnosticText("finding.explain")) { store.explainFinding(fault) }.buttonStyle(ControlSurface())
              VectorActionMenu(diagnosticText("finding.cli"), items: InstalledFindingProvider.allCases.map { provider in
                VectorMenuAction(provider.title) { store.explainFinding(fault, with: provider) }
              }).fixedSize().disabled(store.installedFindingInProgress != nil)
              if store.installedFindingInProgress != nil { ProgressView().controlSize(.small) }
            }
          }
        }
      }
      DiagnosticFreezeContext(fault: fault, evidence: freezeEvidence)
    }
  }
  @ViewBuilder private func explanationField(_ key: String, _ values: [String]) -> some View {
    if !values.isEmpty {
      VStack(alignment: .leading, spacing: 3) {
        Text(diagnosticText(key)).font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
        Text(values.joined(separator: "\n")).textSelection(.enabled)
      }
    }
  }

  private func metadata(_ key: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(diagnosticText(key)).font(.caption.weight(.semibold))
        .foregroundStyle(Palette.muted)
      Text(value).font(.system(size: 11, weight: .medium))
    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
  }
}

private struct DiagnosticFreezeContext: View {
  @EnvironmentObject private var store: Workbench
  let fault: VehicleFault
  let evidence: DiagnosticFreezeFrameEvidence
  var body: some View {
    WorkspacePanel {
      VStack(alignment: .leading, spacing: 16) {
        ViewThatFits(in: .horizontal) {
          HStack {
            title
            Spacer()
            readAction
          }
          VStack(alignment: .leading, spacing: 12) {
            title
            readAction
          }
        }
        content
      }
    }
  }
  private var title: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(diagnosticText("freeze.title")).font(.system(size: 15, weight: .semibold))
      Text(diagnosticText("freeze.saved")).font(.system(size: 10)).foregroundStyle(Palette.muted)
    }
  }
  private var readAction: some View {
    Button(action: store.readFreezeFrame) {
      Label(diagnosticText("action.readContext"), systemImage: "snowflake")
    }
    .buttonStyle(ControlSurface())
    .disabled(!store.status.isConnected || store.isScanning || store.freezeFrameLoading)
  }
  @ViewBuilder private var content: some View {
    switch evidence {
    case .notRead: message("freeze.notRead", detail: "freeze.notRead.detail")
    case .reading:
      HStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text(diagnosticText("freeze.reading")).font(.system(size: 12)).foregroundStyle(
          Palette.muted)
      }
    case .empty: message("freeze.empty", detail: "freeze.empty.detail")
    case .unavailable: message("freeze.unavailable", detail: "freeze.unavailable.detail")
    case .failed(let error):
      Text(diagnosticText("freeze.failed")).font(.system(size: 13, weight: .medium))
      Text(error).font(.system(size: 12)).foregroundStyle(Palette.amber)
    case .matching(let frame, let retrievedAt):
      HStack {
        WorkspaceTag(text: diagnosticText("freeze.match"))
        Spacer()
        Text(L10n.format("ECU %@", frame.ecu)).font(.system(size: 10, design: .monospaced))
          .foregroundStyle(Palette.muted)
      }
      Text(diagnosticFormat("freeze.retrieved", L10n.date(retrievedAt, timeStyle: .standard)))
        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
      ForEach(frame.fuelSystems) { system in
          Text(diagnosticFormat("fuel.system", system.system) + " · " + system.description())
              .font(.system(size: 12)).foregroundStyle(Palette.muted)
      }
      if frame.readings.isEmpty && frame.fuelSystems.isEmpty {
        message("freeze.triggerOnly", detail: "freeze.triggerOnly.detail")
      } else {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], alignment: .leading,
          spacing: 16
        ) {
          ForEach(prioritized(frame.readings).prefix(6)) { reading in
            VStack(alignment: .leading, spacing: 7) {
              Text(reading.definition.localizedName).font(.system(size: 10)).foregroundStyle(
                Palette.muted)
              Text(measurement(reading)).font(
                .system(size: 16, weight: .medium, design: .monospaced)
              ).monospacedDigit()
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(
              children: .combine)
          }
        }
        Button(diagnosticText("action.allSaved")) { store.showFreezeFrame = true }.buttonStyle(
          ControlSurface())
      }
    case .otherFrames(let frames, let retrievedAt):
      message("freeze.other", detail: "freeze.other.detail")
      ForEach(frames) { frame in
        HStack {
          Text(frame.triggerCode).font(.system(size: 13, weight: .medium, design: .monospaced))
          Spacer()
          Text(L10n.format("ECU %@", frame.ecu)).font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Palette.muted)
          Button(diagnosticText("action.inspectReturned")) { store.showFreezeFrame = true }
            .buttonStyle(ControlSurface())
        }
      }
      Text(diagnosticFormat("freeze.retrieved", L10n.date(retrievedAt, timeStyle: .standard)))
        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
    }
  }
  private func message(_ key: String, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(diagnosticText(key)).font(.system(size: 13, weight: .medium))
      Text(diagnosticText(detail)).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(
        horizontal: false, vertical: true)
    }
  }
  private func prioritized(_ readings: [MetricReading]) -> [MetricReading] {
    let preferred: [UInt8] = [0x0C, 0x0D, 0x05, 0x04, 0x42, 0x11]
    return readings.sorted {
      let left = preferred.firstIndex(of: $0.definition.id) ?? 100 + Int($0.definition.id)
      let right = preferred.firstIndex(of: $1.definition.id) ?? 100 + Int($1.definition.id)
      return left < right
    }
  }
  private func measurement(_ reading: MetricReading) -> String {
    let metric = TelemetryMetric.allCases.first { $0.pid == reading.definition.id }
    let value = metric.map { store.displayNumber(reading.value, for: $0) } ?? reading.value
    let unit = metric.map { store.unit($0) } ?? L10n.text(reading.definition.unit)
    return L10n.number(value, decimals: reading.definition.decimals) + " " + unit
  }
}

private struct DiagnosticResponseUnit: View {
  @Environment(\.locale) private var locale
  let ecu: String
  let responses: [ECUDiagnosticCoverage]
  let showingPrevious: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Text(L10n.format("ECU %@", ecu)).font(
          .system(size: 12, weight: .semibold, design: .monospaced))
        Spacer()
        if showingPrevious {
          Text(diagnosticText("finding.previous")).font(.system(size: 9)).foregroundStyle(
            Palette.muted)
        }
      }
      ForEach([DiagnosticService.stored, .pending, .permanent], id: \.rawValue) { service in
        if let response = responses.first(where: { $0.service == service }) {
          responseRow(response)
        } else {
          HStack {
            Text(service.deskTitle).font(.system(size: 11))
            Text(service.rawValue).font(.system(size: 9, design: .monospaced))
            Spacer()
            Text(diagnosticText("coverage.unrecorded")).font(.system(size: 10))
          }
          .foregroundStyle(Palette.muted)
          .accessibilityElement(children: .combine)
        }
      }
    }
    .padding(15).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
    .environment(\.locale, locale)
  }

  private func responseRow(_ response: ECUDiagnosticCoverage) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(response.service.deskTitle).font(.system(size: 11))
        Text(response.service.rawValue).font(.system(size: 9, design: .monospaced)).foregroundStyle(
          Palette.muted)
        Spacer()
        Text(response.state.deskTitle).font(.system(size: 10, weight: .medium))
          .foregroundStyle(
            response.state == .success && !showingPrevious ? Palette.accent : Palette.muted)
      }
      if response.unsupportedByPIDBitmap {
        Text(diagnosticText("coverage.bitmap")).font(.system(size: 9)).foregroundStyle(
          Palette.muted)
      } else if let code = response.negativeResponseCode {
        Text(
          diagnosticFormat(
            "coverage.negative", response.service.rawValue, String(format: "%02X", code))
        )
        .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
      }
      if response.state != .success, let last = response.lastSuccessAt {
        Text(diagnosticFormat("scan.lastResponse", L10n.date(last, timeStyle: .standard)))
          .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

private struct DiagnosticReadinessUnit: View {
  @Environment(\.locale) private var locale
  var query = ""
  let evidence: ECUReadinessStatus
  let showingPrevious: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(L10n.format("ECU %@", evidence.ecu)).font(
          .system(size: 12, weight: .semibold, design: .monospaced))
        Spacer()
        WorkspaceTag(
          text: showingPrevious ? diagnosticText("finding.previous") : evidence.state.deskTitle,
          color: evidence.state == .success && !showingPrevious ? Palette.accent : Palette.muted)
      }
      if evidence.state == .success && !showingPrevious {
        HStack(spacing: 18) {
          Text(
            diagnosticFormat(
              "readiness.completed", evidence.monitors.filter(\.complete).count,
              evidence.monitors.count))
          if let mil = evidence.milOn {
            Text(diagnosticText(mil ? "readiness.milOn" : "readiness.milOff"))
          }
          if let count = evidence.reportedDTCCount {
            Text(diagnosticFormat("readiness.dtcCount", count))
          }
        }.font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 225), spacing: 20)], alignment: .leading,
          spacing: 14
        ) {
          ForEach(evidence.monitors.filter { query.isEmpty || L10n.text($0.name).localizedStandardContains(query) || evidence.ecu.localizedStandardContains(query) }) { monitor in
            HStack(spacing: 10) {
              Image(systemName: monitor.complete ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(monitor.complete ? Palette.accent : Palette.amber)
                .accessibilityHidden(true)
              Text(L10n.text(monitor.name)).font(.system(size: 12))
              Spacer(minLength: 4)
              Text(diagnosticText(monitor.complete ? "readiness.complete" : "readiness.incomplete"))
                .font(.system(size: 9, weight: .medium)).foregroundStyle(
                  monitor.complete ? Palette.accent : Palette.amber)
            }.accessibilityElement(children: .combine)
          }
        }
        if !evidence.unsupportedMonitors.isEmpty {
          DisclosureGroup(
            diagnosticFormat("readiness.unsupportedCount", evidence.unsupportedMonitors.count)
          ) {
            Text(evidence.unsupportedMonitors.map { L10n.text($0) }.joined(separator: " · "))
              .font(.system(size: 11)).foregroundStyle(Palette.muted).padding(.top, 8)
          }.font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
      } else {
        Text(
          diagnosticText(
            showingPrevious
              ? "readiness.previous"
              : (evidence.state == .unsupported ? "readiness.unsupported" : "readiness.noResponse"))
        )
        .font(.system(size: 12)).foregroundStyle(Palette.muted)
        if let last = evidence.lastSuccessAt {
          Text(diagnosticFormat("scan.lastResponse", L10n.date(last, timeStyle: .standard)))
            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
        }
      }
    }
    .padding(16).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
    .environment(\.locale, locale)
  }
}
