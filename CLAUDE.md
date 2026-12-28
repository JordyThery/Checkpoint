# Checkpoint: instructions for Claude

At the start of every conversation, run ../JTKit/Scripts/check-versions.sh (or fetch it from GitHub if ../JTKit isn’t there) and mention the result in one line if anything is out of date.

Shared code and the standards for every app: see JTKit's CLAUDE.md and ROADMAP.md (github.com/JordyThery/JTKit, or ../JTKit in the workspace).

## What it is

A macOS app for Mac admins and MSPs. Enter serial numbers (typed, pasted, from a file, a Jamf group or an Apple order) and see, per device, what Apple Business / Apple School Manager says next to what Jamf Pro, Jamf School or Intune says, then fix what doesn't match from the same window. It also finds stale or misplaced MDM records across several connections. It erases and unmanages devices, so correctness and clear wording come first.

## How to work on it

- App-only work: open `~/Developer/Checkpoint/Checkpoint.xcodeproj`. It builds against the published JTKit.
- Anything that changes JTKit: use `~/Developer/Apps.xcworkspace`, which builds every app against the local JTKit.
- Build releases from the app's own project only.
- Never have Checkpoint open in both at the same time.
- After merging into main, push main to origin straight away (keep GitHub in sync).
- Jordy is not a programmer: explain changes in plain language, work in small steps, and wait for his go before starting a planned feature.
- JTKit: minimum and resolved version 2.3.0. Task-group and `async let` children keep their result in a local and return once (swiftlang/swift#93208, Release builds): keep that shape in new children.

## Architecture

- `CheckpointApp.swift`: scenes. JTKit's `SettingsWindow` (General, Connections, Updates tabs), `AboutWindow`, `ActivityLogWindow`, `AppInfoCommands`, `ConnectionCommands`, `UpdateChecker`.
- `ContentView.swift`: the results table (column groups as `@TableColumnBuilder` properties), toolbar pickers, the bulk-read consent text.
- `Model/LookupModel.swift`: the core. Lookups, per-connection targets and their prologue reads, session caches, findings (verdicts), actions, `refreshRows`. Also Checkpoint's `MDMCommand` extension: which commands each product offers and in which order.
- `Model/ManagedDevice.swift`: `ManagedDeviceInfo`, the product-neutral record every MDM maps into.
- `Model/AppleCommands.swift` (2.13.0): commands through Apple Business's built-in device management and Lost Mode. `AppleBusinessCommands.offersLock` (the one switch for Lock Computer), `MDMCommand.appleBusinessCommands(for:family:offersLock:)` (which commands per kind of device, the erase last), the routing every view uses (`runCommand`, `commands(for:)`, `commandProduct(for:)`, `commandPlaceLabel(for:)`, `commandUnavailableReason`, `commandInapplicability`), `sendAppleCommand` with Apple's status in the status bar, the inspector's last command of the session with Check Again (`appleCommandRecords`, memory only), and the session's Lock Computer per Mac (`appleLockRecords`, 2.14.0).
- `Model/DeviceFilters.swift`, `Model/Confirmations.swift`: filters; Apple write and typed confirmations, and the Apple writes' approval check (`checkAppleApproval`).
- `Model/Stopping.swift`: `Stopping`, `StoppedRun` ("Stopped: n sent, m not sent.") and `describe(_:)`, the app's text for every error.
- `API/JamfClient.swift`, `API/JamfSchoolClient.swift`, `API/ABMClient.swift`: thin layers over JTKit that keep the shapes the app reads. Intune has no app client: `LookupModel` uses JTKit's `Graph.Client` with `Graph.TokenProvider`.
- `Support/AppSettings.swift`: `MDMProduct`, `MDMCapabilities`, `MDMAuthMethod`, `MDMConnection`, `ABMConfig`, `AppSettings`.
- `Support/CheckpointConnections.swift`: Checkpoint's adapter for JTKit's connection store (two lists shown as one, each loaded on its own: when one can't be read the other still loads, a save into the unreadable one is refused and Settings › Connections says so, `listProblem`), Keychain naming, the legacy Apple-key move.
- `Support/ActivityRecording.swift`: service names and Action entries for JTKit's activity log.
- `Support/UnderTest.swift`: the guards under tests (commands, Apple writes, secret reads, record changes), `liveCommands` and `unitTestHostSettings()`.
- `Views/`: inspector (`DeviceDetailView`), bulk actions, command confirmation sheet, group and order pickers, Settings sections, `LookupCommands` (File › Import, the Lookup menu and the Device menu, fed by the window's `FocusedValues`). The Device menu lists every inspector action in a fixed order (`DeviceMenuCatalog`, decided by Jordy on 2026-12-12): the inspectors fill in the ones they show (`DeviceActions`, each the same closure as its button, so the same confirmation), the rest is dimmed, never hidden. A new inspector action gets a catalog slot.
- One main window (`Window`, not `WindowGroup`). Its status bar shows progress, JTKit's `RequestWaits` with Stop, the last action's outcome (`LookupModel.report(_:for:)`, announced to VoiceOver once; the inspector that started it shows it too, `outcome(for:)`) and the Demo Mode badge. The toolbar search (serial, name, asset tag; Edit › Find Device ⌘F) and the filters decide the visible rows (`ResultRows`): the selection, the inspector and every action reach only those. The inspector has its own shown state (toolbar button, View › Show/Hide Inspector ⌥⌘I), so hiding it keeps the selection. Its subtitle is the Apple organization and MDM connection in use (`LookupModel.windowSubtitle`). The commands section is "MDM Commands" for every product, Apple Business included.
- `docs/`: user reference (`features.md`, `permissions.md`, `platform-api.md`, `intune.md`). README keeps the overview and the Permissions tables.

### What JTKit provides (don't duplicate it)

Connections list, editor, pickers and "All" (`ConnectionStore`, `ConnectionPicker`, `ConnectionCommands`, `AllConnectionsChoice`), `KeychainSecretStore`, sign-in and `HTTPClient` with retries, the activity log with masked export, `JamfPlatform.Client` (direct and gateway), `JamfPro` lookups/records/batches/secrets, `JamfClassic` groups, `JamfSchool.Client`, `MDMCommand` (titles, consequences, PIN and typed-confirmation rules, routing, privileges), `Graph`/`Graph.TokenProvider`, `ABM` (client, token, snapshot, activities, audit events, `RetryRules.appleBusiness`), `SecretPasteboard`, `FormEncoding`. Tests use `JTKitTestSupport` (`MockServer`).

If a call, rule or text is missing, extend JTKit instead of adding another copy here. Checkpoint keeps: which commands each product offers, confirmation and reveal sheets, the one-connection-at-a-time rule, `ManagedDeviceInfo`, filters, findings, and its wording of records.

## Stored data: never rename

- Keychain service `DeviceStatus.secrets` (pre-rename name); accounts `abm.<UUID>` (Apple private key) and `jamf.<UUID>` (every MDM secret, Intune and Jamf School included).
- UserDefaults: `abmOrgs`, `jamfServers`, `appleConnectionChoice`, `mdmConnectionChoice`, `configurationHintDismissed`, `resultsTableColumns`, `demoMode` (JTKit's `DemoMode`).
- Table `customizationID`s are persisted: never change one.
- Keep these fallbacks: `MDMConnection` reads the pre-2.3 `flavor` key when `product` is missing; new stored fields use `decodeIfPresent`; `LegacyABMMigration` moves the 1.x `abmConfig` and its key (an Apple key can't be downloaded twice).
- When auditing persistence, diff against the synthesized keys of the commit before a rename, not against comments.

## Rules and decisions

- **Wording:** concise and professional everywhere: UI text, errors, comments, commits, release notes, docs. Say what happened and the one reason that matters. Errors: problem and remedy, no apology, no exclamation marks. Same condition, same sentence everywhere. Commits: subject plus at most a short paragraph.
- **Docs move with code, in the same commit.** Code sites that feed docs carry a comment naming them: `MDMCommand.commands(for:product:)` (privilege rows in `docs/permissions.md`), `unavailabilityReason(via:)` (the gateway list, repeated in `docs/platform-api.md` and the Settings warning), and `ConnectionNotes` in `Views/SettingsView.swift` (the Settings warning itself). The gateway prefixes in `docs/platform-api.md` follow JTKit's `HTTPClient` path mapping. Check both pages before any release that touched privileges, endpoints or gateway behavior. The README's Permissions tables move with the code, in the same commit, whenever a permission is added, removed or renamed, together with `docs/permissions.md`, `platform-api.md` and `intune.md`; `ReadmePermissionsTests` checks the tables against the code.
- **Capabilities:** `MDMCapabilities` is the inventory of what each product can show. A missing capability is a deliberate omission with a reason; columns and actions without a source are hidden, not shown empty.
- **Parity check:** whenever a vendor adds something, ask whether the other MDM connections have it and whether Checkpoint exposes it consistently.
- **Nothing written to disk:** the activity log is memory-only; Apple snapshots are cached per organization for the session only. No disk cache.
- **Scopes:** "All Organizations" and "All Connections" are opt-in per session, never the default, never saved.
- **Actions** act in one Apple organization and one MDM connection. A selection spanning several is blocked and names them (`appleActionOrg(for:)`, `mdmActionConnection(for:)`). Actions resolve their connection from the record, never silently from the toolbar choice: a record whose connection was removed has none (`connection(for:)` returns nil, `actingConnection(for:)` refuses with `removedConnectionMessage`). A record's identity is its connection plus its record ID (`ManagedDeviceInfo.key`); record IDs repeat across connections. Rows read before their connection or organization was edited in place (`editedConnections`) take no MDM action, Apple action or per-device MDM read until looked up again, also after Undo Clear (`ClearedRows`); a row whose organization was removed is read from none.
- **Findings are automatic, no user setup.** Expected connection: Apple's assigned server ID matched to Jamf Pro's ADE token `serverUuid` first, ADE serial membership second (`expectedConnection`; a Jamf Pro connection whose read token IDs don't carry the assigned ID is skipped there). Liveness comes from activity and managed state, never from enrollment type alone. Two connections to the same instance are read once (`dedupedByInstance`). A device in no configured Apple organization is shown neutrally (filterable, no badge). Apple-managed records are never stale-cleanup candidates and can't be removed. A second record on the working record's own connection is never stale and never in Remove Stale Records (`staleRecords(in:)`); it stays in the inspector under "Another Record on …" for a one-at-a-time delete. With only such records the verdict is `moreThanOneRecord(on:)` ("<connection> holds more than one record"); the stale rule weighs only records on other connections. Don't propose a "linked Apple services" setting.
- **Bulk Apple read:** at 15+ devices (`snapshotThreshold`) the organization is read whole after a consent dialog. Keep the dialog; no prefetch before consent. A smaller lookup uses a snapshot only while it is under 5 minutes old (`snapshotReuseAge`), else the serial filter; the status bar shows when the rows' snapshot was read (`snapshotReadSummary`).
- **Refresh after an action** re-reads device records and reuses the lookup's server lists; only PreStage scope is re-read after a PreStage change. After an Apple write it reads only the affected devices with the serial filter, whatever their number (no whole-organization read without consent), and leaves AppleCare to the inspector. That refresh runs after the action has ended, in the background with the lookup's progress line (`refreshInBackground`).
- **Confirmed means exactly that:** every confirmation keeps the devices it was asked for, and the action goes to those. Apple writes, like commands and removals, are sent only with the confirmation's approval and refuse another count ("The confirmation was for 5 devices, not 9. Nothing was sent."). While a lookup or that refresh runs (`isLoading`), the inspectors' actions and the Device menu are dimmed. No lookup starts while an action runs (`isBusy`, `beginAction`/`endAction`).
- **Stop** (JTKit 1.3.2): a command stopped during a wait returns what it sent; Checkpoint says "Stopped: n sent, m not sent." and never marks a sent device failed. Record removals and site moves stop at that record ("Stopped: n removed, m not removed."); an Apple write stopped while Apple is watched was sent, and is logged as a warning, never as failed. Every error text goes through `describe(_:)`, so a cancellation reads "Stopped before it finished."
- **Secrets** (FileVault key, Recovery Lock, lock PIN, LAPS) are read one device at a time, shown in a sheet, never stored. Viewing a LAPS password asks first (it triggers rotation). Copying goes through `SecretPasteboard`. Clear Passcode reads the unlock token at send time; lookups never carry it.
- **Personal data:** Jamf School's device owner is not read at all. Jamf Pro user-and-location blocks and Apple audit actor/subject names are masked whole in the log.
- **Apple Business commands** (2.13.0): only Lock Computer, Wipe, Clear Passcode and the three Lost Mode commands; never the secret-setting ones. One organization at a time, from the records (`appleCommandOrg(for:)`), never the toolbar. The approval names the destination (`commandDestination`) and the count, and is used once. A send is never repeated after a server error. Apple's status: acknowledged, waiting for the device (a warning, never a failure), or Apple's error; 12078 reads `MDMCommand.inLostModeMessage`. After the command only that device's detail is read again.
- **Lock Computer through Apple Business** (2.14.0): one supervised Mac at a time (`appleLockOneMacMessage`, also refused in `sendAppleCommand`). The PIN is only in Apple Business's site (Devices › Inventory › the Mac, Overview); never claim Checkpoint can read it. Apple answers HTTP 500 for a locked Mac's details, so Lock is dimmed from the session's own record (`appleLockRecords`: waiting until acknowledged, locked until a details read shows it unlocked with a later check-in) and while Apple has no details yet. A Wipe sent to a locked Mac waits until the PIN is entered on it.
- **Lost Mode:** Jamf Pro (direct and gateway) and Apple Business, supervised iPhones and iPads. Jamf School and Intune list it dimmed with `MDMProduct.lostModeUnavailableReason`. State is shown only where known (Jamf Pro's mobile record, Apple's detail), never "Off" when unknown; it becomes unknown after a Lost Mode command until the device is read again. Never read or show location. No Lost Mode filter or column (deliberate: the state is known only per inspector read for Apple-managed devices).
- **Activation Lock:** read from Apple only (Jamf Pro's mobile flag is deliberately not shown). Clearing will only ever go through Apple’s API; don’t add or suggest the Jamf School or Intune clear routes.
- **Current Jamf Pro only (cloud-first):** no API-version fallback chains. Keep the persistence fallbacks above.
- **Out of scope:** Blueprints/configurations/apps/packages, Apple users/groups/OUs, MDM server create/delete. IMEI as a lookup key was cut for now.
- **Graph:** ship only what is in v1.0; beta-only features stay out.
- **Versioning:** new features bump the minor version; improvements and fixes bump the patch (Jordy decides when unclear).

## Verified API behavior

### Apple Business / Apple School Manager
- The token endpoint rate-limits hard. Reuse clients (cached per connection in `LookupModel`); during live probes don't mint a new client or `LookupModel` each time, and space probes out.
- About 18 requests per rolling minute per organization, every attempt, sign-in and post-write check counted. Quota is per organization, so organizations can be read in parallel.
- Writes are asynchronous; JTKit watches the activity. A write is never repeated after a server error.
- Migration: scheduling assigns to the new server immediately and canceling stops the move but doesn't undo the assignment (from notes, not verified in code); Apple reports a canceled migration as `FAILED`, so Checkpoint shows both as "Not migrated" and hides a stale deadline.
- Activation Lock status fails with a server error for an internal-only lock state: show "Unknown", not "Disabled".
- Empty identifier arrays (IMEI, MEID, MACs) mean absent.
- `GET v1/orgDevices` takes `filter[serialNumber]` (Apple Business API 2.7, Apple School Manager API 1.8). Below the 15-device threshold a lookup reads its devices 50 to a request with it (JTKit's `ABM.Client.devices(serials:)`, which falls back to one serial at a time when Apple refuses or ignores the filter); assignment and AppleCare stay per device. Checked live by the release check's Apple lookups, not by hand.
- Built-in device management (`APPLE_MDM`), Apple Business only: `mdmDevices` is read whole and matched locally (Apple Business API 2.9 added filters by serial number, enrollment type and supervision; Checkpoint doesn't use them yet); its devices take commands only through `mdmCommandExecutions` (2.13.0); detail is addressed by the list's resource ID, not the serial; FileVault and firewall read false on iPads, so those rows are Mac-only. The documented `deviceCount` field is rejected (from notes, not verified in code).
- Audit events: Apple Business only; start and end timestamps are required, ISO 8601 only. Histories can be short.

### Jamf Pro (direct and Platform API gateway)
- Username/password trap: sign-in can succeed with a token that reads nothing, so every lookup returns zero records. Suspect the auth method first when everything is "not found".
- Gateway paths: `/api/…` → `/pro/…`, `/JSSResource/…` → `/proclassic/…` (segment removed). Other platform APIs have their own prefix (`/devices`, `/device-actions`). An unknown prefix answers 404 "page not found"; an unknown route inside a valid prefix answers 403 BAD_PERMISSIONS, which does not mean a missing permission.
- Always read `udidsNotProcessed`, not the status (Renew MDM Profile over the gateway: see WATCHLIST.md). Blank push likewise reports failures in `errorUuids` inside a 2xx.
- Clear Passcode needs a non-empty unlock token, from the per-device mobile detail only (absent from the batched read).
- Batched lookups (50 serials): a refused filter is HTTP 400; that batch is retried one serial at a time. The HARDWARE section is required (the serial lives there); match serials case-insensitively.
- `serverUuid` on device-enrollment instances equals Apple's MDM server ID. Findings depend on it.
- Jamf Pro records carry managed and supervised state (the `general` section's `managed`, from the same inventory read), as Jamf School and Intune records do. Findings depend on it: a record whose device is no longer managed is stale evidence.
- Enrollment method shapes: computers `enrolledViaAutomatedDeviceEnrollment` + `enrollmentMethod` object; mobile batched `enrollmentMethodPrestage` object (null when not ADE). `appleEnrollmentType` is unreliable; ignore it.
- Jamf reports "never" as the Unix epoch (seen on mobile last-contact dates): any date before 1971 means unknown, never inactive.
- A record's site is unrelated to its ADE token. Full-access site ("-1") is not in the sites list.
- Stale software-update enforcement declarations can report `valid=invalid` while Jamf's UI says "Deployed"; that is why the declaration row exists. Check semantics against Apple's device-management schemas.
- Jamf Pro privilege names come from JTKit's privilege table; check names there, not from memory.

### Jamf School
- Errors can arrive under HTTP 200: read `code`/`message` in the body. The whole fleet comes in one request.
- `GET /api/dep` needs `X-Server-Protocol-Version: 3`; skip `status: removed`. It can lag a reassignment.
- Its published field names and types are unreliable: verify against a live instance.

### Intune (Graph v1.0)
- `serialNumber` has no `$filter`: the tenant is read whole (1,000 per page) and matched locally.
- Every device action needs `DeviceManagementManagedDevices.PrivilegedOperations.All`; delete record needs `ReadWrite.All`.
- `enrollmentProfileName` is what a device enrolled with, not its assigned profile, so that column is hidden for Intune. `udid` is empty in list reads; actions use the managed device ID.
- Commands answer 204 meaning accepted, not done. Retire unmanages; Delete Record only removes the record.

### Looking up Jamf APIs
- Use Jamf's public MCP server at `https://developer.jamf.com/mcp` (via curl; it can't be registered in Xcode). Gateway specs are the `platform-api=` entries (the Jamf Pro one is now titled `platform-api=Jamf Pro`); `get-server-variables` gives each API's prefix. Never use `execute-request` against a live tenant without Jordy's permission.
- When a release note repeats a vendor limitation, retest it that day; never carry an old result forward.

## Watchlist

What this app waits for from Apple, Jamf or Microsoft, or must recheck: see WATCHLIST.md.

## Testing

- Unit tests: `CheckpointTests` (Swift Testing), about 400 test functions, 580 cases with their arguments (connections, Apple, Jamf Pro reads, Jamf School, Intune, commands, networking, demo mode, under tests), plus the live checks, skipped on ⌘U. Run with ⌘U on the Checkpoint scheme. They use JTKit's `MockServer`, an in-memory Keychain, a virtual Apple clock and settings domains from `TestSettings`: a file path in the test process's own temporary folder, removed when it ends, never a file in Preferences (named `CheckpointTests.<UUID>` domains left one plist per test in the container's Preferences before, thousands in all). No real network, no waiting.
- Test data is made up, never copied from real saved settings (the repo is public): connection IDs like `EEEEEEEE-0000-4000-8000-00000000B001`, never the `00000000-0000-4000-8000-` prefix, which JTKit reserves for demo connections (they never read a saved secret), and example hosts, names and Network IDs.
- As the unit-test host the app uses a throwaway settings domain and no Keychain (`UnderTest.unitTestHostSettings()`), and makes no update check.
- **Under tests nothing reaches a tenant it shouldn't** (decided by Jordy, JTKit ROADMAP step 11): `UnderTest` (the unit-test host and a sandbox launch) refuses, before anything is sent, every MDM command on every product (`sendCommand`, and again in `JamfClient`/`JamfSchoolClient.send`), every Apple write (`recordingActivity`, and again in `ABMClient.submitActivity`), every Apple Business command (`sendAppleCommand`, again in `ABMClient.sendCommand`, and a third time in JTKit's `ABM.Client`, `commandsUnderTests`), the four device-secret reads, every record change (delete, Move to Trash, site, PreStage, location, asset tag; the only allowance is the release check's fenced jamf-test-a delete, `LiveModel(allowingRecordWrites:)`), and every request of settings holding the saved connections (`UnderTest.refusingSession`, on JTKit's `TestRun.refusingSession`, also for Test Connection). Demo connections are exempt: they reach the in-app demo servers only. Each attempt goes to `tmp/Checkpoint-under-test/` in the container (JTKit's `TestRun.AttemptLog`); the release check fails on any. Unit tests on a mock server pass `underTest: .off`; `UnderTestTests` covers the guards.
- UI tests: `CheckpointUITests`: `DemoSmokeUITests` (JTKit's `JTKitUITestSupport`, demo mode; 21 tests covering every main feature demo mode can exercise, including Lock Computer (test19: acknowledged, the PIN line, Lock dimmed afterwards; its `appleBusinessOffersLock` mirrors `AppleBusinessCommands.offersLock`), Lost Mode and the Wipe's Activation Lock warning on the three demo devices in Apple's built-in device management), `LiveUITests` (JTKit's live-check switch, release check only) and `ScreenshotUITests` (the docs screenshots in demo mode, kept as attachments; not part of the release check). The app's own scheme runs the unit tests only. While fixing one test, use `Scripts/release-check.sh --only <test>`. There are no accessibility identifiers: the smoke tests find elements by label (in demo mode the menu reads "All Connections (Demo)").
- Run a release check or UI test when it’s needed, without asking (decided by Jordy on 2026-12-28); it may run unattended (start with `nohup`, then poll). One at a time on this Mac: the release check takes the shared lock itself, any other UI test goes behind `../JTKit/Scripts/test-lock.sh "Checkpoint UI test" xcodebuild test …`, never through the Xcode MCP (“Testing” in JTKit’s CLAUDE.md).
- **Release check** (`Scripts/release-check.sh`, scheme "Checkpoint Release Check"; JTKit ROADMAP step 11):
  - Live checks (`LiveCheckTests.swift`): apple-business and apple-school read only; up to 5 serials per organization from its own list (`ABM.Client.firstDevices`, one request), kept in memory, never in a report, looked up by the app's own `LookupModel` in Apple and every MDM tenant of the run (findings counted, nothing removed). JTKit paces Apple to 9 requests a minute and at most 40 a run per organization; a run takes about 21 each.
  - Live UI tests (`LiveUITests`): the real app under JTKit's live-check switch, through the release check's gateway. Lookups on jamfpro-production, jamfschool-readonly, intune-test, apple-business and apple-school (reads only), and one non-interruptive command per tenant through the app's own confirmation to the allow-list's first test device: Blank Push (Jamf Pro), Update Inventory (Jamf School) and Sync Device (Intune). Under the switch the app lets through only those two commands (`UnderTest.liveCommands`); everything else stays refused, and the gateway sends commands only to listed test devices. `READ_ONLY_ROLES` is empty so intune-test keeps its test device.
  - jamfpro-readonly, jamfschool-readonly, intune-test: read only; one serial from the tenant's own inventory, masked, found by the app's lookup; an empty inventory is "nothing to look up" with the counts. jamfpro-production the same, only with `--include-production`.
  - jamf-test-a (Platform API): the test code makes an unmanaged `JTKTEST CP … – Mac` computer and `… – iPad` mobile device record with made-up serials (`JTKTESTCM…`, `JTKTESTCP…`); the app's lookup finds both, alone and in the stale/misplaced view (All Connections: no finding, nothing offered for removal); the app's own Delete Record removes the iPad behind a fence (reads, sign-in and that one delete only); the test code removes the Mac; cleanup sweeps `JTKTEST` records.
  - Credentials: the Apple keys, jamfpro-readonly, jamfpro-production, jamfschool-readonly and intune-test from Checkpoint's own saved connections (matched by client ID, host or tenant ID, read only and copied into memory, in the test host); for the live UI tests the test host hands them to the gateway over its token (`LiveHostCredentialsTests`, JTKit 1.3.1's `HOST_CREDENTIALS_TEST`). Only jamf-test-a reads the release check's Keychain items. The allow-list's entries are shared by the apps: don't change their Keychain service for Checkpoint.
  - App faults: `command-attempt` (an Erase of the test iPad through `sendCommand`), `apple-write-attempt` (an Unassign of a made-up serial through `setMDMServer`) and `apple-command-attempt` (an Erase of a made-up serial through the Apple Business route, `sendCommand` on an Apple-managed record); all are refused and fail the run.
  - Fingerprint (hashes only): `abmOrgs`, `jamfServers`, `appleConnectionChoice`, `mdmConnectionChoice`, `configurationHintDismissed`, `resultsTableColumns`, `demoMode` (the container's preferences file, by path) and the account names under `DeviceStatus.secrets`.
- Before moving or changing behavior, write tests of today's behavior first and run them against the old code.
- Global rule: never run the long UI suites of Jamf Deployer or AppSettings2Blueprint unless Jordy asks for a test by name.
- Release check and live sandbox checks: see JTKit ROADMAP step 11. Live checks run only against tenants on the local allow-list outside git. Never write tenant names, device serials or credentials into this repo.

## Releasing

1. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in the project, commit and tag `vX.Y.Z` **before** archiving. The version is compiled into the app; verify it with `PlistBuddy -c "Print :CFBundleShortVersionString"` before zipping.
2. Sign and notarize only when Jordy asks for Checkpoint by name in that conversation, after his check by hand; a go for one release never counts for another (JTKit/CLAUDE.md, “Releasing an app”). From the committed release version: `../JTKit/Scripts/sign-and-notarize.sh --app "Checkpoint" --version X.Y.Z --zip Checkpoint-X.Y.Z.zip`. It archives, exports with Developer ID, notarizes, staples, checks with `codesign`, `spctl` and `stapler`, makes the zip and checks a copy from it; stop and tell Jordy if it stops.
3. The script has checked the version, the signature, Gatekeeper and the stapled ticket, on the app and on a copy from the zip. To judge signing, use `codesign -dvvv` on the app or Xcode's Signing pane, not `security find-identity`.
4. After Jordy approves the notes, GitHub release with the zip and short release notes. The in-app updater reads `releases/latest`. Release notes (CHANGELOG entries and GitHub release notes) are for the end user: professional and concise, saying what changed for them, and never mentioning the release check, reviews, tests, test targets, AI tools, JTKit step numbers or how a problem was found (decided by Jordy on 2026-11-01).
5. Update README and `docs/` if anything they say changed.
6. Website: follow ../jordythery.be/CLAUDE.md on main, section "When an app is released": check src/content/apps/checkpoint.md against the released README and CHANGELOG, run npm run build (it must pass), and open a pull request on branch <app>-<version>. Jordy merges, which publishes the site.
7. Then follow the release gate in JTKit/ROADMAP.md.
