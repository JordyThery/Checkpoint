import JTKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(LookupModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(UpdateChecker.self) private var updates
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL
    @Environment(\.undoManager) private var undoManager
    @State private var serialsText = ""
    @State private var selection = Set<DeviceReport.ID>()
    @State private var showingImporter = false
    @State private var importMessage: String?
    /// Said in the status bar after the imported list's lookup, e.g.
    /// "2 lines without a serial number were skipped."
    @State private var importNote: String?
    @State private var filters = DeviceFilters()
    /// The toolbar search: serial number, device name or asset tag.
    @State private var searchText = ""
    /// Edit › Find Device (⌘F) puts the cursor in the search field.
    @FocusState private var searchFocused: Bool
    /// The inspector's own state, so hiding it keeps the selection. Shown
    /// at launch, not kept across launches.
    @State private var showsInspector = true
    /// Empty until a column header is clicked, which leaves the rows in the
    /// order the serials were entered.
    @State private var sortOrder: [KeyPathComparator<DeviceReport>] = []
    /// Which columns show, and in what order. Kept in user defaults, so the
    /// arrangement survives relaunches; state is keyed per column by its
    /// customization ID, so columns another product hides keep theirs.
    @AppStorage("resultsTableColumns") private var columnArrangement: TableColumnCustomization<DeviceReport>
    @State private var showingGroupPicker = false
    @State private var showingOrderPicker = false
    @State private var pendingLookup: PendingLookup?
    /// Record pages waiting for "Open N Records?" (more than 10).
    @State private var pendingOpen: [URL]?
    /// What a group or order picker chose, loaded when its sheet has closed.
    @State private var picked: (name: String, serials: [String])?
    /// Which of the two places that take keys has focus. Without this the
    /// serial field keeps it after a lookup, and the arrow keys edit text
    /// instead of moving down the results.
    @FocusState private var focus: FocusArea?

    private enum FocusArea: Hashable {
        case serials
        case results
    }

    /// A lookup held until it has been confirmed, because it will either
    /// take a while or read an Apple organization in full first. A group or
    /// order name is carried when there is one; serials typed into the field
    /// have none.
    private struct PendingLookup: Identifiable {
        let id = UUID()
        let name: String?
        let serials: [String]
    }

    /// Above this, a group lookup asks first. Small groups go straight
    /// through: a confirmation nobody can answer usefully is just a delay.
    private static let confirmGroupLookupAbove = 25

    /// What the table shows: the filters and the search together.
    private var visibleReports: [DeviceReport] {
        ResultRows.visible(model.reports, filters: filters, search: searchText)
    }

    /// Built from every loaded device, not the filtered subset, so choosing a
    /// filter does not remove the other options from the menu.
    private var filterOptions: FilterOptions {
        FilterOptions(
            reports: model.reports,
            capabilities: model.mdmCapabilities,
            connectionNames: Dictionary(
                model.mdmConnections.map { ($0.id, $0.displayName) }
                    // Apple's built-in management records carry their
                    // organization's ID; name them for the filter.
                    + model.abmOrgs.filter { $0.kind == .business }
                        .map { ($0.id, "Apple Device Management") }
            ) { first, _ in first },
            combinedLookup: model.readsAllConnections
        )
    }

    /// Rows in the order the table draws them. Sorting is display only: the
    /// filter and the selection both work from the unsorted list.
    private var sortedReports: [DeviceReport] {
        // Not sorted with an empty comparator list, which is free to reorder
        // equal elements and would scramble the entered order.
        sortOrder.isEmpty ? visibleReports : visibleReports.sorted(using: sortOrder)
    }

    /// Intersected with what is on screen, so an action can never reach a
    /// device a filter or the search has hidden. The selection is pruned when
    /// either changes as well; this is the guarantee, that is the housekeeping.
    private var selectedReports: [DeviceReport] {
        ResultRows.selected(visibleReports, selection: selection)
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 0) {
                inputBar
                if (!model.isABMConfigured || model.mdmConnections.isEmpty) && !settings.configurationHintDismissed {
                    configurationHint
                }
                Divider()
                if model.reports.isEmpty {
                    ContentUnavailableView(
                        "No Devices",
                        systemImage: "laptopcomputer.and.iphone",
                        description: Text("Enter serial numbers above, or import a text/CSV list, to check their status in \(model.appleScopeLabel) and \(model.mdmScopeLabel).")
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    filterBar
                    if visibleReports.isEmpty {
                        noMatches
                            .frame(maxHeight: .infinity)
                    } else {
                        resultsTable
                    }
                }
            }
            .navigationTitle("Checkpoint")
            // The Apple organization and the MDM connection in use
            .navigationSubtitle(model.windowSubtitle)
            .searchable(text: $searchText, placement: .toolbar, prompt: "Serial, name or asset tag")
            .searchFocused($searchFocused)
            .toolbar {
                // Hidden until something is configured: an empty popup button is
                // unexplained chrome, and the hint below already points at Settings.
                // JTKit's pickers, one per role; "All" is offered once there is
                // more than one to search.
                // Demo Mode in both pickers' own slot, as in the Connection menu.
                if !model.abmOrgs.isEmpty {
                    ToolbarItem {
                        ConnectionPicker(
                            store: settings.connections, role: model.appleRole, itemTitle: \.displayName,
                            help: model.readsAllABMOrgs
                                ? "Every configured Apple organization is searched. Apple actions need one organization, so they apply to a selection within a single one."
                                : "\(model.abmKind.label) organization used for lookups and actions") {
                            DemoModeToggle(demo: settings.demo)
                        }
                    }
                }
                if !model.mdmConnections.isEmpty {
                    ToolbarItem {
                        ConnectionPicker(
                            store: settings.connections, role: model.mdmRole, itemTitle: \.displayName,
                            help: model.readsAllConnections
                                ? "Every configured connection is searched, and devices with records on several are flagged. MDM actions apply to a selection whose records are on one connection."
                                : "\(model.mdmProduct.label) \(model.mdmProduct.connectionNoun) used for lookups and actions") {
                            DemoModeToggle(demo: settings.demo)
                        }
                    }
                }
                // The inspector shows and hides without touching the selection.
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsInspector.toggle()
                    } label: {
                        Label(showsInspector ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.trailing")
                    }
                    .help(showsInspector ? "Hide the inspector (⌥⌘I)" : "Show the inspector (⌥⌘I)")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if showsStatusBar { statusBar }
            }
        }
        // The window's actions in the menu bar too (`LookupCommands`).
        .focusedSceneValue(\.lookupActions, lookupActions)
        .focusedSceneValue(\.openRecords, OpenRecords(
            title: openTitle(Set(selectedReports.map(\.id))) ?? "Open Record",
            action: openTitle(Set(selectedReports.map(\.id))) == nil ? nil : { openInConsole(Set(selectedReports.map(\.id))) }))
        .alert(
            "Open \(pendingOpen?.count ?? 0) Records?",
            isPresented: Binding(get: { pendingOpen != nil }, set: { if !$0 { pendingOpen = nil } })
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Open \(pendingOpen?.count ?? 0) Records") {
                pendingOpen?.forEach { openURL($0) }
                pendingOpen = nil
            }
        } message: {
            Text("Each record opens in its own browser tab.")
        }
        .focusedSceneValue(\.stopWaiting, stopWaiting)
        .focusedSceneValue(\.inspectorToggle, InspectorToggle(
            isShown: showsInspector, hasSelection: !selectedReports.isEmpty, toggle: { showsInspector.toggle() }))
        .focusedSceneValue(\.findDevice, model.reports.isEmpty ? nil : { searchFocused = true })
        // Its own state: hiding it keeps the selection. It shows the visible
        // selection, never a device a filter or the search has hidden.
        .inspector(isPresented: $showsInspector) {
            if selectedReports.isEmpty {
                ContentUnavailableView("Select a Device", systemImage: "laptopcomputer.and.iphone",
                                       description: Text("Its details and actions appear here."))
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 500)
            } else if selectedReports.count > 1 {
                BulkActionsView(reports: selectedReports)
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 500)
            } else if let report = selectedReports.first {
                DeviceDetailView(report: report)
                    // A fresh inspector per device: nothing loaded for one
                    // device, nor a read still in flight, can reach another's.
                    .id(report.serial)
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 500)
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: Self.importTypes) { result in
            handleImport(result)
        }
        // An inspector action's failure (2.14.1): shown by the window, so it
        // isn't lost when another device is selected while the action runs.
        .modifier(ActionFailureAlert(model: model))
        .modifier(DemoSwitchRefusal(demo: settings.demo))
        // A scope naming a deleted organization would leave the popup blank,
        // and searching them all makes no sense once one is left.
        .onChange(of: settings.abmOrgs.map(\.id)) { model.reconcileABMScope() }
        .onChange(of: settings.mdmConnections.map(\.id)) { model.reconcileMDMScope() }
        // Demo and real results never share the table.
        .onChange(of: settings.demo.isOn) {
            model.demoModeChanged()
            selection.removeAll()
        }
        .sheet(isPresented: Binding(
            get: { updates.isPresented },
            set: { updates.isPresented = $0 }
        )) {
            UpdateView()
                .environment(updates)
        }
        // The pick is loaded once the sheet is gone: a confirmation raised
        // while it is still on screen may never appear.
        .sheet(isPresented: $showingGroupPicker, onDismiss: loadPicked) {
            GroupPickerView { group, serials in
                picked = (group.name, serials)
            }
            .environment(model)
        }
        .sheet(isPresented: $showingOrderPicker, onDismiss: loadPicked) {
            OrderPickerView { order, serials in
                picked = (order, serials)
            }
            .environment(model)
        }
        .alert(
            pendingLookup.map { pending in
                pending.name.map { "Look up \(LookupModel.deviceCount(pending.serials)) from “\($0)”?" }
                    ?? "Look up \(LookupModel.deviceCount(pending.serials))?"
            } ?? "",
            isPresented: Binding(get: { pendingLookup != nil }, set: { if !$0 { pendingLookup = nil } })
        ) {
            Button("Cancel", role: .cancel) { importNote = nil }
            Button("Look Up") {
                pendingLookup = nil
                runLookup()
            }
        } message: {
            Text(pendingLookupMessage)
        }
        .alert(
            "Couldn’t Import File",
            isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
    }

    private var inputBar: some View {
        HStack(alignment: .top, spacing: 12) {
            TextField(
                "Serial numbers (separate with spaces, commas, or new lines)",
                text: $serialsText,
                axis: .vertical
            )
            .lineLimit(1...6)
            .textFieldStyle(.roundedBorder)
            .focused($focus, equals: .serials)
            .onSubmit(lookUp)
            Button("Import…") { showingImporter = true }
                .help("Import a text or CSV file with one serial number per line")
                .disabled(model.isBusy)
            // Group lookups read one server's group list, so the button
            // needs a single connection in scope.
            if model.mdmCapabilities.contains(.deviceGroups), model.selectedConnection != nil {
                Button("Group…") { showingGroupPicker = true }
                    .help("Look up every device in a \(model.mdmProduct.label) group")
                    .disabled(model.isBusy || model.mdmConnections.isEmpty)
            }
            // Demo mode only: every device of the demo, to look up in one go.
            if settings.demo.isOn {
                Button("Sample Serials") { serialsText = LookupModel.demoSerials.joined(separator: "\n") }
                    .help("Fill in the serial numbers of every demo device")
                    .disabled(model.isBusy)
            }
            Button("Order…") { showingOrderPicker = true }
                .help("Look up every device on an \(model.appleScopeLabel) order")
                .disabled(model.isBusy || !model.isABMConfigured)
            Button("Clear") { clear() }
                .help("Remove every device from the list")
                .disabled(model.isBusy || (model.reports.isEmpty && serialsText.isEmpty))
            Button(action: lookUp) {
                Text("Look Up")
                    .frame(minWidth: 60)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!canLookUp)
        }
        .padding(12)
    }

    private var canLookUp: Bool {
        !model.isBusy && !serialsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Text and CSV files: the serials are read as text, whatever the extension.
    private static let importTypes: [UTType] = [.plainText, .commaSeparatedText, .tabSeparatedText, .text]

    /// What the menu bar's Import, Look Up, Group, Order and Clear do, and
    /// whether they can now: the same as the buttons above the table.
    private var lookupActions: LookupActions {
        var actions = LookupActions()
        guard !model.isBusy else { return actions }
        actions.importFile = { showingImporter = true }
        if canLookUp { actions.lookUp = lookUp }
        if model.mdmCapabilities.contains(.deviceGroups), model.selectedConnection != nil {
            actions.lookUpGroup = { showingGroupPicker = true }
        }
        if model.isABMConfigured { actions.lookUpOrder = { showingOrderPicker = true } }
        if !model.failedSerials.isEmpty { actions.lookUpFailedAgain = { Task { await model.lookUpFailedAgain() } } }
        if settings.demo.isOn {
            actions.sampleSerials = { serialsText = LookupModel.demoSerials.joined(separator: "\n") }
        }
        if !model.reports.isEmpty || !serialsText.isEmpty { actions.clear = clear }
        return actions
    }

    /// Stop for the retry waits, in the menu bar too: the status bar can be
    /// out of sight below the screen's edge.
    private var stopWaiting: (() -> Void)? {
        if model.waits.statusText != nil { return { model.waits.cancelAll() } }
        // a command through Apple Business while its status is read
        if model.appleCommandProgress != nil { return { model.stopAppleCommand() } }
        return nil
    }

    // MARK: Status bar

    private var showsStatusBar: Bool {
        settings.demo.isOn || model.waits.statusText != nil || model.isLoading || model.appleCommandProgress != nil
            || model.statusMessage != nil || !model.reports.isEmpty
    }

    /// One line at the bottom of the window: demo mode, then what is going on
    /// now (a wait before a retry, with Stop; a lookup's progress) or the last
    /// action's outcome, and the device count.
    private var statusBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                if settings.demo.isOn {
                    StatusBadge("Demo Mode", style: .info)
                        .help(DemoMode.helpText)
                        .accessibilityLabel("Demo Mode: \(DemoMode.helpText)")
                    Button("Turn Off") { _ = settings.demo.requestSwitch(to: false) }
                        .buttonStyle(.link)
                        .disabled(model.isBusy)
                        .help("Turn off Demo Mode and use your own connections")
                }
                if let wait = model.waits.statusText {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(wait).monospacedDigit()
                    Button("Stop") { model.waits.cancelAll() }
                        .controlSize(.small)
                        .help("Stop waiting: the requests that wait end now and aren’t sent again")
                } else if let progress = model.appleCommandProgress {
                    // a command through Apple Business: sent, then its status read
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(progress)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(progress)
                    Button("Stop") { model.stopAppleCommand() }
                        .controlSize(.small)
                        .help(LookupModel.appleCommandStopHelp)
                } else if model.isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("In progress")
                    Text(progressText).monospacedDigit()
                } else if let status = model.statusMessage {
                    Group {
                        if status.failed || status.unconfirmed {
                            // first line only: the alert has the whole text
                            ProblemLabel(status, text: String(status.text.split(separator: "\n").first ?? ""))
                        } else {
                            Text(status.text)
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(status.text)
                    // rows that couldn't be read: only those, read again
                    if !model.failedSerials.isEmpty, !model.isBusy {
                        Button("Look Up Failed Again") { Task { await model.lookUpFailedAgain() } }
                            .buttonStyle(.link)
                            .help("Read only the devices that couldn’t be read")
                    }
                }
                Spacer()
                if !model.reports.isEmpty, let read = model.snapshotReadSummary {
                    Text(read.text)
                        .monospacedDigit()
                        .help(read.help)
                }
                if !model.reports.isEmpty {
                    Text("\(visibleReports.count) of \(model.reports.count) device\(model.reports.count == 1 ? "" : "s")")
                        .monospacedDigit()
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        .background(.bar)
        // Said aloud: it replaces a pop-up that VoiceOver read.
        .onChange(of: model.statusMessage) { _, message in
            if let message { AccessibilityNotification.Announcement(message.text).post() }
        }
    }

    /// Lookups run through a fixed window, so a large list takes long enough
    /// to be worth counting. Reading the organization comes first and has no
    /// known total.
    private var progressText: String {
        if model.isBuildingSnapshot { return model.snapshotStatus ?? "Reading \(model.appleScopeLabel)…" }
        if model.totalLookups > 1 { return "Looking up \(model.completedLookups) of \(model.totalLookups)…" }
        return "Looking up…"
    }

    private var configurationHint: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            if !model.isABMConfigured && model.mdmConnections.isEmpty {
                Text("\(model.appleScopeLabel) and \(model.mdmScopeLabel) aren’t configured yet.")
            } else if !model.isABMConfigured {
                Text("\(model.appleScopeLabel) isn’t configured, so its columns will be empty.")
            } else {
                Text("No device management server is configured, so its columns will be empty.")
            }
            Button("Open Settings…") { openSettings() }
                .buttonStyle(.link)
            Button("Try Demo Mode") { settings.demo.requestSwitch(to: true) }
                .buttonStyle(.link)
                .help(DemoMode.helpText)
            Spacer()
            Button {
                settings.configurationHintDismissed = true
            } label: {
                Label("Hide Message", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 20, minHeight: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Hide this message. It can be brought back in Settings.")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var filterBar: some View {
        HStack {
            Picker("Show", selection: $filters.kind) {
                ForEach(DeviceFilters.Kind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            filterMenu
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // One observer for every criterion: a device hidden by a filter must
        // not stay selected, or a later action would count devices that are
        // no longer on screen.
        .onChange(of: filters) {
            selection = ResultRows.pruned(selection, visible: visibleReports)
        }
        // The search hides rows the same way.
        .onChange(of: searchText) {
            selection = ResultRows.pruned(selection, visible: visibleReports)
        }
    }

    /// The table is empty because of the search, the filters, or both.
    @ViewBuilder
    private var noMatches: some View {
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ContentUnavailableView {
            Label(searching ? "No Results" : "No Matching Devices",
                  systemImage: searching ? "magnifyingglass" : "line.3.horizontal.decrease.circle")
        } description: {
            if searching && filters.isActive {
                Text("No device matches “\(searchText)” and every chosen filter.")
            } else if searching {
                Text("No device’s serial number, name or asset tag contains “\(searchText)”.")
            } else {
                Text("No device in this list matches every chosen filter.")
            }
        } actions: {
            if searching { Button("Clear Search") { searchText = "" } }
            if filters.isActive { Button("Clear Filters") { filters = DeviceFilters() } }
        }
    }

    private var filterMenu: some View {
        Menu {
            // Built here rather than in the enclosing body: the menu's content
            // is only evaluated when it opens, and scanning every report on
            // each render would cost a pass per device during a lookup.
            let options = filterOptions
            if options.showAppleBusiness {
                Picker(model.appleScopeLabel, selection: $filters.appleBusiness) {
                    Text("Any").tag(DeviceFilters.ABMStatus.any)
                    ForEach(options.statuses, id: \.status) { entry in
                        Text("\(entry.status.rawValue) (\(entry.count))").tag(entry.status)
                    }
                }
            }
            if options.showAppleOrgs {
                assignmentPicker("Organization", selection: $filters.appleOrg,
                                 options: options.appleOrgs, noneCount: 0)
            }
            if options.showServers {
                assignmentPicker("Device Management Service", selection: $filters.mdmServer,
                                 options: options.servers, noneCount: options.serverNone)
            }
            if options.showMDMConnections {
                assignmentPicker("Connection", selection: $filters.mdmConnection,
                                 options: options.mdmConnections, noneCount: 0)
            }
            if options.showModels {
                assignmentPicker("Model", selection: $filters.model,
                                 options: options.models, noneCount: 0)
            }
            if options.showOrderNumbers {
                assignmentPicker("Order Number", selection: $filters.orderNumber,
                                 options: options.orderNumbers, noneCount: options.orderNumberNone)
            }
            if options.showPurchaseSources {
                assignmentPicker("Purchase Source", selection: $filters.purchaseSource,
                                 options: options.purchaseSources, noneCount: 0)
            }
            if options.showPrestages, model.mdmCapabilities.contains(.enrollmentProfileName) {
                assignmentPicker(model.enrollmentProfileColumnLabel, selection: $filters.prestage,
                                 options: options.prestages, noneCount: options.prestageNone)
            }
            if options.showOSVersions {
                assignmentPicker("OS Version", selection: $filters.osVersion,
                                 options: options.osVersions, noneCount: options.osVersionNone)
            }
            if options.showSites {
                assignmentPicker(
                    model.mdmCapabilities.contains(.locations) ? "Location" : "Site",
                    selection: $filters.site,
                    options: options.sites, noneCount: options.siteNone
                )
            }
            if options.showDepartments {
                assignmentPicker("Department", selection: $filters.department,
                                 options: options.departments, noneCount: options.departmentNone)
            }
            if options.showBuildings {
                assignmentPicker("Building", selection: $filters.building,
                                 options: options.buildings, noneCount: options.buildingNone)
            }
            if options.showAssetTags {
                assignmentPicker("Asset Tag", selection: $filters.assetTag,
                                 options: options.assetTags, noneCount: options.assetTagNone)
            }
            if options.showCompliance {
                assignmentPicker("Compliance", selection: $filters.compliance,
                                 options: options.compliance, noneCount: 0)
            }
            if options.showDates {
                Divider()
                if !options.dateAdded.isEmpty {
                    datePicker("Date Added", selection: $filters.dateAdded, options: options.dateAdded)
                }
                if !options.lastEnrollment.isEmpty {
                    datePicker("Last Enrollment", selection: $filters.lastEnrollment, options: options.lastEnrollment)
                }
                if !options.lastInventory.isEmpty {
                    datePicker("Last Inventory Update", selection: $filters.lastInventory, options: options.lastInventory)
                }
                if !options.lastContact.isEmpty {
                    datePicker(model.lastContactColumnLabel, selection: $filters.lastContact, options: options.lastContact)
                }
            }
            if !options.issues.isEmpty {
                Divider()
                Section("Only Show Devices With") {
                    ForEach(options.issues, id: \.issue) { entry in
                        Toggle("\(entry.issue.label(mdmLabel: model.mdmScopeLabel)) (\(entry.count))", isOn: Binding(
                            get: { filters.issues.contains(entry.issue) },
                            set: { on in
                                if on { filters.issues.insert(entry.issue) } else { filters.issues.remove(entry.issue) }
                            }
                        ))
                        // Offering a condition nothing matches would only empty
                        // the table; the count already gives the answer.
                        .disabled(entry.count == 0 && !filters.issues.contains(entry.issue))
                    }
                }
            }
            Divider()
            Button("Clear Filters") { filters = DeviceFilters() }
                .disabled(!filters.isActive)
        } label: {
            Label(
                filters.activeCount > 0 ? "Filter (\(filters.activeCount))" : "Filter",
                systemImage: filters.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Narrow the list to devices matching every chosen criterion")
    }

    /// How long ago a date was, as overlapping presets with a count each.
    private func datePicker(
        _ title: String,
        selection: Binding<DeviceFilters.DateWindow>,
        options: [FilterOptions.WindowCount]
    ) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(DeviceFilters.DateWindow.any)
            ForEach(options) { option in
                Text("\(option.window.rawValue) (\(option.count))").tag(option.window)
            }
        }
    }

    /// Any / None / a specific value, listing only values some loaded device
    /// has, so the menu never offers a choice that would match nothing.
    private func assignmentPicker(
        _ title: String,
        selection: Binding<DeviceFilters.Assignment>,
        options: [FilterOptions.Option],
        noneCount: Int
    ) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(DeviceFilters.Assignment.any)
            if noneCount > 0 {
                Text("None (\(noneCount))").tag(DeviceFilters.Assignment.none)
            }
            ForEach(options) { option in
                Text("\(option.name) (\(option.count))").tag(DeviceFilters.Assignment.id(option.id))
            }
        }
    }

    private var resultsTable: some View {
        Table(sortedReports, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columnArrangement) {
            leadingColumns
            appleColumns
            appleIdentifierColumns
            mdmRecordColumns
            mdmStateColumns
            setupStateColumns
            // No customization ID, so the link stays where it is: a column
            // of nothing but an arrow makes no sense anywhere else. Named,
            // so the header and VoiceOver say what it is.
            if model.mdmCapabilities.contains(.deviceLink) {
                TableColumn("Link") { (report: DeviceReport) in
                    if let url = report.mdm.value?.webURL {
                        Link(destination: url) {
                            Image(systemName: "arrow.up.forward.app")
                                .frame(minWidth: 20, minHeight: 20)
                                .contentShape(Rectangle())
                                .accessibilityLabel("Open in \(model.product(for: report).label)")
                        }
                        .help("Open in \(model.product(for: report).label)")
                    }
                }
                .width(min: 36, ideal: 36, max: 44)
            }
        }
        .focused($focus, equals: .results)
        .contextMenu(forSelectionType: DeviceReport.ID.self) { ids in
            // Named by the records' own product; absent when none has a page.
            if let title = openTitle(ids) {
                Button(title) { openInConsole(ids) }
            }
        } primaryAction: { ids in
            openInConsole(ids)
        }
    }

    // Columns are chosen by right-clicking the header row, and gated twice.
    // Capabilities decide what exists at all: a column the connected product
    // has no source for is absent, not merely hidden, so the header menu
    // never offers one that would read "—" on every row. Customization then
    // decides what shows, and the ones marked hidden stay out of the way
    // until asked for. Customization IDs are persisted, so they must never
    // change once shipped.

    /// The Apple side. Serial Number cannot be hidden — it is what
    /// identifies the rows.
    @TableColumnBuilder<DeviceReport, KeyPathComparator<DeviceReport>>
    private var leadingColumns: some TableColumnContent<DeviceReport, KeyPathComparator<DeviceReport>> {
        TableColumn("Serial Number", value: \.serial) { (report: DeviceReport) in
            Text(report.serial).monospaced()
        }
        .customizationID("serial")
        .disabledCustomizationBehavior(.visibility)
        // First after the serial: the finding is what a combined lookup is
        // run for. Movable like any column.
        if model.readsAllConnections {
            TableColumn("Finding", value: \.findingText) { (report: DeviceReport) in
                FindingCell(report: report)
            }
            .customizationID("mdmFinding")
        }
    }

    @TableColumnBuilder<DeviceReport, KeyPathComparator<DeviceReport>>
    private var appleColumns: some TableColumnContent<DeviceReport, KeyPathComparator<DeviceReport>> {
        TableColumn(model.appleScopeLabel, value: \.abmStatusText) { (report: DeviceReport) in
            ABMStatusCell(state: report.abm)
        }
        .customizationID("appleStatus")
        if model.readsAllABMOrgs {
            TableColumn("Organization", value: \.appleOrgText) { (report: DeviceReport) in
                FetchText(state: report.abm) { $0.orgName ?? "—" }
            }
            .customizationID("appleOrg")
        }
        TableColumn("Device Management Service", value: \.mdmServerText) { (report: DeviceReport) in
            FetchText(state: report.abm) { $0.mdmServerName ?? ($0.isReleased ? "—" : $0.assignmentUnknown ? "Unknown" : "None") }
        }
        .customizationID("mdmServer")
        TableColumn("Migration", value: \.migrationText) { (report: DeviceReport) in
            MigrationCell(state: report.abm)
        }
        .customizationID("migration")
        TableColumn("Warranty Coverage", value: \.coverageText) { (report: DeviceReport) in
            FetchText(state: report.abm) { Self.coverageSummary($0) }
        }
        .customizationID("warranty")
        TableColumn("Model", value: \.modelText) { (report: DeviceReport) in
            FetchText(state: report.abm) { $0.device.deviceModel ?? "—" }
        }
        .customizationID("model")
        .defaultVisibility(.hidden)
        TableColumn("Order Number", value: \.orderNumberText) { (report: DeviceReport) in
            FetchText(state: report.abm) { $0.device.orderNumber ?? "—" }
        }
        .customizationID("orderNumber")
        .defaultVisibility(.hidden)
        TableColumn("Purchase Source", value: \.purchaseSourceText) { (report: DeviceReport) in
            FetchText(state: report.abm) { $0.device.purchaseSourceType ?? "—" }
        }
        .customizationID("purchaseSource")
        .defaultVisibility(.hidden)
        TableColumn("Date Added", value: \.dateAddedSortDate) { (report: DeviceReport) in
            FetchText(state: report.abm) { DateFormatting.short($0.device.addedToOrgDateTime) }
        }
        .customizationID("dateAdded")
        .defaultVisibility(.hidden)
    }

    /// Hardware identifiers worth a column: the Wi-Fi MAC for network
    /// allow-lists and the IMEI for carrier work. The rest stay in the
    /// inspector's Identifiers disclosure.
    @TableColumnBuilder<DeviceReport, KeyPathComparator<DeviceReport>>
    private var appleIdentifierColumns: some TableColumnContent<DeviceReport, KeyPathComparator<DeviceReport>> {
        TableColumn("Wi-Fi MAC", value: \.wifiMacText) { (report: DeviceReport) in
            FetchText(state: report.abm) { $0.device.wifiMacAddress ?? "—" }
        }
        .customizationID("wifiMac")
        .defaultVisibility(.hidden)
        TableColumn("IMEI", value: \.imeiText) { (report: DeviceReport) in
            FetchText(state: report.abm) { $0.device.imeiDisplay ?? "—" }
        }
        .customizationID("imei")
        .defaultVisibility(.hidden)
    }

    @TableColumnBuilder<DeviceReport, KeyPathComparator<DeviceReport>>
    private var mdmRecordColumns: some TableColumnContent<DeviceReport, KeyPathComparator<DeviceReport>> {
        if model.readsAllConnections {
            TableColumn("Connection", value: \.connectionText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { info in
                    model.sourceName(for: info) ?? "—"
                }
            }
            .customizationID("mdmConnection")
        }
        TableColumn(model.deviceNameColumnLabel, value: \.mdmNameText) { (report: DeviceReport) in
            MDMStatusCell(state: report.mdm)
        }
        .customizationID("deviceName")
        TableColumn("OS Version", value: \.osVersionText) { (report: DeviceReport) in
            FetchText(state: report.mdm) { $0.osDisplay ?? "—" }
        }
        .customizationID("osVersion")
        if model.mdmCapabilities.contains(.enrollmentProfileName) {
            TableColumn(model.enrollmentProfileColumnLabel, value: \.enrollmentProfileText) { (report: DeviceReport) in
                if let error = report.mdm.value?.prestageReadError {
                    ErrorCellLabel(message: "PreStage scope couldn’t be read: \(error)")
                } else {
                    FetchText(state: report.mdm) { $0.prestageName ?? "None" }
                }
            }
            .customizationID("enrollmentProfile")
        }
        if model.mdmCapabilities.contains(.locations) {
            TableColumn("Location", value: \.locationText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.locationName ?? "None" }
            }
            .customizationID("location")
        }
        if model.mdmCapabilities.contains(.sites) {
            TableColumn("Site", value: \.siteText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.siteName ?? "None" }
            }
            .customizationID("site")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.userAndLocation) {
            TableColumn("Department", value: \.departmentText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.department ?? "—" }
            }
            .customizationID("department")
            .defaultVisibility(.hidden)
            TableColumn("Building", value: \.buildingText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.building ?? "—" }
            }
            .customizationID("building")
            .defaultVisibility(.hidden)
            TableColumn("Room", value: \.roomText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.room ?? "—" }
            }
            .customizationID("room")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.assetTag) {
            TableColumn("Asset Tag", value: \.assetTagText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.assetTag ?? "—" }
            }
            .customizationID("assetTag")
            .defaultVisibility(.hidden)
        }
    }

    /// Jamf Pro 11.32's Setup Assistant and Lockdown Mode states; "—" where
    /// Jamf answered null (unknown, never No).
    @TableColumnBuilder<DeviceReport, KeyPathComparator<DeviceReport>>
    private var setupStateColumns: some TableColumnContent<DeviceReport, KeyPathComparator<DeviceReport>> {
        if model.mdmCapabilities.contains(.setupState) {
            TableColumn("Waiting in Setup Assistant", value: \.awaitingConfigurationText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.awaitingConfiguration.map { $0 ? "Yes" : "No" } ?? "—" }
            }
            .customizationID("awaitingConfiguration")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.lockdownMode) {
            TableColumn("Lockdown Mode", value: \.lockdownModeText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.lockdownModeEnabled.map { $0 ? "On" : "Off" } ?? "—" }
            }
            .customizationID("lockdownMode")
            .defaultVisibility(.hidden)
        }
    }

    /// What state the device is in, and when it last said so.
    @TableColumnBuilder<DeviceReport, KeyPathComparator<DeviceReport>>
    private var mdmStateColumns: some TableColumnContent<DeviceReport, KeyPathComparator<DeviceReport>> {
        if model.mdmCapabilities.contains(.fileVault) {
            TableColumn("FileVault", value: \.fileVaultText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.encryption?.displaySummary ?? "—" }
            }
            .customizationID("fileVault")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.passcodeState) {
            TableColumn("Passcode", value: \.passcodeText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { ContentView.passcodeSummary($0) }
            }
            .customizationID("passcode")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.managementState) {
            TableColumn("Managed", value: \.managedText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.isManaged.map { $0 ? "Yes" : "No" } ?? "—" }
            }
            .customizationID("managed")
            .defaultVisibility(.hidden)
            TableColumn("Supervised", value: \.supervisedText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.isSupervised.map { $0 ? "Yes" : "No" } ?? "—" }
            }
            .customizationID("supervised")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.compliance) {
            TableColumn("Compliance", value: \.complianceText) { (report: DeviceReport) in
                FetchText(state: report.mdm) { $0.complianceSummary ?? "—" }
            }
            .customizationID("compliance")
            .defaultVisibility(.hidden)
        }
        if model.mdmCapabilities.contains(.enrollmentDate) {
            TableColumn("Last Enrollment Date", value: \.lastEnrolledSortDate) { (report: DeviceReport) in
                FetchText(state: report.mdm) { DateFormatting.short($0.lastEnrolledDate) }
            }
            .customizationID("lastEnrollment")
        }
        if model.mdmCapabilities.contains(.inventoryDates) {
            TableColumn("Last Inventory Update", value: \.reportSortDate) { (report: DeviceReport) in
                FetchText(state: report.mdm) { DateFormatting.short($0.reportDate) }
            }
            .customizationID("lastInventory")
        }
        TableColumn(model.lastContactColumnLabel, value: \.lastContactSortDate) { (report: DeviceReport) in
            FetchText(state: report.mdm) { DateFormatting.short($0.lastContact) }
        }
        .customizationID("lastContact")
        if model.mdmCapabilities.contains(.inventoryDates) {
            TableColumn("Last Check-in", value: \.lastCheckInSortDate) { (report: DeviceReport) in
                FetchText(state: report.mdm) { DateFormatting.short($0.lastContactTime) }
            }
            .customizationID("lastCheckIn")
        }
        if model.mdmCapabilities.contains(.mdmProfileExpiry) {
            TableColumn("MDM Profile Expiration", value: \.mdmProfileExpirationSortDate) { (report: DeviceReport) in
                FetchText(state: report.mdm) { DateFormatting.dateOnly($0.mdmProfileExpiration) }
            }
            .customizationID("mdmProfileExpiration")
        }
    }

    /// Passcode state as one word, the way the column and its sort read it.
    /// Compliance captions stay in the inspector; a cell has no room for
    /// them.
    static func passcodeSummary(_ info: ManagedDeviceInfo) -> String {
        switch info.security?.passcodePresent {
        case true: "Set"
        case false: "Not set"
        default: "—"
        }
    }

    private func lookUp() {
        // Return in the field, too, while a lookup runs: one at a time.
        guard !model.isBusy else { return }
        let serials = LookupModel.parseSerials(serialsText)
        guard !serials.isEmpty else { return }
        // The serials in the field are in plain sight, so their number needs
        // no confirming. A minute spent reading an organization does, and
        // with several organizations in scope that happens whatever the size
        // of the lookup.
        if model.needsOrganizationRead(forDeviceCount: serials.count) {
            pendingLookup = PendingLookup(name: nil, serials: serials)
        } else {
            runLookup()
        }
    }

    /// Runs the lookup as it stands. Everything that needs confirming first
    /// goes through `lookUp()` or `loadSerials(named:serials:)`.
    private func runLookup() {
        selection.removeAll()
        let text = serialsText
        let note = importNote
        importNote = nil
        Task {
            await model.lookUp(serialsText: text)
            if let note {
                if let status = model.statusMessage {
                    model.report("\(status.text) \(note)", failed: status.failed, incomplete: status.incomplete)
                } else {
                    model.report(note)
                }
            }
            // Moved once the rows exist, so the arrow keys walk the results
            // rather than the text that produced them. Clicking the field
            // hands focus straight back.
            if !model.reports.isEmpty { focus = .results }
        }
    }

    private func loadPicked() {
        guard let picked else { return }
        self.picked = nil
        loadSerials(named: picked.name, serials: picked.serials)
    }

    private var pendingLookupMessage: String {
        guard let pending = pendingLookup else { return "" }
        if model.needsOrganizationRead(forDeviceCount: pending.serials.count) {
            return model.readsAllABMOrgs
                ? "Every configured Apple organization is read in full first, which takes about a minute each. Later lookups reuse them. Each device is then checked against \(model.mdmScopeLabel)."
                : "\(model.appleScopeLabel) is read once for the whole organization first, which takes about a minute. Later lookups reuse it. Each device is then checked against \(model.mdmScopeLabel)."
        }
        return "Each device is checked against both \(model.appleScopeLabel) and \(model.mdmScopeLabel), so a list this size takes a while."
    }

    /// Puts a group's or order's serials in the field, then either looks them
    /// up or asks first, depending on how many there are. The field is filled
    /// either way, so declining leaves the serials ready to run manually.
    private func loadSerials(named name: String, serials: [String]) {
        serialsText = serials.joined(separator: "\n")
        // Confirm for a large list, and also whenever Apple Business has to be
        // read first: that takes about a minute, and a group of twenty gives
        // no hint that it will.
        if serials.count > Self.confirmGroupLookupAbove
            || model.needsOrganizationRead(forDeviceCount: serials.count) {
            pendingLookup = PendingLookup(name: name, serials: serials)
        } else {
            runLookup()
        }
    }

    /// Empties the list and the results; Edit › Undo Clear puts both back
    /// without another lookup.
    private func clear() {
        let savedText = serialsText
        let saved = model.clearedRows()
        serialsText = ""
        selection.removeAll()
        model.clearReports()
        guard !savedText.isEmpty || !saved.reports.isEmpty else { return }
        undoManager?.registerUndo(withTarget: model) { [self] model in
            // Not across a Demo Mode switch: neither the rows nor the list
            // come back, and the status bar says why.
            guard !model.demoSwitchedSince(saved) else {
                model.report(LookupModel.undoClearDemoRefusal, incomplete: true)
                return
            }
            if model.restoreReports(saved) || saved.reports.isEmpty {
                serialsText = savedText
            }
        }
        undoManager?.setActionName("Clear")
    }

    /// Above this many records, opening them asks first: each is a browser tab.
    static let openRecordsAskAbove = 10

    /// Opens the records' pages, in the order of the list; asks first above
    /// `openRecordsAskAbove`.
    private func openInConsole(_ ids: Set<DeviceReport.ID>) {
        let urls = sortedReports.filter { ids.contains($0.id) }.compactMap { $0.mdm.value?.webURL }
        if urls.count > Self.openRecordsAskAbove {
            pendingOpen = urls
        } else {
            urls.forEach { openURL($0) }
        }
    }

    /// "Open in Jamf Pro" when every record with a page is in one product,
    /// else "Open Records"; nil when none has a page.
    private func openTitle(_ ids: Set<DeviceReport.ID>) -> String? {
        let linked = model.reports.filter { ids.contains($0.id) && $0.mdm.value?.webURL != nil }
        guard !linked.isEmpty else { return nil }
        let products = Set(linked.map { model.product(for: $0).label })
        return products.count == 1 ? "Open in \(products.first ?? "")" : "Open Records"
    }

    /// Why the chosen file couldn't be opened; nil when the user canceled.
    static func importFailureMessage(_ error: any Error) -> String? {
        if (error as? CocoaError)?.code == .userCancelled || Stopping.isStop(error) { return nil }
        return "The file couldn’t be opened. \(describe(error))"
    }

    private func handleImport(_ result: Result<URL, Error>) {
        let url: URL
        switch result {
        case .success(let chosen):
            url = chosen
        case .failure(let error):
            importMessage = Self.importFailureMessage(error)
            return
        }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let contents = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            importMessage = "Couldn’t read the file as text."
            return
        }
        importNote = nil
        let imported = LookupModel.parseImportedFile(contents)
        let serials = imported.serials
        guard !serials.isEmpty else {
            importMessage = "No serial numbers were found in the file. Expected one serial per line, or a CSV or tab-separated file with serials in the first column."
            return
        }
        if imported.skippedLines > 0 {
            importNote = imported.skippedLines == 1
                ? "1 line without a serial number was skipped."
                : "\(imported.skippedLines) lines without a serial number were skipped."
        }
        serialsText = serials.joined(separator: "\n")
        lookUp()
    }

    static func coverageSummary(_ info: ABMInfo) -> String {
        // A bulk lookup has no coverage to show: Apple offers no way to read
        // it for many devices, so it is fetched when a device is selected.
        guard info.coverageLoaded else { return "Select to load" }
        guard let coverage = info.coverage.first else { return "No coverage found" }
        let status = coverage.displayStatus
        guard let end = coverage.endDateTime else { return status }
        return status == "Expired"
            ? "Expired \(DateFormatting.dateOnly(end))"
            : "\(status) until \(DateFormatting.dateOnly(end))"
    }
}

