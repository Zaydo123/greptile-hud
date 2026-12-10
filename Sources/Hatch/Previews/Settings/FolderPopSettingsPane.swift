import AppKit
import SwiftUI

/// Settings › Folder Pop.
struct FolderPopSettingsPane: View {
    @ObservedObject private var store = PreviewStores.folderPop

    var body: some View {
        SettingsPage(title: "Folder Pop") {
            SettingsGroup(title: "Folder Pop",
                          footer: "Hover a folder or stack in the Dock to browse it without opening Finder. Drag files out of the panel to copy or move them.") {
                ToggleRow(title: "Show folder contents when hovering Dock folders", isOn: $store.value.enabled)
                ToggleRow(title: "Open sub-folders inside the panel", help: "Otherwise they open in Finder.",
                          isOn: $store.value.navigateIntoFolders)
                ToggleRow(title: "Close the panel after opening a file", isOn: $store.value.closeAfterOpening)
            }

            SettingsGroup(title: "Default view",
                          footer: "These apply to folders you haven't customised. Change sorting, hidden files or the view from the panel's toolbar.") {
                PickerRow(title: "View as", selection: $store.value.defaults.viewMode, options: FolderPopViewMode.allCases) { Text($0.displayName) }
                PickerRow(title: "Sort by", selection: $store.value.defaults.sort, options: FolderPopSort.allCases, segmented: false) {
                    Text($0.displayName)
                }
                PickerRow(title: "Order", selection: orderBinding, options: FolderPopOrder.allCases) { Text($0.displayName) }
                ToggleRow(title: "Show hidden files", isOn: $store.value.defaults.showHidden)
                ToggleRow(title: "Keep folders on top", isOn: $store.value.foldersFirst)
            }

            SettingsGroup(title: "Per-folder options") {
                ToggleRow(title: "Remember view options for each folder separately", isOn: $store.value.rememberPerFolder)
                HStack {
                    Text(store.value.perFolder.isEmpty ? "No folders customised yet."
                         : "\(store.value.perFolder.count) folder\(store.value.perFolder.count == 1 ? "" : "s") customised.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Forget All") { store.value.perFolder = [:] }
                        .disabled(store.value.perFolder.isEmpty)
                }
            }

            SettingsGroup(title: "Size") {
                SliderRow(title: "Panel width", value: $store.value.width, range: 300...560, step: 10, unit: "px")
                SliderRow(title: "Maximum height", value: $store.value.maxHeight, range: 300...900, step: 10, unit: "px")
                SliderRow(title: "Items before “Show More”", value: pageBinding, range: 50...1000, step: 50)
            }
        }
    }

    private var orderBinding: Binding<FolderPopOrder> {
        Binding(get: { store.value.defaults.ascending ? .ascending : .descending },
                set: { store.value.defaults.ascending = $0 == .ascending })
    }

    private var pageBinding: Binding<Double> {
        Binding(get: { Double(store.value.pageSize) }, set: { store.value.pageSize = Int($0.rounded()) })
    }
}

private enum FolderPopOrder: String, CaseIterable, Identifiable {
    case ascending, descending
    var id: String { rawValue }
    var displayName: String { self == .ascending ? "Ascending" : "Descending" }
}
