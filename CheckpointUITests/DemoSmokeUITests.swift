import XCTest
import JTKitUITestSupport

/// The release check's UI smoke tests, in demo mode:
/// JTKit's Contoso organizations and connections, the same answers every run,
/// no tenant, nothing saved. Run one at a time by `Scripts/release-check.sh`;
/// minutes, not hours.
final class DemoSmokeUITests: JTKitUITestCase {
    override var appName: String { "Checkpoint" }

    override func launchApp() {
        launchInDemo()
    }

    override func didLaunch() {
        XCTAssertTrue(window(titled: "Checkpoint").waitForExistence(timeout: 20), "The main window did not open")
    }

    /// "x of y devices" in the status bar.
    private var deviceCount: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "value MATCHES '[0-9]+ of [0-9]+ devices?' OR label MATCHES '[0-9]+ of [0-9]+ devices?'")).firstMatch
    }

    private func countText() -> String {
        (deviceCount.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? deviceCount.label
    }

    /// Every demo serial, looked up after the bulk-read consent (42 is more
    /// than the 15 that read the organization whole).
    private func lookUpSampleSerials(allConnections: Bool) {
        if allConnections {
            // The Connection menu holds the same items as the toolbar pickers.
            tap(app.menuBars.menuBarItems["Connection"], timeout: 10)
            // "All Connections (Demo)" in demo mode.
            tap(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'All Connections'")).firstMatch)
        }
        tap(app.buttons["Sample Serials"], timeout: 20)
        tap(app.buttons["Look Up"].firstMatch)
        tap(dialogButton("Look Up"), timeout: 10)
        XCTAssertTrue(deviceCount.waitForExistence(timeout: 60), "The lookup showed no devices")
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["Clear"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 90), .completed, "The lookup didn't finish")
    }

    func test1Launch() {
        XCTAssertTrue(app.buttons["Sample Serials"].waitForExistence(timeout: 20), "Demo mode's Sample Serials is missing")
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Serial numbers'")).firstMatch.exists,
                      "The serial number field is missing")
    }

    func test2About() {
        checkAbout()
    }

    /// Opens Settings from the Checkpoint menu: JTKit's checks then find it
    /// open. Pressing ⌘, on the whole app makes XCTest look up the app's
    /// display, which crashes the runner when macOS's display setup changed
    /// since login (seen after the lid was closed and opened).
    private func openSettingsFromMenu() {
        tap(app.menuBars.menuBarItems[appName], timeout: 10)
        tap(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Settings'")).firstMatch)
        XCTAssertTrue(settingsWindow.waitForExistence(timeout: 10), "Settings didn’t open")
    }

    func test3SettingsTabs() {
        openSettingsFromMenu()
        checkSettingsTabs(["General", "Connections", "Updates"])
    }

    func test4ConnectionsEditor() {
        openSettingsFromMenu()
        // Made-up values: the connection lives only in this run's in-memory list.
        checkConnectionsEditor(service: "Jamf Pro") { settings in
            let server = settings.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'https://yourorg'")).firstMatch
            if server.waitForExistence(timeout: 5) { self.type("https://jtktest.example.com", into: server) }
            let client = settings.textFields["Client ID"].firstMatch
            if client.exists { self.type("jtktest-client", into: client) }
            let secret = settings.secureTextFields.firstMatch
            if secret.exists { self.type("jtktest-secret", into: secret) }
        }
    }

    /// Sample Serials across every connection: Apple, Jamf and Intune columns
    /// filled, findings shown, and the device last seen 131 days ago found by
    /// the "More than 90 days ago" filter.
    func test5MainTask() {
        lookUpSampleSerials(allConnections: true)
        let total = String(countText().split(separator: " ").first ?? "")
        XCTAssertEqual(countText(), "\(total) of \(total) devices", "Not every device is shown")
        // The column groups: Apple, the finding (All Connections only) and the MDM side.
        for header in ["Serial Number", "Finding", "Apple Business", "Device Management Service", "Connection", "Device Name"] {
            XCTAssertTrue(any(header).waitForExistence(timeout: 10), "No \(header) column")
        }
        // Records from Jamf Pro and Intune, side by side.
        XCTAssertTrue(anyContaining("Jamf Pro").waitForExistence(timeout: 10), "No Jamf Pro record")
        XCTAssertTrue(anyContaining("Intune").waitForExistence(timeout: 10), "No Intune record")

        // The 131-day gap: the stale device under "More than 90 days ago".
        tap(app.menuButtons.matching(NSPredicate(format: "title BEGINSWITH 'Filter' OR label BEGINSWITH 'Filter'")).firstMatch, timeout: 10)
        // The Last Contact submenu (Date Added and the others have the same presets).
        let lastContact = app.menuItems["Last Contact"].firstMatch
        XCTAssertTrue(lastContact.waitForExistence(timeout: 10), "The filter has no Last Contact choice")
        lastContact.hover()
        let stale = lastContact.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'More than 90 days ago ('")).firstMatch
        XCTAssertTrue(stale.waitForExistence(timeout: 10), "The filter offers no device last seen more than 90 days ago")
        let title = stale.title.isEmpty ? stale.label : stale.title
        XCTAssertFalse(title.hasSuffix("(0)"), "No device last seen more than 90 days ago")
        let count = String(title.split(separator: "(").last?.dropLast() ?? "")
        tap(stale)
        let filtered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@ OR label BEGINSWITH %@",
                                                                        "\(count) of", "\(count) of"), object: deviceCount)
        XCTAssertEqual(XCTWaiter.wait(for: [filtered], timeout: 10), .completed,
                       "The filter's count (\(title)) doesn't match the list (\(countText()))")
    }

    func test6ActivityLog() {
        lookUpSampleSerials(allConnections: false)
        // The demo Apple servers answer inside the app under Apple's own
        // hosts (JTKit's demo network), as Intune's do under Microsoft's. The
        // lookup ends with Apple's built-in device list, so the newest row can
        // be an Apple request.
        checkActivityLog(alsoAllowedHosts: ["account.apple.com", "api-business.apple.com", "api-school.apple.com"])
    }

    func test7DemoTitles() {
        tap(app.menuBars.menuBarItems[appName])
        tap(app.menuItems["About \(appName)"])
        XCTAssertTrue(window(titled: "About \(appName)").waitForExistence(timeout: 10))
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(window(titled: "Activity Log").waitForExistence(timeout: 10))
        openSettings()
        checkDemoTitles()
    }

    // MARK: More of the main features, in demo mode (2.10)

    /// Demo devices, from JTKit's `DemoWorld`: Macs 1 and 2 on Contoso Jamf
    /// Pro, an iPad on Contoso Academy Jamf School.
    private let mac1 = "ZZDEMOM01QW", mac2 = "ZZDEMOM02RX", academyIPad = "ZZDEMOD31QW"

    private var serialField: XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Serial numbers'")).firstMatch
    }

    private var fieldText: String { serialField.value as? String ?? "" }

    /// Waits until a lookup has finished (Clear is enabled again).
    private func waitForLookup() {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["Clear"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 90), .completed, "The lookup didn't finish")
    }

    /// A few serials, under the bulk threshold: no consent asked.
    private func lookUp(_ serials: [String]) {
        type(serials.joined(separator: " "), into: serialField)
        tap(app.buttons["Look Up"].firstMatch)
        XCTAssertTrue(deviceCount.waitForExistence(timeout: 60), "The lookup showed no devices")
        waitForLookup()
    }

    private func select(_ serial: String) {
        tap(app.staticTexts[serial].firstMatch, timeout: 30)
    }

    private func menu(_ menu: String, _ item: String) {
        tap(app.menuBars.menuBarItems[menu], timeout: 10)
        tap(app.menuItems[item].firstMatch)
    }

    /// The Lookup menu holds the window's actions; the status bar marks Demo Mode.
    func test8MenusAndStatusBar() {
        XCTAssertTrue(anyContaining("Demo Mode").waitForExistence(timeout: 10), "The status bar doesn't show Demo Mode")
        tap(app.menuBars.menuBarItems["Lookup"], timeout: 10)
        for item in ["Look Up", "Look Up Group…", "Look Up Order…", "Fill In Sample Serials", "Stop Waiting", "Clear List"] {
            XCTAssertTrue(app.menuItems[item].firstMatch.exists, "The Lookup menu has no \(item)")
        }
        app.typeKey(.escape, modifierFlags: [])
        menu("Lookup", "Fill In Sample Serials")
        XCTAssertTrue(fieldText.contains(mac1), "Fill In Sample Serials didn't fill the field")
        menu("Lookup", "Clear List")
        XCTAssertFalse(fieldText.contains(mac1), "Clear List didn't empty the field")
        tap(app.menuBars.menuBarItems["File"], timeout: 10)
        XCTAssertTrue(app.menuItems["Import Serial Numbers…"].firstMatch.exists, "File has no Import Serial Numbers…")
        XCTAssertFalse(app.menuItems["New Window"].firstMatch.exists, "One main window: File has no New Window")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// One device: the inspector's Apple and Jamf Pro sections.
    func test9Inspector() {
        lookUp([mac1])
        select(mac1)
        for label in ["Activation Lock", "History", "Identifiers", "MDM Commands", "Show FileVault Recovery Key"] {
            XCTAssertTrue(any(label).waitForExistence(timeout: 20), "The inspector has no \(label)")
        }
    }

    /// Blank Push through the real confirmation; the outcome in the status bar.
    func test10BlankPush() {
        lookUp([mac1])
        select(mac1)
        tap(app.buttons["Send Blank Push"].firstMatch, timeout: 20)
        tap(dialogButton("Send Blank Push"), timeout: 10)
        XCTAssertTrue(anyContaining("sent to \(mac1)").waitForExistence(timeout: 30), "The status bar doesn't say the command was sent")
        // the inspector that sent it says so too
        let said = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@",
                                                        "sent to \(mac1)", "sent to \(mac1)"))
        XCTAssertGreaterThanOrEqual(said.count, 2, "The inspector doesn't show the outcome")
    }

    /// A recovery secret opens in its sheet and closes with Done.
    func test11RecoveryKey() {
        lookUp([mac1])
        select(mac1)
        tap(app.buttons["Show FileVault Recovery Key"].firstMatch, timeout: 20)
        XCTAssertTrue(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 20), "The key's sheet didn't open")
        tap(app.buttons["Done"].firstMatch)
        XCTAssertFalse(app.buttons["Copy"].firstMatch.waitForExistence(timeout: 3), "The key's sheet didn't close")
    }

    /// Delete Record on two devices asks for their number to be typed; Cancel sends nothing.
    func test12TypedConfirmation() {
        lookUp([mac1, mac2])
        select(mac1)
        XCUIElement.perform(withKeyModifiers: .command) { app.staticTexts[mac2].firstMatch.click() }
        let delete = app.buttons.matching(NSPredicate(format: "title BEGINSWITH 'Delete Record' OR label BEGINSWITH 'Delete Record'")).firstMatch
        tap(delete, timeout: 20)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "No confirmation sheet for two records")
        XCTAssertTrue(sheet.textFields.firstMatch.waitForExistence(timeout: 10), "The sheet doesn’t ask for the number")
        tap(sheet.buttons["Cancel"].firstMatch)
        XCTAssertTrue(app.staticTexts[mac2].firstMatch.exists, "A record went after Cancel")
    }

    /// All Organizations: a device of each organization, with the Organization column.
    func test13AllOrganizations() {
        tap(app.menuBars.menuBarItems["Connection"], timeout: 10)
        tap(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'All Organizations'")).firstMatch)
        lookUp([mac1, academyIPad])
        XCTAssertTrue(any("Organization").waitForExistence(timeout: 10), "No Organization column")
        XCTAssertTrue(anyContaining("Contoso Academy").waitForExistence(timeout: 10), "The Apple School Manager device isn't found")
    }

    /// Look Up Order…: the organization is read after consent, an order fills the field.
    func test14Order() {
        menu("Lookup", "Look Up Order…")
        let read = app.buttons["Read Organization"].firstMatch
        if read.waitForExistence(timeout: 10) { tap(read) }
        let order = app.staticTexts["DEMO-1001"].firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 90), "The orders weren't listed")
        order.doubleClick()
        let filled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", mac1), object: serialField)
        XCTAssertEqual(XCTWaiter.wait(for: [filled], timeout: 20), .completed, "The order's serials weren't filled in")
    }

    /// Look Up Group…: Contoso Jamf Pro's groups, one fills the field.
    func test15Group() {
        menu("Lookup", "Look Up Group…")
        let group = app.staticTexts["Design Macs"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 30), "The groups weren't listed")
        group.doubleClick()
        let filled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", mac1), object: serialField)
        XCTAssertEqual(XCTWaiter.wait(for: [filled], timeout: 20), .completed, "The group's serials weren't filled in")
    }

    /// The Device menu offers the inspector's actions, through the same confirmation.
    func test16DeviceMenu() {
        // the window's subtitle names the organization and connection in use
        let subtitle = app.descendants(matching: .any).matching(NSPredicate(
            format: "(label CONTAINS %@ OR value CONTAINS %@) AND (label CONTAINS 'Demo' OR value CONTAINS 'Demo' OR label CONTAINS 'All' OR value CONTAINS 'All')",
            " · ", " · ")).firstMatch
        XCTAssertTrue(subtitle.waitForExistence(timeout: 10), "The window has no subtitle with the organization and connection")
        // nothing selected: the menu keeps its items, dimmed
        tap(app.menuBars.menuBarItems["Device"], timeout: 10)
        let idleWipe = app.menuItems["Wipe Computer"].firstMatch
        XCTAssertTrue(idleWipe.exists, "The Device menu drops its items with nothing selected")
        XCTAssertFalse(idleWipe.isEnabled, "Wipe Computer is offered with nothing selected")
        app.typeKey(.escape, modifierFlags: [])
        lookUp([mac1])
        select(mac1)
        tap(app.menuBars.menuBarItems["Device"], timeout: 10)
        XCTAssertTrue(app.menuItems["Open in Jamf Pro"].firstMatch.exists, "The Device menu has no Open in Jamf Pro")
        XCTAssertTrue(app.menuItems["Unassign from Device Management Service"].firstMatch.exists, "The Device menu has no Apple actions")
        // a command that doesn't apply to a Mac is listed, dimmed
        let lockDevice = app.menuItems["Lock Device"].firstMatch
        XCTAssertTrue(lockDevice.exists, "The Device menu hides a command that doesn't apply")
        XCTAssertFalse(lockDevice.isEnabled, "Lock Device is offered for a Mac")
        tap(app.menuItems["Send Blank Push"].firstMatch)
        tap(dialogButton("Send Blank Push"), timeout: 10)
        XCTAssertTrue(anyContaining("sent to \(mac1)").waitForExistence(timeout: 30), "The status bar doesn't say the command was sent")
    }

    /// The inspector hides and shows (⌥⌘I, View menu) and keeps the selection;
    /// ⌘F searches the list, and a device the search hides leaves the selection.
    func test18InspectorAndSearch() {
        // nothing selected: the inspector's placeholder
        XCTAssertTrue(any("Select a Device").waitForExistence(timeout: 10), "The inspector has no placeholder")
        lookUp([mac1, mac2])
        select(mac1)
        XCTAssertTrue(any("Activation Lock").waitForExistence(timeout: 20), "The inspector didn't show the device")
        app.typeKey("i", modifierFlags: [.command, .option])
        XCTAssertFalse(any("Activation Lock").waitForExistence(timeout: 3), "⌥⌘I didn't hide the inspector")
        menu("View", "Show Inspector")
        XCTAssertTrue(any("Activation Lock").waitForExistence(timeout: 10), "Show Inspector didn't bring back the same device")

        // ⌘F, then part of the second Mac's serial: only it stays, and the
        // first leaves the selection
        app.typeKey("f", modifierFlags: .command)
        app.typeText(String(mac2.suffix(4)))
        let one = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH '1 of 2' OR label BEGINSWITH '1 of 2'"),
                                            object: deviceCount)
        XCTAssertEqual(XCTWaiter.wait(for: [one], timeout: 10), .completed, "The search didn't narrow the list (\(countText()))")
        XCTAssertTrue(any("Select a Device").waitForExistence(timeout: 10), "A device the search hid stayed selected")
    }

    /// Opening more than 10 records asks first; Cancel opens nothing.
    func test17OpenManyRecordsAsks() {
        lookUpSampleSerials(allConnections: false)
        select(mac1)
        app.typeKey("a", modifierFlags: .command)
        tap(app.menuBars.menuBarItems["Device"], timeout: 10)
        tap(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Open'")).firstMatch)
        // the question's own button, e.g. "Open 23 Records"
        let ask = app.buttons.matching(NSPredicate(format: "label MATCHES 'Open [0-9]+ Records'")).firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 10), "Opening many records didn't ask first")
        tap(dialogButton("Cancel"))
    }

    // MARK: Apple Business's built-in device management (2.13.0)

    /// JTKit's three demo devices in Apple's built-in device management:
    /// a Mac that answers, an iPad that never answers, an iPhone in Lost
    /// Mode that answers.
    private let builtInMac = "ZZDEMOM43MQ", builtInIPhone = "ZZDEMOP45TT"

    /// The confirmation sheet's own action button (not the inspector's).
    private func sheetButton(_ title: String) -> XCUIElement {
        app.sheets.firstMatch.buttons.matching(NSPredicate(format: "title == %@ OR label == %@", title, title)).firstMatch
    }

    /// Mirrors the app's `AppleBusinessCommands.offersLock` (on from
    /// 2.14.0); switch both together.
    private let appleBusinessOffersLock = true

    /// Lock Computer on the demo Mac through the sheet: Apple Business's
    /// status (acknowledged) and where the unlock PIN is in the status bar,
    /// the inspector's last command, and Lock dimmed once the Mac is locked.
    /// While Lock's switch is off: the Mac is offered Wipe Computer and no Lock.
    func test19AppleLockComputer() {
        lookUp([builtInMac])
        select(builtInMac)
        XCTAssertTrue(any("MDM Commands").waitForExistence(timeout: 20), "The inspector has no MDM Commands")
        guard appleBusinessOffersLock else {
            XCTAssertTrue(app.buttons["Wipe Computer…"].firstMatch.waitForExistence(timeout: 20),
                          "The inspector doesn't offer Wipe Computer")
            XCTAssertFalse(app.buttons["Lock Computer…"].firstMatch.exists, "Lock Computer is offered while its switch is off")
            return
        }
        tap(app.buttons["Lock Computer…"].firstMatch, timeout: 20)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Lock Computer opened no sheet")
        // in the sheet: the window's subtitle names the organization too
        let named = sheet.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "Contoso (Demo)", "Contoso (Demo)")).firstMatch
        XCTAssertTrue(named.waitForExistence(timeout: 10), "The sheet doesn't name the organization")
        tap(sheetButton("Lock Computer"))
        XCTAssertTrue(anyContaining("Lock Computer: 1 acknowledged").waitForExistence(timeout: 60),
                      "The status bar doesn't show Apple's status")
        XCTAssertTrue(anyContaining("The unlock PIN is in Apple Business").waitForExistence(timeout: 20),
                      "The status bar doesn't say where the unlock PIN is")
        XCTAssertTrue(any("Check Lock Computer Again").waitForExistence(timeout: 20), "The inspector doesn’t keep the last command")
        let lock = app.buttons["Lock Computer…"].firstMatch
        let dimmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == false"), object: lock)
        XCTAssertEqual(XCTWaiter.wait(for: [dimmed], timeout: 30), .completed, "Lock Computer isn't dimmed on a locked Mac")
    }

    /// Disable Lost Mode on the demo iPhone (in Lost Mode), then Enable it
    /// again with a message: both acknowledged.
    func test20AppleLostMode() {
        lookUp([builtInIPhone])
        select(builtInIPhone)
        XCTAssertTrue(any("Lost Mode").waitForExistence(timeout: 20), "The inspector doesn't show Lost Mode")
        tap(app.buttons["Disable Lost Mode"].firstMatch, timeout: 20)
        tap(dialogButton("Disable Lost Mode"), timeout: 10)
        XCTAssertTrue(anyContaining("Disable Lost Mode: 1 acknowledged").waitForExistence(timeout: 60),
                      "Disable Lost Mode wasn't acknowledged")
        let enable = app.buttons["Enable Lost Mode…"].firstMatch
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: enable)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 30), .completed, "Enable Lost Mode stayed dimmed")
        tap(enable)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Enable Lost Mode opened no sheet")
        // the field's title is a separate label: find it by its placeholder
        type("Found? Call Contoso IT.",
             into: sheet.textFields.matching(NSPredicate(format: "placeholderValue == 'Shown on the lock screen'")).firstMatch)
        tap(sheetButton("Enable Lost Mode"))
        XCTAssertTrue(anyContaining("Enable Lost Mode: 1 acknowledged").waitForExistence(timeout: 60),
                      "Enable Lost Mode wasn't acknowledged")
    }

    /// Wipe Device on the demo iPhone: the sheet warns that Activation Lock
    /// is enabled; Cancel sends nothing.
    func test21AppleWipeActivationLockCancelled() {
        lookUp([builtInIPhone])
        select(builtInIPhone)
        tap(app.buttons["Wipe Device…"].firstMatch, timeout: 20)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Wipe Device opened no sheet")
        XCTAssertTrue(anyContaining("Activation Lock is enabled").waitForExistence(timeout: 30),
                      "The Wipe confirmation doesn't warn about Activation Lock")
        tap(sheet.buttons["Cancel"].firstMatch)
        XCTAssertFalse(sheet.waitForExistence(timeout: 3), "The sheet didn't close")
        XCTAssertFalse(anyContaining("Wipe Device:").waitForExistence(timeout: 3), "A wipe was sent after Cancel")
    }
}