// MARK: - Sorting

private extension FetchState {
    /// The text a cell shows, for a column to sort by. Sorting on the same
    /// string the eye reads is what makes the order explainable; rows with
    /// nothing to show carry the placeholder their cell draws, so they group
    /// together instead of scattering.
    func sortText(
        notConfigured: String = "—",
        notFound: String = "—",
        _ text: (Value) -> String
    ) -> String {
        switch self {
        case .pending: "…"
        case .notConfigured: notConfigured
        case .notFound: notFound
        case .failed: "Error"
        case .found(let value): text(value)
        }
    }
}

private extension DeviceReport {
    var abmStatusText: String {
        abm.sortText(notConfigured: "Not configured", notFound: "Not in organization") { info in
            if info.isReleased { return "Released" }
            // Case-insensitive, matching the status filter, so the cell and
            // the filter can never disagree about the same device.
            return info.device.status?.uppercased() == "ASSIGNED" ? "Assigned" : "Unassigned"
        }
    }

    var appleOrgText: String {
        abm.sortText { $0.orgName ?? "—" }
    }

    var mdmServerText: String {
        abm.sortText { $0.mdmServerName ?? ($0.isReleased ? "—" : $0.assignmentUnknown ? "Unknown" : "None") }
    }

    var migrationText: String {
        abm.sortText { info in
            let device = info.device
            if device.hasActiveMigration {
                let due = DateFormatting.short(device.mdmMigrationDeadlineDateTime)
                return due == "—" ? (device.mdmMigrationStatus?.capitalized ?? "In progress") : due
            }
            return device.migrationOutcome ?? "—"
        }
    }

