import Foundation
import JTKit

// Checkpoint's saved connections in JTKit's shared list: the Apple
// organizations (`abmOrgs`) and the MDM connections (`jamfServers`) stay in
// their own UserDefaults keys and format (stored data: never rename), and
// are shown as one list.

/// Where Checkpoint keeps secrets: one Keychain service, one account per
/// connection.
nonisolated enum CheckpointSecrets {
    /// The pre-rename service name. Changing it would orphan every saved secret.
    static let service = "DeviceStatus.secrets"

    /// No accessibility or label is set, so existing items keep matching.
    static let keychain: any SecretStore = KeychainSecretStore(service: service)

    /// `abm.<UUID>` for an Apple organization's private key, `jamf.<UUID>`
    /// for an MDM connection's secret (Intune and Jamf School included: the
    /// prefix dates from when Jamf was the only product).
    static func account(for connection: Connection) -> String {
        let prefix = CheckpointConnection.appleServices.contains(connection.service) ? "abm" : "jamf"
        return "\(prefix).\(connection.id.uuidString)"
    }
}

/// One entry of the shared Connections list: an Apple organization or an
/// MDM connection, each kept in its saved format.
nonisolated enum CheckpointConnection: ConnectionRecord {
    case apple(ABMConfig)
    case mdm(MDMConnection)

    static let appleServices: Set<ConnectionService> = [.appleBusinessManager, .appleSchoolManager]
    static let mdmServices: Set<ConnectionService> = [.jamfPro, .jamfPlatform, .jamfSchool, .intune]
    /// The order of the + menu.
    static let services: [ConnectionService] = [.appleBusinessManager, .appleSchoolManager,
                                                .jamfPro, .jamfPlatform, .jamfSchool, .intune]
    /// A connection switches service only within its group: an Apple
    /// organization can't become an MDM connection, which is saved in the
    /// other list under another Keychain name.
    static let serviceGroups: [[ConnectionService]] = [[.appleBusinessManager, .appleSchoolManager],
                                                       [.jamfPro, .jamfPlatform, .jamfSchool, .intune]]
    /// Checkpoint signs in to Intune with an app registration only.
    static let signInMethods: [ConnectionService: [SignInMethod]] = [.intune: [.entraClientSecret]]

    var id: UUID {
        switch self {
        case .apple(let org): org.id
        case .mdm(let server): server.id
        }
    }

    /// The same entry under another name, to tell a rename from other edits.
    func renamed(_ name: String) -> CheckpointConnection {
        var copy = self
        switch copy {
        case .apple(var org):
            org.name = name
            copy = .apple(org)
        case .mdm(var server):
            server.name = name
            copy = .mdm(server)
        }
        return copy
    }

    /// The name in the toolbar and the menu.
    var displayName: String {
        switch self {
        case .apple(let org): org.displayName
        case .mdm(let server): server.displayName
        }
    }

    nonisolated var connection: Connection {
        get {
            switch self {
            case .apple(let org): org.connection
            case .mdm(let server): server.connection
            }
        }
        set {
            switch self {
            case .apple(var org):
                org.connection = newValue
                self = .apple(org)
            case .mdm(var server):
                server.connection = newValue
                self = .mdm(server)
            }
        }
    }

    /// One of the release check's connections under the live-check switch
    /// (JTKit's `LiveLaunch`), kept in memory with its own ID.
    static func live(_ connection: Connection) -> CheckpointConnection {
        var record = new(for: connection.service)
        switch record {
        case .apple(var org):
            org.id = connection.id
            record = .apple(org)
        case .mdm(var server):
            server.id = connection.id
            record = .mdm(server)
        }
        record.connection = connection
        return record
    }

    /// A new, unsaved entry for the service chosen with +.
    static func new(for service: ConnectionService) -> CheckpointConnection {
        switch service {
        case .appleBusinessManager: .apple(ABMConfig(name: "New Organization", kind: .business))
        case .appleSchoolManager: .apple(ABMConfig(name: "New Organization", kind: .school))
        case .jamfPlatform: .mdm(MDMConnection(name: "New Server", product: .jamfPro, authMethod: .platformGateway))
        case .jamfSchool: .mdm(MDMConnection(name: "New Server", product: .jamfSchool))
        case .intune: .mdm(MDMConnection(name: "New Tenant", product: .intune, authMethod: .entraApp))
        case .jamfPro: .mdm(MDMConnection(name: "New Server"))
        }
    }
}

// MARK: - Mapping to the shared fields
//
// Setting back the connection just read leaves the record unchanged; an
// edit changes only the fields of the edited service, and every other field
// keeps its saved value.

