<p align="center">
  <img src="docs/icon.png" width="128" alt="Checkpoint app icon">
</p>

# Checkpoint

*One list of serial numbers. Both sides of the story.*

[![Latest release](https://img.shields.io/github/v/release/JordyThery/Checkpoint?label=release)](https://github.com/JordyThery/Checkpoint/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/JordyThery/Checkpoint/total)](https://github.com/JordyThery/Checkpoint/releases)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-blue)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

## What it does

Checkpoint is a macOS app for Mac admins that cross-references devices between **Apple Business** or **Apple School Manager** and **Jamf Pro**, **Jamf School** or **Microsoft Intune**. Instead of switching between two consoles to establish where a device actually stands, you get both perspectives side by side in one table, and the tools to act on what you find.

Enter serial numbers — typed, pasted, imported from a text or CSV file, or taken from a Jamf group or an Apple order — and Checkpoint reports, per device:

| Apple Business / Apple School Manager | Jamf Pro | Jamf School | Intune |
| --- | --- | --- | --- |
| Assignment status and assigned device management service | Record and device name | Record and device name | Record and device name |
| Activation Lock state, and whether it is an MDM or a user lock | Managed and supervised state | Managed and supervised state | Managed and supervised state |
| Migration status and deadline | PreStage scope and site | Location and Apple ADE profile | Compliance state |
| Warranty and AppleCare coverage | Enrollment, inventory and contact dates | Last check-in | Enrollment date and last sync |
| Model, order number, purchase source | MDM profile expiration | Passcode state | Management certificate expiration |
| Hardware identifiers | FileVault and passcode state | Installed OS version | Encryption and passcode state |
| Device history (Apple Business) | Installed OS version and build | Asset tag | Installed OS version |
| Apple Device Management state (Apple Business) | Department, building and room; asset tag | | |
| | Setup Assistant, Lockdown Mode and Return to Service state | | |
| | Device compliance, relayed from its compliance vendor | | |
| | Software update state, as the device reports it | | |
| | Declaration status and enforced update target | | |

With several Apple organizations configured, one lookup can search all of them at once and report which organization each device belongs to. With several MDM connections, **All Connections** reads every one of them and reports a finding per device: a record on another connection than the one Apple assigns the device to (a mismatch), or records left behind on other connections (stale records). A record is called stale only on evidence of activity or managed state, and **Remove Stale Records** removes exactly the records the findings name, each through its own connection.

Every discrepancy can be resolved from the same window: MDM assignments and migrations, PreStage scope, sites and locations, asset tags, record deletion, and MDM commands. **Demo Mode** shows all of it with sample organizations and connections, without a tenant: turn it on from either toolbar picker or the Connection menu, or with **Try Demo Mode** while nothing is configured. See [Features](docs/features.md).

![Checkpoint in Demo Mode showing fourteen Macs with their Apple Business and Jamf Pro status side by side, with the device inspector open](docs/screenshot.png)

Right-click the column headers to choose what shows — more columns are available than appear by default, including model, order number, site, department and FileVault state. Columns and actions the connected product has no source for are left out rather than shown empty. Apple School Manager with Jamf School, showing location and ADE profile in place of site and PreStage:

![The same window connected to Apple School Manager and Jamf School, showing location and ADE profile columns in place of the Jamf Pro ones](docs/screenshot-jamf-school.png)

An Intune tenant, showing compliance and a single sync time in place of Jamf’s four dates:

![The same window connected to Apple Business and Intune, showing compliance state and last sync in the inspector](docs/screenshot-intune.png)

## Documentation

- **[Features](docs/features.md)** — actions, MDM commands, lookups across several organizations and connections, findings, filtering and sorting, migration, software updates and declarations, device compliance, device history, Apple Device Management, recovery secrets, activity log, Demo Mode
- **[Permissions](docs/permissions.md)** — what each feature needs, in more detail than the [Permissions](#permissions) tables below
- **[Platform API](docs/platform-api.md)** — optional: connecting Jamf Pro through the Jamf Platform API gateway, and the one command it can’t carry
- **[Intune](docs/intune.md)** — connecting an Intune tenant, what Microsoft Graph does and doesn’t expose, and the app registration it needs

## Requirements

- macOS 15 or later
- An Apple Business API account per organization, with the **Device Enrollment Manager** role or higher (API accounts carried over from Apple Business Manager or Apple Business Essentials have the custom role **Device API Manager**, whose permissions can be edited in Apple Business); Apple School Manager asks for no role
- One of: a Jamf Pro server, connected by API client, username and password, or the Platform API gateway; a Jamf School instance, connected by Network ID and API key; or a Microsoft Intune tenant, connected by a Microsoft Entra ID app registration
- Jamf Pro 11.30 or later for the Last Contact attribute, and 11.32 or later for Setup Assistant, Lockdown Mode and Return to Service state

## Installation

Download the latest build from [Releases](../../releases), unzip, and move **Checkpoint.app** to your Applications folder. The app is signed with a Developer ID and notarized by Apple. Once a day the app asks GitHub whether a newer version exists; turn this off with **Check for updates daily** in **Settings › Updates**, or check now with **Checkpoint › Check for Updates…**. Settings has three tabs: General, Connections and Updates.

## Security

Credentials are stored only on your Mac: secrets in the macOS Keychain, under the service `DeviceStatus.secrets`, and the rest of each connection in the app’s preferences, inside its sandbox container. Nothing else is written to disk: lookups, Apple snapshots and the activity log are kept in memory for the session.

The app talks exclusively to the services you configure — Apple’s API endpoints, your Jamf servers or the Jamf Platform API gateway (`<region>.api.jamfcloud.com`), and Microsoft’s sign-in (`login.microsoftonline.com`) and Microsoft Graph — plus one daily request to GitHub asking whether a newer release exists, which sends nothing else and can be turned off in Settings › Updates. Download fetches a release from GitHub only when you choose it.

Recovery keys, Recovery Lock passwords, device lock PINs and local administrator passwords are never stored. They are requested one device at a time, held only while the sheet showing them is open, and discarded when it closes.

The activity log is kept in memory, never written to disk, and never records a secret or a device owner’s personal details. See [Activity log](docs/features.md#activity-log).

## Building

Open the project in Xcode 27 or later and build the `Checkpoint` scheme (⌘R). The app’s only package dependency is [JTKit](https://github.com/JordyThery/JTKit), the shared package of these apps. Resolving it also downloads Microsoft’s MSAL, which JTKit uses for Intune sign-in and which this app doesn’t link or ship.

## Credits

Inspired by [asbmutil](https://github.com/rodchristiansen/asbmutil) and [AxMJamfSync](https://github.com/karthikeyan-mac/AxMJamfSync), among many others.

## Permissions

Checkpoint reads and changes devices only with the permissions you grant it. They are set on the Apple Business or Apple School Manager API account, on a Jamf Pro API role (Settings › API Roles and Clients) or, for a username and password, on that user account’s privileges, on a Jamf Account API integration for the Platform API, on the Jamf School API key, and as Microsoft Graph application permissions on the Microsoft Entra app registration for Intune. The required rows are what a lookup needs. A missing optional one affects only the feature that needs it: that column or inspector section is left out, or the action is refused with a message naming what to add.

### Apple Business and Apple School Manager

| Permission | Needed for | Endpoint |
|---|---|---|
| API account with the Device Enrollment Manager role or higher (Apple Business; API accounts carried over from Apple Business Manager or Apple Business Essentials have the custom role Device API Manager, whose permissions can be edited in Apple Business) | **Required.** Test Connection, looking devices up with their device management service, Activation Lock, AppleCare coverage, device history and Apple Device Management state; assigning, unassigning, releasing and migrating devices | `GET v1/orgDevices`, `POST v1/orgDeviceActivities` |
| API account, which asks for no role (Apple School Manager) | **Required.** The same in Apple School Manager, without device history, Apple Device Management and releasing devices | `GET v1/orgDevices`, `POST v1/orgDeviceActivities` |
| View and manage devices using built-in device management (Apple Business) | Optional. Lock Computer, Clear Passcode, Lost Mode and Wipe for devices in Apple Business's built-in device management | `POST v1/mdmCommandExecutions`, `GET v1/mdmCommandExecutions/{id}` |

### Jamf Pro

| Permission | Needed for | Endpoint |
|---|---|---|
| Read Computers | **Required.** Looking up Macs, with their FileVault, software update and declaration state | `GET api/v4/computers-inventory`, `GET api/v1/ddm/{id}/status-items` |
| Read Mobile Devices | **Required.** Looking up iPhones and iPads, with their passcode, software update and declaration state | `GET api/v2/mobile-devices/detail` |
| Read Smart Computer Groups | Optional. Looking up a smart computer group | `GET JSSResource/computergroups/id/{id}` |
| Read Static Computer Groups | Optional. Looking up a static computer group | `GET JSSResource/computergroups/id/{id}` |
| Read Smart Mobile Device Groups | Optional. Looking up a smart mobile device group | `GET JSSResource/mobiledevicegroups/id/{id}` |
| Read Static Mobile Device Groups | Optional. Looking up a static mobile device group | `GET JSSResource/mobiledevicegroups/id/{id}` |
| Read Computer PreStage Enrollments | Optional. A Mac’s PreStage, and changing it | `GET api/v3/computer-prestages`, `GET api/v2/computer-prestages/scope` |
| Read Mobile Device PreStage Enrollments | Optional. An iPhone’s or iPad’s PreStage, and changing it | `GET api/v3/mobile-device-prestages`, `GET api/v2/mobile-device-prestages/scope` |
| Update Computer PreStage Enrollments | Optional. Adding Macs to or removing them from a PreStage | `POST api/v2/computer-prestages/{id}/scope` |
| Update Mobile Device PreStage Enrollments | Optional. Adding iPhones and iPads to or removing them from a PreStage | `POST api/v2/mobile-device-prestages/{id}/scope` |
| Read Device Enrollment Program Instances | Optional. Findings across connections, and PreStages per ADE token | `GET api/v1/device-enrollments` |
| Read Sites | Optional. Showing and changing a device’s site | `GET api/v1/sites` |
| Read Departments | Optional. The department name in the inspector | `GET api/v1/departments` |
| Read Buildings | Optional. The building name in the inspector | `GET api/v1/buildings` |
| Read Device Compliance Information | Optional. Device compliance in the inspector | `GET api/v1/conditional-access/device-compliance-information/…` |
| Read Conditional Access | Optional. Checking whether the Device Compliance integration is on | `GET api/v1/conditional-access/device-compliance/feature-toggle` |
| Update Computers | Optional. Changing a Mac’s asset tag or site | `PATCH api/v4/computers-inventory-detail/{id}` |
| Update Mobile Devices | Optional. Changing an iPhone’s or iPad’s asset tag or site | `PATCH api/v2/mobile-devices/{id}` |
| Delete Computers | Optional. Deleting a Mac’s record | `DELETE api/v4/computers-inventory/{id}` |
| Delete Mobile Devices | Optional. Deleting an iPhone’s or iPad’s record | `DELETE JSSResource/mobiledevices/id/{id}` |
| View Disk Encryption Recovery Key | Optional. Viewing a FileVault recovery key | `GET api/v4/computers-inventory/{id}/filevault` |
| View Recovery Lock | Optional. Viewing a Recovery Lock password | `GET api/v4/computers-inventory/{id}/view-recovery-lock-password` |
| View Computer Device Lock Pin | Optional. Viewing a Mac’s device lock PIN | `GET api/v4/computers-inventory/{id}/view-device-lock-pin` |
| View Local Admin Password | Optional. Managed local administrator accounts and their passwords | `GET api/v2/local-admin-password/{id}/accounts`, `GET …/password` |
| Read User-Initiated Enrollment | Optional. Quoting the password rotation time before a local administrator password is shown, with the next row | `GET api/v2/local-admin-password/settings` |
| Update Local Admin Password Settings | Optional. Quoting the password rotation time, with the row above | `GET api/v2/local-admin-password/settings` |
| View MDM command information in Jamf Pro API | Optional. Lock, Restart, Shut Down, Clear Passcode, Lost Mode and Send Blank Push | `POST api/v2/mdm/commands`, `POST api/v2/mdm/blank-push` |
| Send Computer Remote Lock Command | Optional. Lock Computer | `POST api/v2/mdm/commands` |
| Send Computer Restart Command | Optional. Restart Computer | `POST api/v2/mdm/commands` |
| Send Computer Shut Down Command | Optional. Shut Down Computer | `POST api/v2/mdm/commands` |
| Send Computer Remote Wipe Command | Optional. Wipe Computer | `POST api/v4/computers-inventory/{id}/erase` |
| Send Computer Unmanage Command | Optional. Remove MDM Profile on a Mac | `POST api/v4/computers-inventory/{id}/remove-mdm-profile` |
| Send Computer Remote Command to Install Package | Optional. Redeploy Jamf Framework, with the next row | `POST api/v1/jamf-management-framework/redeploy/{id}` |
| Read Computer Check-In | Optional. Redeploy Jamf Framework, with the row above | `POST api/v1/jamf-management-framework/redeploy/{id}` |
| Send Mobile Device Remote Lock Command | Optional. Lock Device | `POST api/v2/mdm/commands` |
| Send Mobile Device Remove Passcode Command | Optional. Clear Passcode | `POST api/v2/mdm/commands` |
| Send Mobile Device Lost Mode Command | Optional. Enable Lost Mode, Play Lost Mode Sound and Disable Lost Mode | `POST api/v2/mdm/commands` |
| Send Mobile Device Restart Device Command | Optional. Restart Device | `POST api/v2/mdm/commands` |
| Send Mobile Device Shut Down Command | Optional. Shut Down Device | `POST api/v2/mdm/commands` |
| Send Mobile Device Remote Wipe Command | Optional. Wipe Device | `POST api/v2/mobile-devices/{id}/erase` |
| Unmanage Mobile Devices | Optional. Remove MDM Profile on an iPhone or iPad | `POST api/v2/mobile-devices/{id}/unmanage` |
| Send Inventory Requests to Mobile Devices | Optional. Update Inventory | `POST JSSResource/mobiledevicecommands/command/UpdateInventory/…` |
| Send Command to Renew MDM Profile | Optional. Renew MDM Profile | `POST api/v1/mdm/renew-profile` |
| Send Declarative Management Command | Optional. The entry Send Blank Push adds to the device’s management history | `POST api/v1/ddm/{id}/sync` |

### Jamf Platform API

| Permission | Needed for | Endpoint |
|---|---|---|
| Devices — Read (`devices:read`) | **Required.** Looking up Macs, iPhones and iPads, and finding a device for Restart, Shut Down and declaration status | `GET pro/v4/computers-inventory`, `GET devices/v1/devices` |
| Device groups — Read (`device-groups:read`) | Optional. Looking up a group | `GET proclassic/computergroups/id/{id}` |
| PreStage enrollments — Read (`prestage-enrollments:read`) | Optional. A device’s PreStage, and changing it | `GET pro/v3/computer-prestages`, `GET pro/v2/…-prestages/scope` |
| PreStage enrollments — Update (`prestage-enrollments:update`) | Optional. Adding devices to or removing them from a PreStage | `POST pro/v2/…-prestages/{id}/scope` |
| Automated Device Enrollment connection — Read (`device-enrollment-program-instances:read`) | Optional. Findings across connections, and PreStages per ADE token | `GET pro/v1/device-enrollments` |
| Sites — Read (`sites:read`) | Optional. Showing and changing a device’s site | `GET pro/v1/sites` |
| Departments — Read (`departments:read`) | Optional. The department name in the inspector | `GET pro/v1/departments` |
| Buildings — Read (`buildings:read`) | Optional. The building name in the inspector | `GET pro/v1/buildings` |
| Conditional access device compliance — Read (`device-compliance-information:read`) | Optional. Device compliance in the inspector | `GET pro/v1/conditional-access/device-compliance-information/…` |
| Intune conditional access configuration — Read (`conditional-access:read`) | Optional. Checking whether the Device Compliance integration is on | `GET pro/v1/conditional-access/device-compliance/feature-toggle` |
| Declarations reporting — Read (`declarations:read`) | Optional. Declaration status read from the platform instead of parsed, and the enforced software update target | `GET ddm/report/v1/devices/{id}/declarations`, `GET pro/v1/dss-declarations/{id}` |
| Blueprints — Read (`blueprints:read`) | Optional. Blueprint names on declarations | `GET blueprints/v1/blueprints` |
| Devices — Update (`devices:update`) | Optional. Changing a device’s asset tag or site | `PATCH pro/v4/computers-inventory-detail/{id}`, `PATCH pro/v2/mobile-devices/{id}` |
| Device actions — Execute (`device-actions:execute`) | Optional. Restart, Shut Down, Clear Passcode, Lost Mode, Send Blank Push and Redeploy Jamf Framework | `POST pro/v2/mdm/commands`, `POST device-actions/v1/devices/{id}/restart` |
| Device check-in configuration — Read (`computer-check-in:read`) | Optional. Redeploy Jamf Framework, with Device actions | `POST pro/v1/jamf-management-framework/redeploy/{id}` |
| Destructive device actions — Execute (`destructive-device-actions:execute`) | Optional. Lock, Wipe, Remove MDM Profile, Update Inventory and deleting a record | `POST pro/v4/computers-inventory/{id}/erase`, `DELETE pro/v4/computers-inventory/{id}` |
| FileVault recovery key — Read (`disk-encryption-recovery-key:read`) | Optional. Viewing a FileVault recovery key | `GET pro/v4/computers-inventory/{id}/filevault` |
| Recovery lock password — Read (`recovery-lock:read`) | Optional. Viewing a Recovery Lock password | `GET pro/v4/computers-inventory/{id}/view-recovery-lock-password` |
| Device lock PIN — Read (`computer-device-lock-pin:read`) | Optional. Viewing a Mac’s device lock PIN | `GET pro/v4/computers-inventory/{id}/view-device-lock-pin` |
| Local Admin Passwords (LAPS) — Read (`local-admin-passwords:read`) | Optional. Managed local administrator accounts and their passwords | `GET pro/v2/local-admin-password/{id}/accounts` |
| Local Admin Passwords (LAPS) — Update (`local-admin-passwords:update`) | Optional. Quoting the password rotation time before a local administrator password is shown | `GET pro/v2/local-admin-password/settings` |

Renew MDM Profile doesn’t work over the Platform API; use a Jamf Pro connection for it.

### Jamf School

| Permission | Needed for | Endpoint |
|---|---|---|
| Get locations | **Required.** Test Connection, and location names | `GET api/locations` |
| Get devices | **Required.** Looking devices up: the whole instance is read at once | `GET api/devices` |
| Get device details | Optional. Passcode state, and the instance’s time zone for check-in times | `GET api/devices/{udid}` |
| Get device groups | Optional. Looking up a group | `GET api/devices/groups` |
| Get Automated Device Enrollment devices | Optional. Findings across connections | `GET api/dep` |
| Update details | Optional. Changing an asset tag | `POST api/devices/{udid}/details` |
| Move devices | Optional. Changing a device’s location | `PUT api/devices/migrate` |
| Refresh device inventory | Optional. Update Inventory | `POST api/devices/{udid}/refresh` |
| Restart device | Optional. Restart Device | `POST api/devices/{udid}/restart` |
| Wipe device | Optional. Wipe | `POST api/devices/{udid}/wipe` |
| Unenroll device | Optional. Remove MDM Profile | `POST api/devices/{udid}/unenroll` |
| Delete device | Optional. Move to Trash | `DELETE api/devices/{udid}/` |

### Microsoft Entra / Intune

| Permission | Needed for | Endpoint |
|---|---|---|
| `DeviceManagementManagedDevices.Read.All` (Application) | **Required.** Test Connection and looking devices up: the tenant is read whole | `GET v1.0/deviceManagement/managedDevices` |
| `DeviceManagementManagedDevices.PrivilegedOperations.All` (Application) | Optional. Every device action: Sync, Restart, Shut Down, Lock, Clear Passcode, Retire and Wipe | `POST …/managedDevices/{id}/syncDevice`, `POST …/managedDevices/{id}/wipe` |
| `DeviceManagementManagedDevices.ReadWrite.All` (Application) | Optional. Deleting a device record | `DELETE …/managedDevices/{id}` |

Full detail per feature: [docs/permissions.md](docs/permissions.md), [docs/platform-api.md](docs/platform-api.md#scopes) and [docs/intune.md](docs/intune.md#permissions).

## Support

If Checkpoint saves you time, you can [buy me a coffee](https://buymeacoffee.com/jordythery). ☕️

## Disclaimer

This tool is provided as-is, without warranty of any kind. Use it at your own risk. This is a personal project. It is not affiliated with or endorsed by my employer, Jamf, Apple or Microsoft. Issues and pull requests are appreciated. Support is best-effort.

## License

[MIT](LICENSE)