    var coverageText: String {
        abm.sortText { ContentView.coverageSummary($0) }
    }

    var modelText: String {
        abm.sortText { $0.device.deviceModel ?? "—" }
    }

    var orderNumberText: String {
        abm.sortText { $0.device.orderNumber ?? "—" }
    }

    var purchaseSourceText: String {
        abm.sortText { $0.device.purchaseSourceType ?? "—" }
    }

    var dateAddedSortDate: Date { Self.sortDate(abm.value?.device.addedToOrgDateTime) }

    var mdmNameText: String {
        mdm.sortText(notConfigured: "Not configured", notFound: "No record") {
            $0.name ?? "Record #\($0.recordID)"
        }
    }

    var osVersionText: String {
        // String rather than a parsed version: KeyPathComparator compares
        // strings the way the Finder does, so 26.10 still follows 26.9.
        mdm.sortText { $0.osDisplay ?? "—" }
    }

    var enrollmentProfileText: String {
        mdm.sortText { $0.prestageReadError == nil ? $0.prestageName ?? "None" : "Couldn’t load" }
    }

    var locationText: String {
        mdm.sortText { $0.locationName ?? "None" }
    }

    var siteText: String {
        mdm.sortText { $0.siteName ?? "None" }
    }

    var departmentText: String {
        mdm.sortText { $0.department ?? "—" }
    }

