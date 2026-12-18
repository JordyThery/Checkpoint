import JTKit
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

/// Every action the Device menu lists, in its fixed order (decided by Jordy,
/// 2026-12-12): the menu keeps the same items whatever is selected, and dims
/// the ones that don't apply. The inspectors fill in the titles (product
/// names, counts) and actions of those they offer (`DeviceActions`).
enum DeviceMenuCatalog {
    struct Slot: Identifiable, Hashable {
        let id: String
        let title: String
        var isDestructive = false
    }

    /// Apple's actions, as the inspector's Apple section.
    static let apple: [Slot] = [
        Slot(id: "apply", title: "Apply MDM Assignment"),
        Slot(id: "unassign", title: "Unassign from Device Management Service"),
        Slot(id: "scheduleMigration", title: "Assign with Migration Deadline"),
        Slot(id: "updateDeadline", title: "Update Deadline"),
        Slot(id: "cancelMigration", title: "Cancel Migration", isDestructive: true),
        Slot(id: "release", title: "Release from Organization", isDestructive: true),
    ]

    /// The record's changes and secrets, as the inspector's MDM section.
    static let record: [Slot] = [
        Slot(id: "applySite", title: "Apply Site"),
        Slot(id: "applyLocation", title: "Apply Location"),
        Slot(id: "applyComputerPrestage", title: "Apply Computer PreStage"),
        Slot(id: "applyMobilePrestage", title: "Apply Mobile Device PreStage"),
        Slot(id: "applyAssetTag", title: "Apply Asset Tag"),
        Slot(id: "showFileVaultKey", title: "Show FileVault Recovery Key"),
        Slot(id: "showRecoveryLock", title: "Show Recovery Lock Password"),
        Slot(id: "showLockPIN", title: "Show Device Lock PIN"),
    ]

    /// After the local administrator submenu: the removals, last.
    static let removal: [Slot] = [
        Slot(id: "removeRecord", title: "Remove Record", isDestructive: true),
        Slot(id: "removeStaleRecords", title: "Remove Stale Records", isDestructive: true),
    ]

    /// "View Local Administrator Password" and "Remove Other Records": one
    /// item per account or record, so submenus.
    static let localAdminsTitle = "View Local Administrator Password"
    static let otherRecordsTitle = "Remove Record on Another Connection"

    /// Every command Checkpoint sends, in the inspectors' order, then Check
    /// Again for the last command sent through Apple Business.
    static let commands: [Slot] = MDMCommand.allInDisplayOrder.map {
        Slot(id: $0.rawValue, title: $0.title, isDestructive: $0.isDestructive)
    } + [Slot(id: "checkAgain", title: "Check Last Command Again")]

    /// Every item's ID, in menu order (tests).
    static var allIDs: [String] {
        apple.map(\.id) + record.map(\.id) + ["localAdmins"] + removal.map(\.id) + ["otherRecords"] + commands.map(\.id)
    }
}

/// The selected device's (or devices') actions, published by the inspector.
struct DeviceActions {
    /// The actions the inspector offers now, by `DeviceMenuCatalog` ID.
    /// Missing, or with a nil action: dimmed.
    var items: [String: DeviceMenuItem] = [:]
    /// One per managed local administrator account (single device).
    var localAdmins: [DeviceMenuItem] = []
    /// One per record on another connection (single device).
    var otherRecords: [DeviceMenuItem] = []
    /// The sections' headings, as the inspector names them ("Apple
    /// Business", "Jamf Pro"), so menu and inspector say the same.
    var appleTitle = "Apple"
    var recordTitle = "MDM"
    let commandsTitle = "MDM Commands"

    mutating func add(_ item: DeviceMenuItem) { items[item.id] = item }

    /// What the menu shows for a slot: the inspector's title and action, or
    /// the catalog's title, dimmed.
    func item(for slot: DeviceMenuCatalog.Slot) -> DeviceMenuItem {
        items[slot.id] ?? DeviceMenuItem(id: slot.id, title: slot.title, isDestructive: slot.isDestructive, action: nil)
    }

    /// The same items, all dimmed: while an action runs, or while a lookup
    /// or a refresh is still changing the rows they act on.
    var dimmed: DeviceActions {
        func off(_ item: DeviceMenuItem) -> DeviceMenuItem {
            DeviceMenuItem(id: item.id, title: item.title, isDestructive: item.isDestructive, action: nil)
        }
        var copy = self
        copy.items = items.mapValues(off)
        copy.localAdmins = localAdmins.map(off)
        copy.otherRecords = otherRecords.map(off)
        return copy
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

/// The Device menu: Open in…, then every inspector action in a fixed order
/// (`DeviceMenuCatalog`), each through the inspector's own confirmation, and
/// dimmed when it doesn't apply to the selection, while nothing is selected,
/// or while an action or a lookup runs. The actions and their confirmations
/// live in the inspector, so with the inspector hidden they are all dimmed and
/// the first item shows it.
struct DeviceCommands: Commands {
    @FocusedValue(\.deviceActions) private var actions
    @FocusedValue(\.openRecords) private var open
    @FocusedValue(\.inspectorToggle) private var inspector

    var body: some Commands {
        CommandMenu("Device") {
            Button(open?.title ?? "Open Record") { open?.action?() }
                .keyboardShortcut("o", modifiers: [.command, .option])
                .disabled(open?.action == nil)
            if let inspector, inspector.hasSelection, !inspector.isShown {
                // the actions come from the inspector, which is hidden
                Button("Show Inspector to Use These Actions") { inspector.toggle() }
            }
            let shown = actions ?? DeviceActions()
            Section(shown.appleTitle) { items(DeviceMenuCatalog.apple, in: shown) }
            Section(shown.recordTitle) {
                items(DeviceMenuCatalog.record, in: shown)
                // a submenu stays available even when nothing in it is
                // (menus.md › Submenus): a dimmed line says why
                Menu(DeviceMenuCatalog.localAdminsTitle) {
                    submenu(shown.localAdmins, empty: "No Managed Local Administrator Accounts")
                }
                items(DeviceMenuCatalog.removal, in: shown)
                Menu(DeviceMenuCatalog.otherRecordsTitle) {
                    submenu(shown.otherRecords, empty: "No Records on Other Connections")
                }
            }
            Section(shown.commandsTitle) { items(DeviceMenuCatalog.commands, in: shown) }
        }
    }

    @ViewBuilder
    private func items(_ slots: [DeviceMenuCatalog.Slot], in actions: DeviceActions) -> some View {
        ForEach(slots) { slot in
            let item = actions.item(for: slot)
            Button(item.title, role: item.isDestructive ? .destructive : nil) { item.action?() }
                .disabled(item.action == nil)
        }
    }

    @ViewBuilder
    private func submenu(_ list: [DeviceMenuItem], empty: String) -> some View {
        if list.isEmpty {
            Button(empty) {}
                .disabled(true)
        }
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
