import Foundation
import JTKit

/// Which of the looked-up devices the table shows.
///
/// Every criterion lives in this one value so that the view can prune the
/// selection whenever any of them changes. Adding a criterion here cannot
/// miss that pruning, which is what keeps a hidden device from staying
/// selected and being acted on later.
///
/// Filtering only ever reads what a lookup already put in the report.
/// AppleCare coverage and software update status are deliberately absent:
/// neither is present for every row, so filtering on them would quietly
/// exclude devices whose value simply had not been fetched.
nonisolated struct DeviceFilters: Equatable {
    var kind: Kind = .all
    var appleBusiness: ABMStatus = .any
    /// The Apple organization a device was found in. Only offered when
    /// several were searched, since with one the answer is the same for
    /// every row.
    var appleOrg: Assignment = .any
    var mdmServer: Assignment = .any
    /// The device model, as the Apple organization names it. Keyed by the
    /// name itself: Apple reports no model identifier, and the name is the
    /// value being asked about.
    var model: Assignment = .any
    /// The Apple order a device came in on, and where it was bought. Keyed
    /// by the value itself, like the model.
    var orderNumber: Assignment = .any
    var purchaseSource: Assignment = .any
    var prestage: Assignment = .any
    var site: Assignment = .any
    /// The connection a device's working record is on. Only offered when
    /// several were searched, like the Apple organization.
    var mdmConnection: Assignment = .any
    /// Department and building carry the resolved name as their key, like
    /// the model: the record's identifiers were already traded for names
    /// when the lookup resolved them.
    var department: Assignment = .any
    var building: Assignment = .any
    /// The asset tag, keyed by the tag itself. None finds untagged devices.
    var assetTag: Assignment = .any
    var osVersion: Assignment = .any
    /// Intune's compliance verdict, keyed by the summary the column shows.
    /// A picker rather than an issue toggle, because the states are not a
    /// pair: In grace period is neither compliant nor a failure.
    var compliance: Assignment = .any
    var lastEnrollment: DateWindow = .any
    var lastInventory: DateWindow = .any
    var lastContact: DateWindow = .any
    /// When the device was added to its Apple organization — the one date
    /// filter on the Apple side.
    var dateAdded: DateWindow = .any
    /// Applied together: a device must satisfy all of them.
    var issues: Set<Issue> = []

    var isActive: Bool { self != DeviceFilters() }

    /// How many criteria are set, for the button label.
    var activeCount: Int {
        var count = issues.count
        if kind != .all { count += 1 }
        if appleBusiness != .any { count += 1 }
        if appleOrg != .any { count += 1 }
        if mdmServer != .any { count += 1 }
        if mdmConnection != .any { count += 1 }
        if model != .any { count += 1 }
        if orderNumber != .any { count += 1 }
        if purchaseSource != .any { count += 1 }
        if prestage != .any { count += 1 }
        if site != .any { count += 1 }
        if department != .any { count += 1 }
        if building != .any { count += 1 }
        if assetTag != .any { count += 1 }
        if osVersion != .any { count += 1 }
        if compliance != .any { count += 1 }
        if lastEnrollment != .any { count += 1 }
        if lastInventory != .any { count += 1 }
        if lastContact != .any { count += 1 }
        if dateAdded != .any { count += 1 }
        return count
    }

    func matches(_ report: DeviceReport) -> Bool {
        kind.matches(report)
            && appleBusiness.matches(report)
            && appleOrg.matches(report.abm.value?.orgID?.uuidString, hasRecord: report.abm.value != nil)
            // an unknown assignment is neither None nor a server
            && mdmServer.matches(report.abm.value?.mdmServerID,
                                 hasRecord: report.abm.value.map { !$0.assignmentUnknown } ?? false)
            && mdmConnection.matches(report.mdm.value?.connectionID?.uuidString, hasRecord: report.mdm.value != nil)
            && model.matches(report.abm.value?.device.deviceModel, hasRecord: report.abm.value != nil)
            && orderNumber.matches(report.abm.value?.device.orderNumber, hasRecord: report.abm.value != nil)
            && purchaseSource.matches(report.abm.value?.device.purchaseSourceType, hasRecord: report.abm.value != nil)
            && dateAdded.matches(report.abm.value?.device.addedToOrgDateTime, hasRecord: report.abm.value != nil)
            // an unreadable scope is unknown: neither None nor a PreStage
            && prestage.matches(report.mdm.value?.prestageID,
                                hasRecord: report.mdm.value != nil && report.mdm.value?.prestageReadError == nil)
            && site.matches(report.mdm.value?.groupingID, hasRecord: report.mdm.value != nil)
            && department.matches(report.mdm.value?.department, hasRecord: report.mdm.value != nil)
            && building.matches(report.mdm.value?.building, hasRecord: report.mdm.value != nil)
            && assetTag.matches(report.mdm.value?.assetTag, hasRecord: report.mdm.value != nil)
            && osVersion.matches(report.mdm.value?.osVersion, hasRecord: report.mdm.value != nil)
            && compliance.matches(report.mdm.value?.complianceSummary, hasRecord: report.mdm.value != nil)
            && lastEnrollment.matches(report.mdm.value?.lastEnrolledDate, hasRecord: report.mdm.value != nil)
            && lastInventory.matches(report.mdm.value?.reportDate, hasRecord: report.mdm.value != nil)
            && lastContact.matches(report.mdm.value?.lastContact, hasRecord: report.mdm.value != nil)
            && issues.allSatisfy { $0.matches(report) }
    }

    // MARK: Criteria

    nonisolated enum Kind: String, CaseIterable, Identifiable, Equatable {
        case all = "All"
        case computers = "Computers"
        case mobileDevices = "Mobile Devices"

        var id: String { rawValue }

        func matches(_ report: DeviceReport) -> Bool {
            switch self {
            case .all: true
            case .computers: report.deviceKind == .computer
            case .mobileDevices: report.deviceKind == .mobileDevice
            }
        }
    }

    nonisolated enum ABMStatus: String, CaseIterable, Identifiable, Equatable {
        case any = "Any"
        case assigned = "Assigned"
        case unassigned = "Unassigned"
        case released = "Released"
        case notInOrganization = "Not in organization"

        var id: String { rawValue }

        func matches(_ report: DeviceReport) -> Bool {
            switch self {
            case .any:
                return true
            case .notInOrganization:
                if case .notFound = report.abm { return true }
                return false
            case .assigned, .unassigned, .released:
                guard let info = report.abm.value else { return false }
                switch self {
                case .released: return info.isReleased
                case .assigned: return !info.isReleased && info.device.status?.uppercased() == "ASSIGNED"
                default: return !info.isReleased && info.device.status?.uppercased() != "ASSIGNED"
                }
            }
        }
    }

    /// A filter on something a device either has, does not have, or has a
    /// particular one of: an MDM server, a PreStage, a site.
    nonisolated enum Assignment: Hashable {
        case any
        /// Explicitly without one. Devices with no record at all do not match,
        /// since nothing is known about them either way.
        case none
        case id(String)

        func matches(_ value: String?, hasRecord: Bool) -> Bool {
            switch self {
            case .any: true
            // An empty string counts as none: some APIs report an absent
            // value that way, and the option counting already files those
            // under None, so matching must agree with the count shown.
            case .none: hasRecord && (value?.isEmpty ?? true)
            case .id(let wanted): value == wanted
            }
        }
    }

    /// How long ago a date was, as the presets a fleet is usually asked
    /// about: what checked in today, what has been quiet a while.
    ///
    /// The windows overlap deliberately. "Less than 7 days ago" includes
    /// today, because a device that reported this morning also reported this
    /// week, and asking for one rarely means excluding the other.
    nonisolated enum DateWindow: String, CaseIterable, Identifiable, Equatable {
        case any = "Any"
        case today = "Today"
        case sevenDays = "Less than 7 days ago"
        case thirtyDays = "Less than 30 days ago"
        case overThirtyDays = "More than 30 days ago"
        case overNinetyDays = "More than 90 days ago"
        /// Has a record, but no date in this field at all.
        case never = "Never"

        var id: String { rawValue }

        func matches(_ value: String?, hasRecord: Bool) -> Bool {
            if self == .any { return true }
            guard hasRecord else { return false }
            return contains(value.flatMap(DateFormatting.parseISO))
        }

        /// Whether an already-parsed date falls in this window. Taken parsed
        /// so that counting every window over every device costs one parse
        /// per date rather than one per window.
        ///
        /// A date that was absent or unreadable counts as never, not as a
        /// match for every window, so one odd value cannot land in two
        /// buckets at once.
        func contains(_ date: Date?) -> Bool {
            guard let date else { return self == .never }
            switch self {
            case .any: return true
            case .never: return false
            case .today: return Calendar.current.isDateInToday(date)
            case .sevenDays: return Self.days(since: date) < 7
            case .thirtyDays: return Self.days(since: date) < 30
            case .overThirtyDays: return Self.days(since: date) >= 30
            case .overNinetyDays: return Self.days(since: date) >= 90
            }
        }

        /// Whole days between a date and now. A date in the future counts as
        /// zero days old: Jamf occasionally reports one, and it belongs with
        /// the recent devices rather than the quiet ones.
        private static func days(since date: Date) -> Int {
            max(0, Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0)
        }
    }

    /// Conditions worth singling out, each phrased as a problem to look for.
    nonisolated enum Issue: String, CaseIterable, Identifiable, Equatable {
        case mdmProfileExpired
        case appleBusinessOnly
        case mdmOnly
        case migrationInProgress
        case fileVaultOff
        case noPasscode
        case notManaged
        case notSupervised
        /// Jamf Pro 11.32: waiting in Setup Assistant for its configuration.
        case awaitingConfiguration
        /// Jamf Pro 11.32: Lockdown Mode on.
        case lockdownMode
        case notADEEnrolled
        case unassignedWithRecord
        /// Apple or the MDM couldn't read the device.
        case readFailed
        case multipleMDMRecords
        case assignedElsewhere
        case staleMDMRecord

        var id: String { rawValue }

        /// - Parameter mdmLabel: the MDM side as the scope names it: the
        ///   product with one connection, "MDM" across several.
        func label(mdmLabel: String = MDMProduct.jamfPro.label) -> String {
            switch self {
            case .mdmProfileExpired: "MDM profile expired"
            case .appleBusinessOnly: "No \(mdmLabel) record"
            case .mdmOnly: "Not in an Apple organization"
            case .migrationInProgress: "Migration in progress"
            case .fileVaultOff: "FileVault not enabled"
            case .noPasscode: "No passcode set"
            case .notManaged: "No longer managed"
            case .notSupervised: "Not supervised"
            case .awaitingConfiguration: "Waiting in Setup Assistant"
            case .lockdownMode: "Lockdown Mode on"
            case .notADEEnrolled: "Not enrolled through ADE"
            case .unassignedWithRecord: "Has a record, unassigned in Apple"
            case .readFailed: "Couldn’t be read"
            case .multipleMDMRecords: "More than one MDM record"
            case .assignedElsewhere: "Record not on the assigned connection"
            case .staleMDMRecord: "Stale record elsewhere"
            }
        }

        func matches(_ report: DeviceReport) -> Bool {
            switch self {
            case .mdmProfileExpired:
                guard let expiry = report.mdm.value?.mdmProfileExpiration,
                      let date = DateFormatting.parseISO(expiry) else { return false }
                return date < Date()
            case .appleBusinessOnly:
                // Both sides must have answered: a lookup still running, or one
                // that failed, says nothing about whether the device is missing.
                guard report.abm.value != nil else { return false }
                if case .notFound = report.mdm { return true }
                return false
            case .mdmOnly:
                guard report.mdm.value != nil else { return false }
                if case .notFound = report.abm { return true }
                return false
            case .migrationInProgress:
                return report.abm.value?.device.hasActiveMigration == true
            case .fileVaultOff:
                // Computers only: Intune reports an encryption flag for
                // mobile devices too, and those are not FileVault.
                return report.deviceKind == .computer
                    && report.mdm.value?.encryption?.isEncrypted == false
            case .noPasscode:
                return report.mdm.value?.security?.passcodePresent == false
            case .notManaged:
                // A record whose device has stopped being managed: retired on
                // Intune, or unmanaged on Jamf School. False only, so a
                // product that reports nothing matches nothing.
                return report.mdm.value?.isManaged == false
            case .notSupervised:
                return report.mdm.value?.isSupervised == false
            case .awaitingConfiguration:
                // True only: Jamf's null is unknown, never "not waiting".
                return report.mdm.value?.awaitingConfiguration == true
            case .lockdownMode:
                return report.mdm.value?.lockdownModeEnabled == true
            case .notADEEnrolled:
                // Any record that reached its MDM outside Automated Device
                // Enrollment. False only: a record reporting no method says
                // nothing either way.
                return report.hasNonADERecord
            case .unassignedWithRecord:
                // In an Apple organization, assigned to no service — or
                // released from it — yet holding an MDM record. Computed
                // from the report itself so it works in any scope.
                guard let abm = report.abm.value, report.mdm.value != nil else { return false }
                return abm.isReleased || (abm.mdmServerID == nil && !abm.assignmentUnknown)
            case .readFailed:
                return report.readFailed
            case .multipleMDMRecords:
                return !report.otherRecords.isEmpty
            case .assignedElsewhere:
                if case .assignedElsewhere = report.mdmVerdict { return true }
                return false
            case .staleMDMRecord:
                if case .staleElsewhere = report.mdmVerdict { return true }
                return false
            }
        }
    }
}

