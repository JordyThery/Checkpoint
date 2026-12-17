import Foundation

// The device record Checkpoint works in, and the value types it is built
// from. Product-neutral on purpose: each client maps its own API onto these,
// so a new product is a client and a capability set rather than a second
// shape for every view to handle. Fields only one product reports are
// optional and say so.

nonisolated enum DeviceKind: String, Sendable {
    case computer
    case mobileDevice
}

/// A record's identity: the connection it came from and its ID there.
/// Record IDs are unique per connection only (two Jamf Pro servers can both
/// have record 7), so neither alone tells two records apart.
nonisolated struct RecordKey: Hashable, Sendable {
    var connectionID: UUID?
    var recordID: String
}

struct ManagedDeviceInfo: Sendable {
    /// The record's identifier in the product it came from: a Jamf Pro
    /// computer or mobile device ID, a Jamf School UDID, or an Intune managed
    /// device ID. Opaque here — only that product's client interprets it.
    var recordID: String
    /// The record's identity across connections (see `RecordKey`).
    var key: RecordKey { RecordKey(connectionID: connectionID, recordID: recordID) }
    /// The configured connection the record came from, which is what routes
    /// an action on it back to the right server. For a record from Apple's
    /// built-in device management this is the Apple organization's ID, and
    /// `managedByApple` says so.
    var connectionID: UUID?
    /// True for a record from Apple's built-in device management. It takes
    /// device commands through Apple Business (2.13.0: `AppleCommands`) and
    /// the Apple actions, but no record changes and no removal: there is no
    /// MDM record to change.
    var managedByApple: Bool = false
    var kind: DeviceKind
    var udid: String?
    /// UUID used by the modern /v2/mdm/commands endpoint.
    var managementID: String?
    var name: String?
    var siteID: String?
    var siteName: String?
    /// Jamf Pro only: the device's user and location assignment, with the
    /// department and building already resolved to names. Only the assignment
    /// is read — the user attached to it is not shown or recorded.
    var department: String?
    var building: String?
    var room: String?
    /// The administrator-entered asset tag. Jamf Pro and Jamf School report
    /// one; Intune's API has no such field.
    var assetTag: String?
    /// Whether this record was created by Automated Device Enrollment, and
    /// the method's name as the product words it. A record keeps the method
    /// it enrolled with, so this says how the record got there — whether the
    /// device is still there is what the activity fields say.
    var enrolledViaADE: Bool?
    var enrollmentMethod: String?
    /// Encryption state, from the inventory record rather than the
    /// recovery-key endpoint, so an ordinary lookup can show it. FileVault on
    /// the computers Jamf Pro reports it for; Intune fills only the flag, for
    /// every device kind, which the state reads as its fallback.
    var encryption: DiskEncryptionState?
    /// Passcode and encryption state (mobile devices).
    var security: MobileSecurityState?
    /// The installed OS, from inventory. Also what distinguishes an enforced
    /// update the device already has from one it still owes.
    var osVersion: String?
    /// Jamf Pro only; Jamf School reports no build.
    var osBuild: String?
    /// Jamf School and Intune, which name the OS instead of reporting a build.
    var osName: String?
    var lastEnrolledDate: String?
    var reportDate: String?
    /// Last check-in (Jamf binary; computers only).
    var lastContactTime: String?
    /// Last Contact inventory attribute (Jamf Pro 11.30+, both kinds).
    var lastContact: String?
    var mdmProfileExpiration: String?
    var prestageID: String?
    var prestageName: String?
    var webURL: URL?
    /// Jamf School only: the location the record belongs to, which is that
    /// product's equivalent of a site.
    var locationID: String?
    var locationName: String?
    /// Whether the device is still managed and supervised. The findings
    /// read the managed state as evidence of a stale record.
    var isManaged: Bool?
    var isSupervised: Bool?
    /// Intune only: the device's compliance verdict, already worded for
    /// display. No other product evaluates compliance.
    var complianceSummary: String?
    /// Jamf Pro only (11.32 and later), nil when Jamf answers null or
    /// nothing, which is unknown and never false. Waiting in Setup Assistant
    /// for its configuration (both kinds); Lockdown Mode on (both kinds);
    /// Return to Service on (iPhone and iPad).
    var awaitingConfiguration: Bool?
    var lockdownModeEnabled: Bool?
    var returnToServiceEnabled: Bool?
    /// Jamf Pro mobile devices (2.13.0): in Lost Mode; nil when Jamf doesn't
    /// say, which is unknown, never off. The location is never read.
    var lostModeEnabled: Bool?
    /// Jamf Pro: why the PreStage scope couldn't be read. The PreStage is
    /// then unknown, never "None".
    var prestageReadError: String?
}

