import Foundation
import JTKit
import Testing
@testable import Checkpoint

/// Jordy's design calls for 2.13.0 (2026-12-12): a stable Device menu that
/// dims what doesn't apply, the window's subtitle, "MDM Commands" everywhere.
@MainActor
struct DesignCallTests {

    @Test("The Device menu lists every inspector action once, in a fixed order")
    func catalogIsStable() {
        let ids = DeviceMenuCatalog.allIDs
        #expect(Set(ids).count == ids.count, "no item twice")
        // every command Checkpoint sends, in the inspectors' order, then Check Again
        #expect(DeviceMenuCatalog.commands.map(\.id) == MDMCommand.allInDisplayOrder.map(\.rawValue) + ["checkAgain"])
        for id in ["apply", "unassign", "scheduleMigration", "updateDeadline", "cancelMigration", "release",
                   "applySite", "applyLocation", "applyComputerPrestage", "applyMobilePrestage", "applyAssetTag",
                   "showFileVaultKey", "showRecoveryLock", "showLockPIN", "localAdmins",
                   "removeRecord", "removeStaleRecords", "otherRecords"] {
            #expect(ids.contains(id), "\(id) is in the menu")
        }
        // the removals come after the changes and secrets
        #expect(ids.firstIndex(of: "removeRecord")! > ids.firstIndex(of: "showLockPIN")!)
    }

    @Test("A slot the inspector doesn't offer keeps its catalog title, dimmed")
    func missingSlotIsDimmed() {
        var actions = DeviceActions()
        actions.add(DeviceMenuItem(id: "lockComputer", title: "Lock Computer…", isDestructive: true, action: {}))
        let lock = actions.item(for: DeviceMenuCatalog.commands.first { $0.id == "lockComputer" }!)
        #expect(lock.title == "Lock Computer…")
        #expect(lock.action != nil)
        let wipe = actions.item(for: DeviceMenuCatalog.commands.first { $0.id == "wipeMobile" }!)
        #expect(wipe.title == MDMCommand.wipeMobile.title)
        #expect(wipe.action == nil)
        #expect(wipe.isDestructive)
        // nothing selected: every item is there, every one dimmed
        let empty = DeviceActions()
        #expect(DeviceMenuCatalog.commands.allSatisfy { empty.item(for: $0).action == nil })
    }

    @Test("Dimmed while busy: the same items and titles, no action, submenus too")
    func dimmedKeepsItems() {
        var actions = DeviceActions()
        actions.add(DeviceMenuItem(id: "apply", title: "Apply MDM Assignment", action: {}))
        actions.localAdmins = [DeviceMenuItem(id: "a", title: "admin", action: {})]
        actions.otherRecords = [DeviceMenuItem(id: "r", title: "Delete Record on Lab", isDestructive: true, action: {})]
        let dimmed = actions.dimmed
        #expect(dimmed.items.keys.sorted() == actions.items.keys.sorted())
        #expect(dimmed.items["apply"]?.title == "Apply MDM Assignment")
        #expect(dimmed.items.values.allSatisfy { $0.action == nil })
        #expect(dimmed.localAdmins.map(\.title) == ["admin"] && dimmed.localAdmins.allSatisfy { $0.action == nil })
        #expect(dimmed.otherRecords.allSatisfy { $0.action == nil })
    }

    @Test("The window's subtitle names the organization and the connection in use")
    func subtitleSingle() {
        let model = LookupModel(settings: Fixture().settings())
        model.abmScope = .organization(SavedData.businessID)
        model.mdmScope = .connection(SavedData.proClientID)
        let org = model.abmOrgs.first { $0.id == SavedData.businessID }!.displayName
        let connection = model.mdmConnections.first { $0.id == SavedData.proClientID }!.displayName
        #expect(model.windowSubtitle == "\(org) · \(connection)")
    }

    @Test("The subtitle says All Organizations and All Connections when those are chosen")
    func subtitleAll() {
        let model = LookupModel(settings: Fixture().settings())
        model.abmScope = .allOrganizations
        model.mdmScope = .allConnections
        #expect(model.windowSubtitle == "All Organizations · All Connections")
    }

    @Test("No subtitle without connections; one side alone when only it is set up")
    func subtitleEmpty() {
        #expect(LookupModel(settings: Fixture(apple: nil, mdm: nil).settings()).windowSubtitle.isEmpty)
        let appleOnly = LookupModel(settings: Fixture(mdm: nil).settings())
        appleOnly.abmScope = .organization(SavedData.businessID)
        #expect(appleOnly.windowSubtitle == appleOnly.abmOrgs.first { $0.id == SavedData.businessID }!.displayName)
    }

    @Test("The confirmation sheet's form has a maximum height")
    func sheetCap() {
        #expect(CommandConfirmationSheet.maximumFormHeight > 0)
        #expect(CommandConfirmationSheet.maximumFormHeight <= 480, "fits a 13-inch screen with title and buttons")
    }
}