    var buildingText: String {
        mdm.sortText { $0.building ?? "—" }
    }

    var roomText: String {
        mdm.sortText { $0.room ?? "—" }
    }

    var assetTagText: String {
        mdm.sortText { $0.assetTag ?? "—" }
    }

    var wifiMacText: String {
        abm.sortText { $0.device.wifiMacAddress ?? "—" }
    }

    var imeiText: String {
        abm.sortText { $0.device.imeiDisplay ?? "—" }
    }

    /// Sorting only; the cell resolves the display name through the model.
    var connectionText: String {
        mdm.value?.connectionID?.uuidString ?? "—"
    }

    var findingText: String {
        mdmVerdict?.summary ?? ""
    }

    var fileVaultText: String {
        mdm.sortText { $0.encryption?.displaySummary ?? "—" }
    }

    var passcodeText: String {
        mdm.sortText { ContentView.passcodeSummary($0) }
    }

    var managedText: String {
        mdm.sortText { $0.isManaged.map { $0 ? "Yes" : "No" } ?? "—" }
    }

    var supervisedText: String {
        mdm.sortText { $0.isSupervised.map { $0 ? "Yes" : "No" } ?? "—" }
    }

    var awaitingConfigurationText: String {
        mdm.sortText { $0.awaitingConfiguration.map { $0 ? "Yes" : "No" } ?? "—" }
    }