/// What the devices currently in the list can be filtered by.
///
/// Options come from the loaded devices rather than from the server, so the
/// menu never offers a PreStage, site or server that nothing in the list
/// uses: a lookup of twenty Macs should not present every iPad PreStage on
/// the instance. Criteria that cannot apply are left out entirely, and ones
/// that would match nothing are shown with a count of zero rather than
/// silently emptying the table.
///
/// Always built from every loaded device, never from the filtered subset, so
/// the menu does not shift underneath a filter as it is applied.
nonisolated struct FilterOptions {
    nonisolated struct Option: Identifiable, Hashable {
        let id: String
        let name: String
        let count: Int
    }

    /// A date window with how many devices fall in it.
    nonisolated struct WindowCount: Identifiable, Hashable {
        let window: DeviceFilters.DateWindow
        let count: Int
        var id: String { window.rawValue }
    }

    /// Apple organizations the loaded devices were found in.
    var appleOrgs: [Option] = []
    var servers: [Option] = []
    /// Connections holding the working records, combined lookups only.
    var mdmConnections: [Option] = []
    /// Device models, orders and purchase sources, as the Apple organization
    /// reports them.
    var models: [Option] = []
    var orderNumbers: [Option] = []
    var purchaseSources: [Option] = []
    var prestages: [Option] = []
    var sites: [Option] = []
    /// Departments and buildings, keyed by name like the models.
    var departments: [Option] = []
    var buildings: [Option] = []
    /// Asset tags, keyed by the tag itself.
    var assetTags: [Option] = []
    /// Installed OS versions. Unlike coverage or update state, these come
    /// with the lookup rather than per device, so they can be filtered on.
    var osVersions: [Option] = []
    /// Intune's compliance states, keyed by the summary the column shows.
    var compliance: [Option] = []
    /// Whether any device has a record but no value, so None is worth offering.
    var serverNone = 0
    var orderNumberNone = 0
    var prestageNone = 0
    var siteNone = 0
    var departmentNone = 0
    var buildingNone = 0
    var assetTagNone = 0
    var osVersionNone = 0
    /// Date windows per field, empty when no loaded device reports that
    /// date — which is how Jamf School, having only a check-in, ends up
    /// offering only the one picker.
    var lastEnrollment: [WindowCount] = []
    var lastInventory: [WindowCount] = []
    var lastContact: [WindowCount] = []
    var dateAdded: [WindowCount] = []
    var statuses: [(status: DeviceFilters.ABMStatus, count: Int)] = []
    var issues: [(issue: DeviceFilters.Issue, count: Int)] = []
    var hasComputers = false
    var hasMobileDevices = false

    var showAppleBusiness: Bool { !statuses.isEmpty }
    /// Only worth a picker when the devices came from more than one.
    var showAppleOrgs: Bool { appleOrgs.count > 1 }
    var showMDMConnections: Bool { mdmConnections.count > 1 }
    var showServers: Bool { !servers.isEmpty || serverNone > 0 }
    var showModels: Bool { !models.isEmpty }
    var showOrderNumbers: Bool { !orderNumbers.isEmpty }
    var showPurchaseSources: Bool { !purchaseSources.isEmpty }
    var showPrestages: Bool { !prestages.isEmpty || prestageNone > 0 }
    var showSites: Bool { !sites.isEmpty || siteNone > 0 }
    /// Only when some device has one: an account that cannot read the name
    /// lists reports every device as None, and a picker offering nothing but
    /// None answers no question.
    var showDepartments: Bool { !departments.isEmpty }
    var showBuildings: Bool { !buildings.isEmpty }
    /// Like the departments: a fleet with no tags gets no picker, since one
    /// offering nothing but None answers no question.
    var showAssetTags: Bool { !assetTags.isEmpty }
    var showOSVersions: Bool { !osVersions.isEmpty || osVersionNone > 0 }
    var showCompliance: Bool { !compliance.isEmpty }
    var showDates: Bool {
        !lastEnrollment.isEmpty || !lastInventory.isEmpty || !lastContact.isEmpty || !dateAdded.isEmpty
    }

    init(
        reports: [DeviceReport],
        capabilities: MDMCapabilities = MDMProduct.jamfPro.capabilities,
        connectionNames: [UUID: String] = [:],
        combinedLookup: Bool = false
    ) {
        var appleOrgCounts: [String: (name: String, count: Int)] = [:]
        var serverCounts: [String: (name: String, count: Int)] = [:]
        var connectionCounts: [String: (name: String, count: Int)] = [:]
        var modelCounts: [String: (name: String, count: Int)] = [:]
        var orderCounts: [String: (name: String, count: Int)] = [:]
        var purchaseCounts: [String: (name: String, count: Int)] = [:]
        var prestageCounts: [String: (name: String, count: Int)] = [:]
        var siteCounts: [String: (name: String, count: Int)] = [:]
        var departmentCounts: [String: (name: String, count: Int)] = [:]
        var buildingCounts: [String: (name: String, count: Int)] = [:]
        var assetTagCounts: [String: (name: String, count: Int)] = [:]
        var osCounts: [String: (name: String, count: Int)] = [:]
        var complianceCounts: [String: (name: String, count: Int)] = [:]
        // Windows overlap, so a date is tested against each of them rather
        // than assigned to one bucket. Parsed once per date to keep that from
        // costing a parse per window.
        let windows = DeviceFilters.DateWindow.allCases.filter { $0 != .any }
        var enrollmentCounts = [Int](repeating: 0, count: windows.count)
        var inventoryCounts = enrollmentCounts
        var contactCounts = enrollmentCounts
        var dateAddedCounts = enrollmentCounts
        var hasEnrollment = false
        var hasInventory = false
        var hasContact = false
        var hasDateAdded = false

        for report in reports {
            switch report.deviceKind {
            case .computer: hasComputers = true
            case .mobileDevice: hasMobileDevices = true
            case nil: break
            }
            if let abm = report.abm.value {
                if let id = abm.orgID?.uuidString {
                    let name = abm.orgName ?? id
                    appleOrgCounts[id] = (name, (appleOrgCounts[id]?.count ?? 0) + 1)
                }
                if let id = abm.mdmServerID {
                    let name = abm.mdmServerName ?? id
                    serverCounts[id] = (name, (serverCounts[id]?.count ?? 0) + 1)
                } else if !abm.assignmentUnknown {
                    serverNone += 1
                }
                // No None entry: an Apple record without a model is a wire
                // gap, not an assignment a fleet is managed by. An order
                // number can genuinely be absent — a device added with Apple
                // Configurator has none — so there None means something.
                if let name = abm.device.deviceModel, !name.isEmpty {
                    modelCounts[name] = (name, (modelCounts[name]?.count ?? 0) + 1)
                }
                if let name = abm.device.orderNumber, !name.isEmpty {
                    orderCounts[name] = (name, (orderCounts[name]?.count ?? 0) + 1)
                } else {
                    orderNumberNone += 1
                }
                if let name = abm.device.purchaseSourceType, !name.isEmpty {
                    purchaseCounts[name] = (name, (purchaseCounts[name]?.count ?? 0) + 1)
                }
                let added = abm.device.addedToOrgDateTime.flatMap(DateFormatting.parseISO)
                hasDateAdded = hasDateAdded || added != nil
                for (index, window) in windows.enumerated() where window.contains(added) {
                    dateAddedCounts[index] += 1
                }
            }
            if let mdm = report.mdm.value {
                if let id = mdm.connectionID {
                    let name = connectionNames[id] ?? id.uuidString
                    connectionCounts[id.uuidString] = (name, (connectionCounts[id.uuidString]?.count ?? 0) + 1)
                }
                if let id = mdm.prestageID {
                    let name = mdm.prestageName ?? id
                    prestageCounts[id] = (name, (prestageCounts[id]?.count ?? 0) + 1)
                } else if mdm.prestageReadError == nil {
                    prestageNone += 1
                }
                if let id = mdm.groupingID {
                    let name = mdm.locationName ?? mdm.siteName ?? id
                    siteCounts[id] = (name, (siteCounts[id]?.count ?? 0) + 1)
                } else {
                    siteNone += 1
                }
                if let name = mdm.department, !name.isEmpty {
                    departmentCounts[name] = (name, (departmentCounts[name]?.count ?? 0) + 1)
                } else {
                    departmentNone += 1
                }
                if let name = mdm.building, !name.isEmpty {
                    buildingCounts[name] = (name, (buildingCounts[name]?.count ?? 0) + 1)
                } else {
                    buildingNone += 1
                }
                if let tag = mdm.assetTag, !tag.isEmpty {
                    assetTagCounts[tag] = (tag, (assetTagCounts[tag]?.count ?? 0) + 1)
                } else {
                    assetTagNone += 1
                }
                if let summary = mdm.complianceSummary, !summary.isEmpty {
                    complianceCounts[summary] = (summary, (complianceCounts[summary]?.count ?? 0) + 1)
                }
                // Grouped by version rather than by the displayed string, so
                // a Mac and an iPad on the same release fall together.
                if let version = mdm.osVersion, !version.isEmpty {
                    osCounts[version] = (version, (osCounts[version]?.count ?? 0) + 1)
                } else {
                    osVersionNone += 1
                }
                let enrollment = mdm.lastEnrolledDate.flatMap(DateFormatting.parseISO)
                let inventory = mdm.reportDate.flatMap(DateFormatting.parseISO)
                let contact = mdm.lastContact.flatMap(DateFormatting.parseISO)
                hasEnrollment = hasEnrollment || enrollment != nil
                hasInventory = hasInventory || inventory != nil
                hasContact = hasContact || contact != nil
                for (index, window) in windows.enumerated() {
                    if window.contains(enrollment) { enrollmentCounts[index] += 1 }
                    if window.contains(inventory) { inventoryCounts[index] += 1 }
                    if window.contains(contact) { contactCounts[index] += 1 }
                }
            }
        }

        func sorted(_ counts: [String: (name: String, count: Int)]) -> [Option] {
            counts
                .map { Option(id: $0.key, name: $0.value.name, count: $0.value.count) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        appleOrgs = sorted(appleOrgCounts)
        servers = sorted(serverCounts)
        mdmConnections = sorted(connectionCounts)
        models = sorted(modelCounts)
        orderNumbers = sorted(orderCounts)
        purchaseSources = sorted(purchaseCounts)
        // localizedStandardCompare compares numerically, so 26.10 follows
        // 26.9 rather than preceding it.
        osVersions = sorted(osCounts)
        prestages = sorted(prestageCounts)
        sites = sorted(siteCounts)
        departments = sorted(departmentCounts)
        buildings = sorted(buildingCounts)
        assetTags = sorted(assetTagCounts)
        compliance = sorted(complianceCounts)

        func windowOptions(_ counts: [Int], reported: Bool) -> [WindowCount] {
            guard reported else { return [] }
            return zip(windows, counts).map { WindowCount(window: $0, count: $1) }
        }
        lastEnrollment = windowOptions(enrollmentCounts, reported: hasEnrollment)
        lastInventory = windowOptions(inventoryCounts, reported: hasInventory)
        lastContact = windowOptions(contactCounts, reported: hasContact)
        dateAdded = windowOptions(dateAddedCounts, reported: hasDateAdded)

        // Only statuses some device is actually in.
        statuses = DeviceFilters.ABMStatus.allCases
            .filter { $0 != .any }
            .map { status in
                (status, reports.count { status.matches($0) })
            }
            .filter { $0.1 > 0 }

        // Issues that could apply to this mix of devices, with how many match.
        //
        // A criterion the connection has no source for is left out entirely
        // rather than offered with a count of zero: on Jamf School, filtering
        // for an expired MDM profile would hide every device, having read no
        // expiry for any of them. Passcode state is excluded there for the
        // same reason the coverage and update columns are: Jamf School
        // reports it per device, so a lookup has it for none of them yet.
        issues = DeviceFilters.Issue.allCases
            .filter { issue in
                switch issue {
                case .fileVaultOff: hasComputers && capabilities.contains(.fileVault)
                case .noPasscode: hasMobileDevices && capabilities.contains(.passcodeState)
                case .mdmProfileExpired: capabilities.contains(.mdmProfileExpiry)
                case .notManaged, .notSupervised: capabilities.contains(.managementState)
                case .awaitingConfiguration: capabilities.contains(.setupState)
                case .lockdownMode: capabilities.contains(.lockdownMode)
                // Verdict-backed, so they exist only when connections were
                // compared; offering them after a single-connection lookup
                // would hide every device.
                case .assignedElsewhere, .staleMDMRecord: combinedLookup
                // also one connection holding the serial twice (JTKit 2.1.0)
                case .multipleMDMRecords: combinedLookup || reports.contains { !$0.otherRecords.isEmpty }
                default: true
                }
            }
            .map { issue in (issue, reports.count { issue.matches($0) }) }
    }
}

extension ManagedDeviceInfo {
    /// The installed OS as the connected product reports it: a version and
    /// build from Jamf Pro, or a named OS and version from Jamf School, which
    /// reports no build. Each keeps what its product knows rather than being
    /// trimmed to a common shape.
    var osDisplay: String? {
        guard let osVersion, !osVersion.isEmpty else { return nil }
        if let osBuild, !osBuild.isEmpty { return "\(osVersion) (\(osBuild))" }
        if let osName, !osName.isEmpty { return "\(osName) \(osVersion)" }
        return osVersion
    }

    /// Site ID with Jamf Pro's "no site" sentinel treated as absent, so the
    /// filter can offer None alongside the real sites.
    var normalizedSiteID: String? {
        guard let siteID, siteID != "-1" else { return nil }
        return siteID
    }

    /// What the record is grouped under: a Jamf Pro site or a Jamf School
    /// location. One filter covers both, since a record only ever has one of
    /// them and the question being asked is the same.
    var groupingID: String? {
        locationID ?? normalizedSiteID
    }
}

/// The toolbar's search: part of a serial number, device name or asset tag,
/// ignoring case and diacritics. Applied with the filters, so what an action
/// can reach is always what the table shows.
nonisolated enum DeviceSearch {
    static func matches(_ report: DeviceReport, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        // the working record first; another connection's record too, where its
        // name or tag is the one someone remembers
        let fields = [report.serial, report.mdm.value?.name, report.mdm.value?.assetTag]
            + report.otherRecords.flatMap { [$0.name, $0.assetTag] }
        return fields.compactMap { $0 }.contains { $0.localizedStandardContains(query) }
    }
}

/// Which rows the table shows, and which of them a selection reaches: one
/// place for the rule that nothing hidden, by a filter or the search, is
/// ever acted on.
nonisolated enum ResultRows {
    static func visible(_ reports: [DeviceReport], filters: DeviceFilters, search: String) -> [DeviceReport] {
        reports.filter { filters.matches($0) && DeviceSearch.matches($0, query: search) }
    }

    /// The selected rows that are visible, in the list's order: what the
    /// inspector, the Device menu and every action get.
    static func selected(_ visible: [DeviceReport], selection: Set<DeviceReport.ID>) -> [DeviceReport] {
        visible.filter { selection.contains($0.id) }
    }

    /// The selection without the rows a filter or the search has hidden.
    static func pruned(_ selection: Set<DeviceReport.ID>, visible: [DeviceReport]) -> Set<DeviceReport.ID> {
        selection.intersection(Set(visible.map(\.id)))
    }
}
