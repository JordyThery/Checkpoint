import SwiftUI

/// What the main window can do now, for the menu bar: each action is nil
/// while it can't run, which dims its menu item.
struct LookupActions {
    var importFile: (() -> Void)?
    var lookUp: (() -> Void)?
    var lookUpGroup: (() -> Void)?
    var lookUpOrder: (() -> Void)?
    /// Reads again only the rows that couldn't be read.
    var lookUpFailedAgain: (() -> Void)?
    /// Demo mode only.
    var sampleSerials: (() -> Void)?
    var clear: (() -> Void)?
}

/// The main window's inspector, for View › Show/Hide Inspector.
struct InspectorToggle {
    var isShown: Bool
    /// Whether a visible device is selected (the Device menu's hint).
    var hasSelection: Bool
    var toggle: () -> Void
}

extension FocusedValues {
    @Entry var inspectorToggle: InspectorToggle?
    /// Focuses the toolbar search; nil while the list is empty.
    @Entry var findDevice: (() -> Void)?
    @Entry var lookupActions: LookupActions?
    /// Ends the retry waits; nil while nothing waits.
    @Entry var stopWaiting: (() -> Void)?
}

/// The main window's actions in the menu bar: File › Import Serial Numbers…,
/// and a Lookup menu with Look Up, Look Up Group…, Look Up Order… and Clear List.
struct LookupCommands: Commands {
    @FocusedValue(\.lookupActions) private var actions
    @FocusedValue(\.stopWaiting) private var stopWaiting

    var body: some Commands {
        // One main window, so File › New Window gives way to Import.
        CommandGroup(replacing: .newItem) {
            Button("Import Serial Numbers…") { actions?.importFile?() }
                .keyboardShortcut("o")
                .disabled(actions?.importFile == nil)
        }
        CommandMenu("Lookup") {
            Button("Look Up") { actions?.lookUp?() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(actions?.lookUp == nil)
            // No shortcut: ⇧⌘G is Find Previous.
            Button("Look Up Group…") { actions?.lookUpGroup?() }
                .disabled(actions?.lookUpGroup == nil)
            Button("Look Up Order…") { actions?.lookUpOrder?() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(actions?.lookUpOrder == nil)
            Button("Look Up Failed Again") { actions?.lookUpFailedAgain?() }
                .disabled(actions?.lookUpFailedAgain == nil)
            // Demo Mode only; dimmed otherwise, so the menu keeps its items.
            Button("Fill In Sample Serials") { actions?.sampleSerials?() }
                .disabled(actions?.sampleSerials == nil)
            // ⌥⌘., not ⌘.: ⌘. is the system's Cancel key for alerts and sheets.
            Button("Stop Waiting") { stopWaiting?() }
                .keyboardShortcut(".", modifiers: [.command, .option])
                .disabled(stopWaiting == nil)
            Divider()
            Button("Clear List") { actions?.clear?() }
                .keyboardShortcut("k")
                .disabled(actions?.clear == nil)
        }
    }
}

// MARK: - Device menu

/// One of the inspector's actions in the Device menu: its title as the
/// inspector's button reads, and what the button does (the same
/// confirmation). Nil: dimmed.
struct DeviceMenuItem: Identifiable {
    let id: String
    let title: String
    var isDestructive = false
    let action: (() -> Void)?
}

/// The selected device's (or devices') actions, published by the inspector.
struct DeviceActions {
    var apple: [DeviceMenuItem] = []
    var commands: [DeviceMenuItem] = []
    /// The sections' headings, as the inspector names them ("Apple Business",
    /// "Device Commands"), so menu and inspector say the same.
    var appleTitle = "Apple"
    var commandsTitle = "MDM Commands"

    /// The same items, all dimmed: while an action runs, or while a lookup
    /// or a refresh is still changing the rows they act on.
    var dimmed: DeviceActions {
        func off(_ items: [DeviceMenuItem]) -> [DeviceMenuItem] {
            items.map { DeviceMenuItem(id: $0.id, title: $0.title, isDestructive: $0.isDestructive, action: nil) }
        }
        return DeviceActions(apple: off(apple), commands: off(commands), appleTitle: appleTitle, commandsTitle: commandsTitle)
    }
}

/// Open the selected records in their product's web interface.
struct OpenRecords {
    /// "Open in Jamf Pro", or "Open Records" when the products differ.
    let title: String
    let action: (() -> Void)?
}

extension FocusedValues {
    @Entry var deviceActions: DeviceActions?
    @Entry var openRecords: OpenRecords?
}

/// The Device menu: Open in…, then the inspector's Apple actions and MDM
/// commands, each through the inspector's own confirmation.
struct DeviceCommands: Commands {
    @FocusedValue(\.deviceActions) private var actions
    @FocusedValue(\.openRecords) private var open
    @FocusedValue(\.inspectorToggle) private var inspector

    var body: some Commands {
        CommandMenu("Device") {
            Button(open?.title ?? "Open Record") { open?.action?() }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(open?.action == nil)
            Divider()
            if let actions, !actions.apple.isEmpty || !actions.commands.isEmpty {
                if !actions.apple.isEmpty {
                    Section(actions.appleTitle) { items(actions.apple) }
                }
                if !actions.commands.isEmpty {
                    Section(actions.commandsTitle) { items(actions.commands) }
                }
            } else if let inspector, inspector.hasSelection, !inspector.isShown {
                // the actions come from the inspector, which is hidden
                Button("Show Inspector to See the Actions") { inspector.toggle() }
            } else {
                Button("Select a Device to See Its Actions") {}
                    .disabled(true)
            }
        }
    }

    @ViewBuilder
    private func items(_ list: [DeviceMenuItem]) -> some View {
        ForEach(list) { item in
            Button(item.title, role: item.isDestructive ? .destructive : nil) { item.action?() }
                .disabled(item.action == nil)
        }
    }
}

/// View › Show/Hide Inspector (⌥⌘I), and Edit › Find Device (⌘F): the
/// system's Find submenu, which also shows ⌘F, has nothing to search in the
/// table, so this item comes first in the Edit menu and takes the key.
struct WindowCommands: Commands {
    @FocusedValue(\.inspectorToggle) private var inspector
    @FocusedValue(\.findDevice) private var findDevice

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(inspector?.isShown == false ? "Show Inspector" : "Hide Inspector") { inspector?.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(inspector == nil)
        }
        CommandGroup(before: .textEditing) {
            Button("Find Device") { findDevice?() }
                .keyboardShortcut("f")
                .disabled(findDevice == nil)
        }
    }
}