    var lockdownModeText: String {
        mdm.sortText { $0.lockdownModeEnabled.map { $0 ? "On" : "Off" } ?? "—" }
    }

    var complianceText: String {
        mdm.sortText { $0.complianceSummary ?? "—" }
    }

    var lastEnrolledSortDate: Date { Self.sortDate(mdm.value?.lastEnrolledDate) }
    var reportSortDate: Date { Self.sortDate(mdm.value?.reportDate) }
    var lastContactSortDate: Date { Self.sortDate(mdm.value?.lastContact) }
    var lastCheckInSortDate: Date { Self.sortDate(mdm.value?.lastContactTime) }
    var mdmProfileExpirationSortDate: Date { Self.sortDate(mdm.value?.mdmProfileExpiration) }

    /// Dates sort by value, not by the text shown, since a formatted date
    /// does not sort as a date. A missing one sorts oldest: a device that has
    /// never reported is the least recently seen, which is what someone
    /// sorting by that column is looking for.
    private static func sortDate(_ value: String?) -> Date {
        value.flatMap(DateFormatting.parseISO) ?? .distantPast
    }
}

// MARK: - Cells

/// A cell's read error: the word in the text color, the icon in orange,
/// the message on hover.
private struct ErrorCellLabel: View {
    let message: String