extension ABMConfig {
    nonisolated var connection: Connection {
        get {
            Connection(id: id, name: name,
                       service: kind == .school ? .appleSchoolManager : .appleBusinessManager,
                       signIn: .applePrivateKey, clientID: clientID, keyID: keyID)
        }
        set {
            guard newValue != connection else { return }
            name = newValue.name
            switch newValue.service {
            case .appleBusinessManager: kind = .business
            case .appleSchoolManager: kind = .school
            default: break
            }
            // trimmed on save
            clientID = newValue.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            keyID = newValue.keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

extension MDMConnection {
    /// The server URL fills both the Jamf Pro server and the Platform API's
    /// Jamf Pro web address, and the account both the client ID and the
    /// username, so switching between them keeps what was typed. A saved
    /// address without a scheme reads with `https://`, and is saved so at
    /// the next edit.
    nonisolated var connection: Connection {
        get {
            var shared = Connection(id: id, name: name, service: .jamfPro)
            switch product {
            case .jamfPro where authMethod == .platformGateway:
                shared.service = .jamfPlatform
                shared.signIn = .apiClient
            case .jamfPro:
                shared.signIn = authMethod == .usernamePassword ? .usernamePassword : .apiClient
            case .jamfSchool:
                shared.service = .jamfSchool
                shared.signIn = .schoolAPIKey
            case .intune:
                shared.service = .intune
                shared.signIn = .entraClientSecret
            }
            shared.serverURL = baseURLWithScheme
            shared.jamfProWebURL = baseURLWithScheme
            shared.region = region
            shared.environmentID = environmentID
            shared.clientID = account
            shared.username = account
            shared.tenantID = tenantID
            return shared
        }
        set {
            guard newValue != connection else { return }
            name = newValue.name
            switch newValue.service {
            case .jamfPlatform:
                product = .jamfPro
                authMethod = .platformGateway
                baseURL = newValue.jamfProWebURL
                account = newValue.clientID
                region = newValue.region
                environmentID = newValue.environmentID.trimmingCharacters(in: .whitespacesAndNewlines)
            case .jamfSchool:
                product = .jamfSchool
                if !MDMAuthMethod.methods(for: .jamfSchool).contains(authMethod) {
                    authMethod = MDMAuthMethod.methods(for: .jamfSchool)[0]
                }
                baseURL = newValue.serverURL
                account = newValue.clientID
            case .intune:
                product = .intune
                authMethod = .entraApp
                account = newValue.clientID
                tenantID = newValue.tenantID.trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                product = .jamfPro
                let usesPassword = newValue.signIn == .usernamePassword
                authMethod = usesPassword ? .usernamePassword : .apiClient
                baseURL = newValue.serverURL
                account = usesPassword ? newValue.username : newValue.clientID
            }
        }
    }
}

// MARK: - Storage

/// The two lists: `abmOrgs` and `jamfServers` in UserDefaults, JSON-encoded
/// in their saved format (never rename). Apple organizations come first in
/// the shared list.
///
/// Each list loads on its own, as Serial Number Reader's: when one can't be
/// read, the other still loads. The unreadable one is copied once, never
/// written (a save that would put entries in it is refused) and reported in
/// `partialProblem`, which Settings › Connections shows. Only when neither
/// can be read does loading fail, and JTKit's store refuses every save.
@MainActor
final class CheckpointConnectionStorage: ConnectionStorage {
    nonisolated static let appleKey = "abmOrgs"
    // The original key, from when Jamf was the only product.
    nonisolated static let mdmKey = "jamfServers"

    private let apple: UserDefaultsConnectionStorage<ABMConfig>
    private let mdm: UserDefaultsConnectionStorage<MDMConnection>
    /// Told which connections a save added, changed or removed.
    private let edits: ConnectionEdits?

    /// The list that couldn't be read while the other could; nil otherwise.
    struct PartialProblem: Equatable {
        /// "Apple organizations" or "MDM connections".
        let list: String
        let other: String
        let detail: String
        /// Where the copy of the unreadable data is.
        let copy: String?

        var message: String {
            let copyNote = copy.map { " A copy is at \($0)." } ?? ""
            return "The saved \(list) couldn’t be read, so they aren’t shown and nothing is saved over them (\(detail)).\(copyNote) The \(other) are loaded as usual."
        }

        var refusal: ConnectionStoreError {
            .couldNotSave("the saved \(list) couldn’t be read, so nothing is saved into them until this is fixed.")
        }
    }

    private(set) var partialProblem: PartialProblem?
    private var appleUnreadable = false
    private var mdmUnreadable = false

    init(defaults: UserDefaults = .standard, edits: ConnectionEdits? = nil) {
        apple = UserDefaultsConnectionStorage(key: Self.appleKey, defaults: defaults)
        mdm = UserDefaultsConnectionStorage(key: Self.mdmKey, defaults: defaults)
        self.edits = edits
    }

    func load() throws -> [CheckpointConnection] {
        let orgs = Result { try apple.load() }
        let servers = Result { try mdm.load() }
        switch (orgs, servers) {
        case (.failure(let error), .failure):
            // Neither: JTKit's store keeps copies and refuses every save.
            throw error
        case (.success(let orgs), .success(let servers)):
            (appleUnreadable, mdmUnreadable, partialProblem) = (false, false, nil)
            return orgs.map(CheckpointConnection.apple) + servers.map(CheckpointConnection.mdm)
        case (.failure(let error), .success(let servers)):
            (appleUnreadable, mdmUnreadable) = (true, false)
            partialProblem = PartialProblem(list: "Apple organizations", other: "MDM connections",
                                            detail: error.localizedDescription, copy: apple.keepUnreadableCopy())
            return servers.map(CheckpointConnection.mdm)
        case (.success(let orgs), .failure(let error)):
            (appleUnreadable, mdmUnreadable) = (false, true)
            partialProblem = PartialProblem(list: "MDM connections", other: "Apple organizations",
                                            detail: error.localizedDescription, copy: mdm.keepUnreadableCopy())
            return orgs.map(CheckpointConnection.apple)
        }
    }

    /// Each entry goes back to its own list, in the order of the shared list.
    /// A list whose entries didn't change is left exactly as it is.
    func save(_ records: [CheckpointConnection]) throws {
        var orgs = [ABMConfig]()
        var servers = [MDMConnection]()
        for record in records {
            switch record {
            case .apple(let org): orgs.append(org)
            case .mdm(let server): servers.append(server)
            }
        }
        // An unreadable list is never written.
        if let partialProblem, (appleUnreadable && !orgs.isEmpty) || (mdmUnreadable && !servers.isEmpty) {
            throw partialProblem.refusal
        }
        let savedOrgs = try? apple.load()
        let savedServers = try? mdm.load()
        if !appleUnreadable, savedOrgs != orgs { try apple.save(orgs) }
        if !mdmUnreadable, savedServers != servers { try mdm.save(servers) }

        let before = (savedOrgs ?? []).map(CheckpointConnection.apple) + (savedServers ?? []).map(CheckpointConnection.mdm)
        let ids = Set(before.map(\.id) + records.map(\.id))
        for id in ids {
            let old = before.first { $0.id == id }, new = records.first { $0.id == id }
            guard old != new else { continue }
            edits?.changed(id, onlyName: old.map { $0.renamed(new?.connection.name ?? "") } == new)
        }
    }

    /// The unreadable list already has its copy (`load`).
    func backUpOnce() throws {
        if !appleUnreadable { try apple.backUpOnce() }
        if !mdmUnreadable { try mdm.backUpOnce() }
    }

    /// Copies only the list that can't be read.
    func keepUnreadableCopy() -> String? {
        var copies = [String]()
        if (try? apple.load()) == nil, let copy = apple.keepUnreadableCopy() { copies.append(copy) }
        if (try? mdm.load()) == nil, let copy = mdm.keepUnreadableCopy() { copies.append(copy) }
        return copies.isEmpty ? nil : copies.joined(separator: " and ")
    }
}

// MARK: - Edits

/// Tells the lookup model that a saved connection changed: edited, deleted,
/// or only its secret replaced. The model then drops that connection's
/// client and makes it forget its token, so the next request signs in again
/// with what is saved now. Clients are kept per connection ID, never under
/// a key holding the secret.
@MainActor
final class ConnectionEdits {
    /// The connection's ID, and whether only its name changed.
    var onChange: ((UUID, _ onlyName: Bool) -> Void)?

    func changed(_ id: UUID, onlyName: Bool = false) {
        onChange?(id, onlyName)
    }

    /// A Keychain item was written: `jamf.<UUID>` or `abm.<UUID>`.
    nonisolated func secretChanged(account: String) {
        guard let id = account.split(separator: ".", maxSplits: 1).last.flatMap({ UUID(uuidString: String($0)) })
        else { return }
        // The Connections tab saves on the main actor; told at once, so the
        // token is forgotten before Save returns.
        if Thread.isMainThread {
            MainActor.assumeIsolated { changed(id) }
        } else {
            Task { @MainActor in self.changed(id) }
        }
    }
}

/// The app's Keychain items, reporting every write and delete to `edits`.
nonisolated struct ReportingSecretStore: SecretStore {
    let base: any SecretStore
    let edits: ConnectionEdits

    func secret(for account: String) -> String? {
        try? base.readSecret(for: account)
    }

    @discardableResult
    func setSecret(_ secret: String?, for account: String) -> Bool {
        let saved = base.setSecret(secret, for: account)
        edits.secretChanged(account: account)
        return saved
    }

    // Forwarded rather than left to the protocol's defaults, so the Keychain
    // answers presence without reading the secret, and a failure keeps its
    // error code instead of reading as "no secret".
    func writeSecret(_ secret: String?, for account: String) throws {
        defer { edits.secretChanged(account: account) }
        try base.writeSecret(secret, for: account)
    }

    func hasSecret(for account: String) throws -> Bool {
        try base.hasSecret(for: account)
    }

    func readSecret(for account: String) throws -> String? {
        try base.readSecret(for: account)
    }
}

/// Under the live-check switch: the release check's secrets (JTKit's
/// `LiveLaunch.secrets`, by connection ID) read by Checkpoint's account
/// names, `jamf.<UUID>` and `abm.<UUID>`. Writes are refused and recorded.
nonisolated struct LiveSecrets: SecretStore {
    private static func id(_ account: String) -> String {
        account.split(separator: ".", maxSplits: 1).last.map(String.init) ?? account
    }

    func secret(for account: String) -> String? {
        try? readSecret(for: account)
    }

    func readSecret(for account: String) throws -> String? {
        try LiveLaunch.secrets.readSecret(for: Self.id(account))
    }

    @discardableResult
    func setSecret(_ secret: String?, for account: String) -> Bool {
        LiveLaunch.secrets.setSecret(secret, for: Self.id(account))
    }
}

// MARK: - Legacy single-organization setup

/// Single-organization Apple Business layout used before multi-organization
/// support. Decoded only to carry it into `abmOrgs`.
private nonisolated struct LegacyABMConfig: Codable {
    var clientID = ""
    var keyID = ""
}

nonisolated enum LegacyABMMigration {
    static let configKey = "abmConfig"

    /// Carries a pre-multi-organization Apple Business setup into `abmOrgs`,
    /// moving its Keychain item to the new per-organization key. The old item
    /// is removed only once the copy reads back, so a failed write can never
    /// lose a private key that can’t be downloaded from Apple again. When the
    /// copy doesn't read back, nothing is saved and the old setup stays, so
    /// the move is tried again at the next launch.
    ///
    /// Runs only while no organization is saved. Saved organizations that
    /// can't be read count as saved: they are never written over.
    static func run(defaults: UserDefaults, secrets: any SecretStore) {
        if let saved = defaults.data(forKey: CheckpointConnectionStorage.appleKey) {
            guard let orgs = try? JSONDecoder().decode([ABMConfig].self, from: saved), orgs.isEmpty else { return }
        }
        guard let data = defaults.data(forKey: configKey),
              let legacy = try? JSONDecoder().decode(LegacyABMConfig.self, from: data) else { return }
        // A Keychain that can't be read leaves everything as it is, for the next launch.
        let legacyPEM: String?
        do {
            legacyPEM = try secrets.readSecret(for: ABMConfig.legacyPrivateKeyKeychainKey)
        } catch {
            return
        }
        guard !legacy.clientID.isEmpty || !(legacyPEM ?? "").isEmpty else {
            defaults.removeObject(forKey: configKey)
            return
        }
        let org = ABMConfig(name: "Apple Business", clientID: legacy.clientID, keyID: legacy.keyID)
        if let legacyPEM, !legacyPEM.isEmpty {
            secrets.setSecret(legacyPEM, for: org.privateKeyKeychainKey)
            guard (try? secrets.readSecret(for: org.privateKeyKeychainKey)) == legacyPEM else {
                // Not left half-moved under the new account either.
                secrets.setSecret(nil, for: org.privateKeyKeychainKey)
                return
            }
            secrets.setSecret(nil, for: ABMConfig.legacyPrivateKeyKeychainKey)
        }
        if let encoded = try? JSONEncoder().encode([org]) {
            defaults.set(encoded, forKey: CheckpointConnectionStorage.appleKey)
        }
        defaults.removeObject(forKey: configKey)
    }
}

// MARK: - The connection chosen per role

/// The single connection last chosen for each role, saved so it survives a
/// relaunch. "All" is never saved (JTKit's `AllConnectionsChoice`).
nonisolated enum ConnectionChoiceKeys {
    static let apple = "appleConnectionChoice"
    static let mdm = "mdmConnectionChoice"
}

nonisolated enum ConnectionChoiceResolver {
    /// The saved connection while it exists, else the first one.
    static func single(saved: UUID?, among ids: [UUID]) -> UUID? {
        if let saved, ids.contains(saved) { return saved }
        return ids.first
    }
}
