import SwiftUI

/// Short, mutually exclusive choices share a track; a constrained panel gets the same options in a dropdown.
struct VectorSegments<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [VectorOption<Value>]
    init(_ label: String, selection: Binding<Value>, options: [VectorOption<Value>]) {
        self.label = label
        _selection = selection
        self.options = options
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Picker(label, selection: $selection) {
                ForEach(options) { option in
                    Group {
                        if let icon = option.icon {
                            Label(option.title, systemImage: icon)
                        } else {
                            Text(verbatim: option.title)
                        }
                    }
                    .tag(option.value)
                    .help(option.detail ?? option.title)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel(label)
            .fixedSize(horizontal: true, vertical: false)

            VectorSelect(label, selection: $selection, options: options)
        }
    }
}