    var body: some View {
        if message == Stopping.sentence {
            // stopped by the user, not a failure
            Label("Stopped", systemImage: "stop.circle")
                .foregroundStyle(.secondary)
                .help(message)
        } else {
            Label {
                Text("Couldn’t load")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .help(message)
        }
    }
}

struct FetchText<Value: Sendable>: View {
    let state: FetchState<Value>
    let text: (Value) -> String

    var body: some View {
        switch state {
        case .pending:
            Text("…").foregroundStyle(.secondary).accessibilityLabel("Loading")
        case .notConfigured, .notFound:
            Text("—").foregroundStyle(.secondary).accessibilityLabel("None")
        case .failed(let message):
            ErrorCellLabel(message: message)
        case .found(let value):
            Text(text(value))
        }
    }
}

/// Device management service migration state. Blank for the common case of a
/// device that has never had one scheduled, so the column only draws attention
/// when there is something to act on.
struct MigrationCell: View {
    let state: FetchState<ABMInfo>

    var body: some View {
        switch state {
        case .pending:
            Text("…").foregroundStyle(.secondary).accessibilityLabel("Loading")
        case .notConfigured, .notFound:
            Text("—").foregroundStyle(.secondary).accessibilityLabel("None")
        case .failed(let message):
            ErrorCellLabel(message: message)
        case .found(let info):
            let device = info.device
            if device.hasActiveMigration {
                let due = DateFormatting.short(device.mdmMigrationDeadlineDateTime)
                StatusBadge(due == "—" ? (device.mdmMigrationStatus?.capitalized ?? "In progress") : "Due \(due)",
                            style: .attention)
                    .help("Migration \(device.mdmMigrationStatus?.lowercased() ?? "in progress"), due by this date.")
            } else if let outcome = device.migrationOutcome {
                Text(outcome)
                    .foregroundStyle(.secondary)
                    .help(outcome == "Migrated"
                          ? "The device migrated to its assigned service."
                          : "No migration is scheduled. Apple reports a canceled migration and an unsuccessful one the same way, so this covers both. The organization assignment is unaffected.")
            } else {
                Text("—").foregroundStyle(.secondary).accessibilityLabel("None")
            }
        }
    }
}

struct ABMStatusCell: View {
    let state: FetchState<ABMInfo>