/// A Mac's FileVault state, as reported by inventory.
struct DiskEncryptionState: Sendable {
    /// Jamf Pro's `fileVault2Enabled` flag. Not trustworthy on its own: it
    /// reports false for Macs encrypted by the user rather than through Jamf
    /// Pro, even with the boot partition fully encrypted and a valid key
    /// escrowed. Kept only as a fallback for when the partition state is
    /// missing or unknown.
    let fileVaultEnabled: Bool?
    /// Boot partition state, e.g. ENCRYPTED, ENCRYPTING or RESTART_NEEDED.
    /// This is the authoritative signal.
    let bootPartitionState: String?
    let bootPartitionPercent: Int?
    /// Jamf Pro's assessment of the escrowed personal key, e.g. VALID.
    let recoveryKeyValidity: String?
    /// Jamf Pro's "FileVault 2 Status" from the OPERATING_SYSTEM section,
    /// e.g. ALL_ENCRYPTED. Read before the flag when the partition state is
    /// missing or unknown: unlike the flag, it reports Macs the user
    /// encrypted.
    var fileVault2Status: String? = nil

    nonisolated enum Status: Sendable {
        case enabled
        case notEnabled
        /// Encrypting, decrypting, or waiting for a restart.
        case inProgress
        case ineligible
        case unknown
    }

    var status: Status {
        switch bootPartitionState {
        case "ENCRYPTED": return .enabled
        case "UNENCRYPTED", "DECRYPTED": return .notEnabled
        case "INELIGIBLE": return .ineligible
        case "ENCRYPTING", "DECRYPTING", "OPTIMIZING", "RESTART_NEEDED",
             "ENCRYPTING_PAUSED", "DECRYPTING_PAUSED": return .inProgress
        default:
            // UNKNOWN or absent: Jamf Pro's FileVault 2 Status, then the flag.
            // SOME_ENCRYPTED doesn't say whether the boot volume is, so it
            // settles nothing.
            switch fileVault2Status {
            case "ALL_ENCRYPTED", "BOOT_ENCRYPTED": return .enabled
            case "NOT_ENCRYPTED": return .notEnabled
            case "NOT_APPLICABLE": return .ineligible
            default: break
            }
            return switch fileVaultEnabled {
            case true: .enabled
            case false: .notEnabled
            default: .unknown
            }
        }
    }

    /// Whether FileVault is on, so far as can be told. Nil while in progress
    /// or unknown, which callers should treat as "do not disable anything".
    var isEncrypted: Bool? {
        switch status {
        case .enabled: true
        case .notEnabled, .ineligible: false
        case .inProgress, .unknown: nil
        }
    }

    var displaySummary: String {
        switch status {
        case .enabled: return "Enabled"
        case .notEnabled: return "Not enabled"
        case .ineligible: return "Ineligible"
        case .unknown: return "—"
        case .inProgress:
            // The state is the whole story here, e.g. Encrypting 42%.
            guard let state = bootPartitionState.map(DisplayText.sentenceCase) else { return "In progress" }
            guard let percent = bootPartitionPercent,
                  state.hasSuffix("ing") || state.hasSuffix("paused") else { return state }
            return "\(state) \(percent)%"
        }
    }

    /// Key validity only means something once the disk is encrypted: an
    /// unencrypted Mac reports UNKNOWN, which would read as a problem.
    var keyValidityWarning: String? {
        guard status == .enabled,
              let validity = recoveryKeyValidity,
              !["VALID", "NOT_APPLICABLE"].contains(validity) else { return nil }
        return "Recovery key \(validity.lowercased())"
    }
}

/// A mobile device's passcode and encryption state.
struct MobileSecurityState: Sendable {
    let passcodePresent: Bool?
    /// Compliant with Jamf Pro's own requirements.
    let passcodeCompliant: Bool?
    /// Compliant with the passcode profile scoped to the device.
    let passcodeCompliantWithProfile: Bool?
}
