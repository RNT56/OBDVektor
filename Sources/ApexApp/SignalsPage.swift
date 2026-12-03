import SwiftUI
import ApexCore

struct SignalsPage: View {
    @EnvironmentObject private var store: Workbench

    var body: some View {
        SignalExplorerWorkbench(selection: store.traceSelection)
    }
}