    var body: some View {
        switch state {
        case .pending:
            ProgressView().accessibilityLabel("In progress").controlSize(.small)
        case .notConfigured:
            Text("Not configured").foregroundStyle(.secondary)
        case .notFound:
            StatusBadge("Not in organization", style: .failure)
        case .failed(let message):
            ErrorCellLabel(message: message)
        case .found(let info):
            if info.isReleased {
                StatusBadge("Released", style: .failure)
            } else if info.device.status?.uppercased() == "ASSIGNED" {
                StatusBadge("Assigned", style: .success)
            } else {
                StatusBadge("Unassigned", style: .attention)
            }
        }
    }
}

struct MDMStatusCell: View {
    let state: FetchState<ManagedDeviceInfo>

    var body: some View {
        switch state {
        case .pending:
            ProgressView().accessibilityLabel("In progress").controlSize(.small)
        case .notConfigured:
            Text("Not configured").foregroundStyle(.secondary)
        case .notFound:
            StatusBadge("No record", style: .failure)
        case .failed(let message):
            ErrorCellLabel(message: message)
        case .found(let info):
            // The record's name, plain: a found record is the normal case.
            Text(info.name ?? "Record #\(info.recordID)")
        }
    }
}

/// One device's verdict from a combined lookup: a finding in orange, the
/// neutral unverified badge in secondary, nothing when all is consistent.
private struct FindingCell: View {
    let report: DeviceReport

    var body: some View {
        if let verdict = report.mdmVerdict, let summary = verdict.summary {
            Label {
                Text(summary)
            } icon: {
                Image(systemName: verdict.isFinding ? "exclamationmark.triangle.fill" : "questionmark.circle")
                    .foregroundStyle(verdict.isFinding ? .orange : .secondary)
            }
            .help(summary)
        } else {
            Text(report.mdmVerdict == nil ? "—" : "")
        }
    }
}

/// The window's alert for an inspector action that failed (2.14.1).
private struct ActionFailureAlert: ViewModifier {
    @Bindable var model: LookupModel

    func body(content: Content) -> some View {
        content.alert(
            model.actionFailure?.title ?? "Action Failed",
            isPresented: Binding(get: { model.actionFailure != nil }, set: { if !$0 { model.actionFailure = nil } }),
            presenting: model.actionFailure
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
    }
}

/// A Demo Mode switch while the table is in use (`LookupModel.isBusy`) waits
/// in `DemoMode.pendingSwitch`: this says why and cancels it. Switching
/// empties the table, which a running lookup, refresh or action still writes to.
private struct DemoSwitchRefusal: ViewModifier {
    let demo: DemoMode

    func body(content: Content) -> some View {
        content.alert(
            LookupModel.demoSwitchBusyTitle,
            isPresented: Binding(get: { demo.pendingSwitch != nil }, set: { if !$0 { demo.cancelSwitch() } })
        ) {
            Button("OK", role: .cancel) { demo.cancelSwitch() }
        } message: {
            Text(LookupModel.demoSwitchBusyMessage)
        }
    }
}
