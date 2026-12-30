# Features

What Checkpoint does beyond reporting, and how each part behaves. For what to grant each service, see [Permissions](permissions.md), and for an Intune tenant, [Intune](intune.md).

> This page describes the release it ships with. Opening it from a tag shows that version.

## Actions

Every action except the asset tag works on a single device or in bulk across a multi-selection, and always asks for confirmation first. A bulk Site, Location or PreStage change counts only the devices it would change, and is unavailable when none would.

| Service | Actions |
| --- | --- |
| Apple Business, Apple School Manager | Assign or unassign the device management service. Schedule a migration to another device management service with a deadline, then update or cancel it. Release a device from the organization — Apple Business only, as Apple School Manager defines no release activity |
| Jamf Pro | Change PreStage scope, for computers and mobile devices. Change the site. Delete Record |
| Jamf School | Change the location. Move to Trash, from where Jamf School can restore the record |
| Intune | Delete Record, which leaves the device enrolled. See [Intune](intune.md) for why retiring it is a command rather than an action |

Multiple organizations, of either Apple service, and multiple MDM connections (Jamf Pro, Jamf School or Microsoft Intune) can be configured together and switched from the toolbar or the Connection menu. Everything Checkpoint sends is recorded in the [activity log](#activity-log).

Double-clicking a row, or the arrow at the end of it, opens the device’s record in the product’s web interface. An Intune device opens in the Intune console. A Jamf Pro server reached through the [Jamf Platform API](platform-api.md) still links to its own URL, since the gateway host serves no web interface.

## MDM commands

**Jamf Pro** — computers: Lock, Restart, Shut Down, Renew MDM Profile, Redeploy Jamf Framework, Wipe, Send Blank Push, Remove MDM Profile. Mobile devices: Update Inventory, Lock, Clear Passcode, Enable Lost Mode, Play Lost Mode Sound, Disable Lost Mode, Restart, Shut Down, Wipe, Remove MDM Profile, Send Blank Push, Renew MDM Profile.

Restart Computer can instead ask the Mac’s user to restart: the confirmation offers **Ask the user to restart**, off by default. The user can restart when it suits them or dismiss the request; a Mac at the login window with no one logged in restarts at once. This needs macOS 11.4 or later; a Mac on an earlier version may restart immediately. Restart and Shut Down work over the [Platform API](platform-api.md) for Macs too.

**Jamf School** — Update Inventory, Restart, Wipe, Remove MDM Profile. Jamf School draws no distinction between computers and mobile devices, so all four reach Macs as well as iPads. Its API defines no lock, shut down or Lost Mode, and serves clearing a passcode only through a teacher session rather than an administrative one. The Lost Mode commands are listed, dimmed, with that reason.

**Intune** — computers: Sync Device, Restart, Shut Down, Wipe, Retire Device. Mobile devices: the same, plus Lock and Clear Passcode. Intune keeps one collection for every platform, so the split is inferred from the platform rather than reported. Retire Device sends Intune’s retire, which also removes the record — unlike Remove MDM Profile on the Jamf products, and the confirmation says so. The Lost Mode commands are listed, dimmed: enabling Lost Mode is in Microsoft Graph beta only, and Checkpoint uses v1.0.

**Apple Business** (devices in its built-in device management, see [Apple Device Management](#apple-device-management)) — Macs: Lock Computer, Wipe Computer. iPhone and iPad: Clear Passcode, Enable Lost Mode, Play Lost Mode Sound, Disable Lost Mode, Wipe Device. Apple Vision Pro, Apple TV and Apple Watch: Wipe Device. They are in the inspector’s **MDM Commands**, the Device menu and the actions for several devices, through the same confirmations, which name the organization. One organization at a time: the organization comes from the devices, never from the toolbar, and the confirmation is for that organization and that number of devices only, and is used once. Checkpoint never offers the commands that set a secret (Recovery Lock, firmware password, FileVault key). After Wipe Computer, Apple Business creates a PIN to unlock the Mac; Checkpoint can’t read it, and the confirmation says where it is: in Apple Business, Devices › Inventory › the Mac, Overview. The confirmation also says that macOS then has to be installed again before the Mac can be set up: a Mac wiped through Apple Business is left without a working macOS, whether it was locked or not. A command Apple Business refuses without giving a reason says when that happens: a device that has only just enrolled, or a Mac that is already locked or has a lock waiting.

**Lock Computer through Apple Business** goes to one supervised Mac at a time, with an optional message and phone number shown on the Mac.

- **The PIN.** Apple Business creates a six-digit unlock PIN and shows it only on its own site; Checkpoint can’t read it. The confirmation says where it is (Apple Business, Devices › Inventory › the Mac, Overview, in the “Device is locked” banner), and once the Mac acknowledges the lock, the status bar adds “The unlock PIN is in Apple Business, on this Mac’s page.”
- **Wiping a locked Mac.** A locked Mac can’t be wiped: a Wipe sent to it waits until someone unlocks it with the PIN. The confirmation says so.
- **While a Mac is locked**, Apple Business doesn’t report its state, so Checkpoint remembers the locks it sent during the session and dims Lock with the reason: “The Mac is locked. After it’s unlocked with the PIN, Apple Business notices at the Mac’s next check-in.”, or “A lock is already waiting for this Mac.” When Apple Business didn’t confirm the send, the reason starts “A lock may already be waiting for this Mac: Apple Business didn’t confirm the last one.”, and Check Again isn’t offered, because Apple has no command to read.
- **After an unlock**, Apple Business notices only at the Mac’s next check-in, which has no set interval (once about 25 minutes); a change sent from Apple Business, for example assigning a configuration, makes the Mac check in sooner. Lock is offered again once the inspector reads the Mac’s details and they show it unlocked, with a check-in after the lock was sent; an unlock before Check Again still counts. Until then Lock stays dimmed, which matches Apple Business: it would refuse a Lock anyway.
- **Also dimmed** for several Macs, for a Mac that isn’t supervised, while Apple Business has no details for the Mac yet, and whenever Apple Business can’t report the Mac’s state (“Apple Business can’t report this Mac’s state right now. It does this while a Mac is locked or being erased, and until its next check-in after an unlock.”), after a relaunch too.

After sending, Checkpoint watches Apple’s status for up to 30 seconds and says it in the status bar, for example “Clear Passcode: 2 acknowledged, 1 waiting for the device.”, with a line per device that didn’t acknowledge; a device that is switched off or offline stays waiting for the device, which isn’t a failure. While it watches, the status bar and the inspector say so, with **Stop**: the command stays sent, and Check Again reads its status later. The inspector’s **MDM Commands** section keeps the last command of this session for the device, with **Check Again** to read its status once more (a spinner shows on the button while it reads), also for several selected devices that got the command together; nothing is stored. An outcome where a device hasn’t answered yet, or a stopped run, shows a clock, never the success checkmark. Only the devices the command went to are read again. If Apple Business doesn’t confirm a command (a server error or a dropped connection), Checkpoint never sends it again by itself and says to check the device in Apple Business first.

**Lost Mode** (Jamf Pro, directly and over the Platform API, and Apple Business): for supervised iPhones and iPads. Enable Lost Mode asks for a message, a phone number or both, and an optional footnote; they are shown on the device’s Lock Screen and never stored or written to the activity log. The inspector shows **Lost Mode** Enabled or Disabled where Checkpoint knows it (Jamf Pro’s mobile device record, Apple’s built-in device management detail) and leaves the row out where it doesn’t, never “Off”. Disable Lost Mode and Play Lost Mode Sound are offered for a device in Lost Mode or whose state isn’t known, and dimmed with the reason otherwise; Enable Lost Mode is dimmed for a device already in it, and every Lost Mode command for a device that isn’t supervised. After a Lost Mode command, the state shows again once the device is read. A device in Lost Mode can’t take some commands: Apple’s answer (error 12078) reads “The device is in Lost Mode. Disable Lost Mode first.” Checkpoint never reads or shows a device’s location. There is no Lost Mode filter or column.

## Looking up a group or an order

**Group…** lists every computer and mobile device group on the selected Jamf Pro server, smart and static alike, and loads the members of the one you pick. Jamf School keeps one list rather than splitting by device kind, so it lists every device group with its size.

**Order…** lists the Apple order numbers in your organization with the number of devices on each. Apple can’t search devices by order number, so Checkpoint reads the whole organization once and reuses it for the session. Before that first read it asks, as a large lookup does; the read takes about a minute per organization, and later uses are immediate.

Both are also in the Lookup menu (Look Up Group…, Look Up Order… ⇧⌘O), beside Look Up (⌘↩), Clear List (⌘K) and Stop Waiting (⌥⌘.). Both fill the serial field. File › Import Serial Numbers… (⌘O) reads a text, CSV or tab-separated file, taking the serial number from the first column; the status bar says how many lines without a serial number were skipped. When the devices picked mean reading an Apple organization in full (15 devices or more, and not read yet this session), the confirmation appears after you pick the group or order, since neither a group name nor an order number reveals that it covers several hundred devices.

![The order picker listing Apple Business order numbers with the number of devices on each](screenshot-order.png)

## Several Apple organizations at once

The organization popup offers **All Organizations** when more than one is configured. A lookup then searches every one of them and the table gains an Organization column naming the one each device was found in — which answers a question a single-organization lookup can’t: *which of our Apple tenants owns this device?* It is a choice per session, not the default: lookups start in one organization.

A device belongs to one organization at a time, so there is no ambiguity to resolve. The one exception is a device released from one organization and re-added to another, which both report: Checkpoint prefers the organization where it isn’t released. An organization that can’t be read doesn’t hide a device another one holds — a failure is only reported for devices no organization found, and it says which organization couldn’t be read rather than reporting those devices as missing.

**Apple actions work in one organization at a time.** Every one of them names a device management service, and a service ID means nothing outside the organization that issued it. A single device always resolves to one organization, so the inspector keeps working as usual; a bulk selection spanning two organizations disables the Apple actions and says which organizations are involved. The Jamf and Intune side is unaffected — it has one connection either way.

Searching several organizations doesn’t mean reading them. Below the bulk threshold Checkpoint asks each organization for all the lookup’s devices at once, fifty serial numbers to a request. An organization that doesn’t hold a device costs one request per fifty serials, plus one check when some aren’t found, and the one that does costs two more requests (its assignment and its AppleCare coverage). A handful of serials across two organizations is a second’s work.

At 15 devices or more each organization is read in full instead, as a single-organization lookup does. Apple’s quota is per organization, so those reads run at the same time and the wait is the slowest organization rather than the sum. Snapshots are then cached per organization for the session, and a lookup about to spend that minute asks first. Later lookups of 15 devices or more reuse the snapshot; a smaller lookup reuses it for 5 minutes and then asks Apple for its devices again. When rows come from a snapshot, the status bar says when it was read (“Apple read at 9:02”).

After an Apple action, only the changed devices are read again, in the organization they belong to; their AppleCare coverage loads when you select one. The action ends as soon as Apple has done its part, and the rows are read again in the background, with the progress in the status bar.

## Several MDM connections at once

The connection popup offers **All Connections** when more than one is configured — like All Organizations, a choice per session rather than the default. A lookup then reads every connection, the table gains a Connection column naming the one each device’s working record is on, and a Finding column reports what the records and the Apple assignment say about each other. Two entries that address the same server are read once, so a direct and a Platform API connection to one instance don’t report every device twice.

Unlike Apple organizations, a device can genuinely have records in several MDMs — one current, the rest left behind by a migration. That is what this mode is for: finding them.

One connection can also hold a serial twice: Intune keeps the old record of a device enrolled again until its cleanup rule removes it, and Jamf Pro can keep two computer records after a logic board is replaced. The record heard from last is the row’s, and the inspector lists the other under “Another Record on …”, with Delete Record, in any scope; the Device menu has it under **Remove Another Record**, with its connection and last contact. Such a record is never a stale record and never part of Remove Stale Records; it is deleted one at a time from the inspector. Across connections, a device whose only extra records are on its working record’s connection gets the finding “… holds more than one record” instead, and the filter **More than one MDM record** finds it. Records on other connections are weighed as described below.

**How the working record is identified.** Apple assigns a device to one device management service, and the token syncing that service holds exactly the assigned devices. Checkpoint matches the assigned service against each Jamf Pro connection’s ADE tokens — which carry the service’s own identity — and against each connection’s ADE device list, with no configuration needed. A Jamf Pro connection whose tokens don’t carry the assigned service isn’t taken for the assigned one, even while its device list still holds a device that moved to another service. Each record also reports how it enrolled; a record that didn’t come through Automated Device Enrollment is flagged in its own right, since enrollment through the assigned service is what ADE guarantees.

**The findings.** A device assigned to one connection whose record lives on another is a **mismatch**. A device whose record and Apple assignment agree, but which Jamf Pro reports as still waiting in Setup Assistant for its configuration, is **waiting in Setup Assistant** — normal for a few minutes during setup, worth a look when it stays; its record is the working one, so it is never a removal candidate. A device with a record on its assigned connection and further records on other connections has **stale records** when the evidence says so (a second record on the working record’s own connection never counts): each extra record’s device is no longer managed there, or it was last heard from before the working record. The stale records are named so they can be removed — each appears in the inspector with its state and that product’s removal, and a multi-selection offers **Remove Stale Records**, which removes exactly the records the findings name, each through its own connection, after one confirmation stating how many go where. Only settled ones: an unverified row is never bulk-removed, and a mismatch isn’t a removal candidate at all, since its one record is where the device actually lives. A device **unassigned in Apple, or released, yet holding a record** is reported as such. And a case the signals can’t settle — both records recently active, Apple’s assignment that couldn’t be read, or an assignment only Intune could confirm — is marked **unverified** rather than guessed: Microsoft’s API doesn’t yet publish which devices an Intune token holds, so Intune’s side rests on each record’s own enrollment. A device in no configured Apple organization isn’t a finding; the Apple column already says so, and its filter finds them.

Enrollment method is history, not presence: a record keeps the method it enrolled with long after the device moves on. So a record is called stale only on evidence of activity or managed state — never on enrollment type alone — and a record whose product reports a last contact of the Unix epoch is read as unknown rather than ancient. Jamf Pro, Jamf School and Intune all report whether a device is still managed.

**MDM actions work through one connection at a time**, the way Apple actions work in one organization: actions follow the records, a single device always resolves, and a bulk selection whose records span connections says so instead of guessing. Group lookups need a single connection, so the Group button appears only then.

The first combined lookup also reads each connection’s ADE device list, which on a large Jamf Pro instance can take a minute; it is kept for the session.

All Connections reads two Platform API connections to different environments separately, even when neither has a Jamf Pro web address.

## When a read fails

A device that Apple or the MDM couldn’t read shows “Couldn’t load” with the reason in its tooltip and in the inspector, never an empty answer. When a lookup ends with such devices, the status bar says how many, the filter **Couldn’t be read** finds them, and **Look Up Failed Again** reads only those devices, so the others don’t spend Apple’s per-minute limit again. A PreStage scope that couldn’t be read leaves the PreStage unknown rather than “None”, and a finding that rests on an ADE token or Apple Device Management read that failed is marked unverified, so Remove Stale Records leaves it alone. With All Connections, a device found on one connection while another couldn’t be read is marked unverified too (“Couldn’t read …”), counted with the devices that couldn’t be read, and read again by Look Up Failed Again. A device waiting in Setup Assistant keeps that finding, with the same addition. The inspector names the connection that couldn’t be read for every such device, whatever its finding. Look Up Failed Again asks Apple as a lookup of as many devices would: fewer than 15 are asked again when the organization was last read more than 5 minutes earlier; for more, the earlier read may be used, and the status bar says when it was made. **Edit › Undo Clear** brings back a list and its results after Clear.

## Reading in bulk

At 15 devices or more the Apple organization is read in bulk instead, after you confirm it. Apple allows an organization about 20 requests a minute (Checkpoint keeps to 18), and each device still costs a request for its assignment, so asking per device doesn’t scale: a few hundred devices would otherwise take the best part of an hour. Reading the whole organization costs one request per thousand devices plus one per device management service — about twenty for a typical organization — and a 389-device group completes in a little over a minute.

**AppleCare coverage** is the one thing not available in bulk, because Apple serves it only per device. In a bulk lookup that column reads "Select to load" and fills in when you select the device. **Passcode state on Jamf School** works the same way, for the same reason: it appears only in that product’s per-device record, not in its device list.

**Jamf Pro is read fifty serials per request**, computers and mobile devices side by side, so a lookup of 600 devices costs about thirty requests rather than a thousand and takes seconds. Clear Passcode reads the escrowed unlock token for the devices it is sent to, when it is sent; a lookup never carries it. The refresh after an action reads the devices’ records again and reuses the server’s lists — PreStages, sites, departments and buildings — from the lookup, re-reading PreStage scope only after a PreStage change. The refresh reads the connections and organizations the lookup read, even when the toolbar has changed since. However many devices an action changed, only those devices are read again; the organization is never read in full without asking.

Jamf School has no request quota and no pagination, and serves the whole instance in one request, so a lookup of any size costs one request there.

**Intune is read the same way**, for a different reason: Microsoft Graph documents which properties `$filter` accepts and the serial number isn’t among them, so there is no per-serial query to make. The tenant is read once per lookup, a thousand devices per page, and matched locally. Graph throttles per application, and a throttled request is retried after the delay Microsoft asks for, up to three times.

## Searching the results

The search field in the toolbar finds devices whose serial number, name or asset tag contains what you type, ignoring case; **Edit › Find Device** (⌘F) puts the cursor there. It works together with the filters: the list shows the devices that match both, and the count in the status bar says how many. A device the search hides leaves the selection, as with a filter, so an action, a bulk action or Remove Stale Records only ever reaches devices you can see.

## The inspector

Checkpoint has one main window, since every window would show the same results. Selecting a device shows its details and actions in the inspector on the right; several devices show the bulk actions. The inspector has its own button in the toolbar and **View › Show Inspector** (⌥⌘I): hiding it gives the table the whole window and keeps the selection, and showing it again brings back the same devices. With nothing selected it says to select a device. The outcome of the last action shows at the top of the inspector that started it, as long as the same devices are selected, and in the status bar.

## The Device menu

The **Device menu** holds every action of the inspector, always the same items in the same order: Open in Jamf Pro, Jamf School or Intune (⌥⌘O; more than 10 records ask first, since each opens a browser tab), the Apple actions, the record’s changes, secrets and removals (with submenus for the managed local administrator accounts and for records on other connections), the MDM commands and Check Again, each through the same confirmation as its button. An action that doesn’t apply to the selection, or with nothing selected, is listed dimmed. The confirmations live in the inspector, so with the inspector hidden the actions are dimmed and the menu offers Show Inspector to Use These Actions. The window’s subtitle names the Apple organization and the MDM connection in use, as chosen in the toolbar. While a lookup runs, or the rows are read again after an Apple action, the inspector’s actions and these menu items are dimmed: the rows they act on are still changing. Every action goes to exactly the devices its confirmation showed, even when rows change while it is open. No lookup starts while an action runs.

## Filtering the results

**Filter** narrows the list to devices matching every chosen criterion: Apple organization status, which Apple organization a device is in when several were searched, device management service, device model, order number, purchase source, PreStage or ADE profile, site or location, department and building, asset tag, installed OS version, compliance state, how long ago the device was added to its Apple organization, last enrolled, reported inventory or made contact, and conditions worth singling out — an expired MDM profile, a migration in progress, FileVault off, no passcode, no longer managed or supervised, waiting in Setup Assistant, Lockdown Mode on, a device present in one system and not the other, a record that didn’t enroll through ADE, a record whose device is unassigned in Apple, a device that couldn’t be read, a device with more than one MDM record, and, across several connections, a record missing from its assigned connection, or a stale record elsewhere. Combined with Select All, this is how a bulk action is aimed: filter to the devices with an expired profile, select them, renew.

The menu offers only what the devices in front of you actually use, with a count beside each: a list of Macs shows the four PreStages they are in rather than every PreStage on the server, and the OS versions offered are the ones the devices are running. Criteria that can’t apply to the list are left out — a Jamf School lookup offers a check-in filter but no enrollment or inventory one, having no source for either.

The date filters are presets rather than a range, and they overlap: "Less than 7 days ago" includes what reported today. "Never" means the device has a record with nothing in that field, which for last inventory usually means it hasn’t reported since enrollment.

Filtering only reads what the lookup already fetched, so it costs nothing. Warranty coverage and software update state are deliberately not filterable, and passcode state isn’t filterable on Jamf School: none is present for every row, so filtering on them would quietly exclude devices whose value had simply not been fetched.

Hiding a device also deselects it, so an action can never reach a device you can no longer see.

**Sort** by clicking a column header, and reverse it by clicking again. Rows stay in the order the serials were entered until you do. Columns sort by the text they show, so statuses group as they read and version numbers order numerically; the date columns sort by the date itself, treating a device that has never reported one as the least recently seen. Sorting is display only — it changes neither the filter nor the selection.

**Choose columns** by right-clicking the header row, and drag headers to reorder them. Beyond the defaults, more are available hidden: model, order number, purchase source, date added, Wi-Fi MAC address and IMEI from the Apple side; site and [department, building and room](#department-and-building) from Jamf Pro; the asset tag from Jamf Pro and Jamf School; and FileVault, passcode, managed, supervised and compliance state where the product reports them, plus whether a device awaits configuration in Setup Assistant and whether Lockdown Mode is on (Jamf Pro). A lookup across [several connections](#several-mdm-connections-at-once) adds the Connection and Finding columns. Every hidden column reads what the lookup already fetched, so showing one costs nothing, and the arrangement is kept across launches. Serial Number can’t be hidden — it is what identifies the rows — and, as everywhere, a column the connected product has no source for isn’t offered at all.

## Activation Lock

Reported from **Apple Business or Apple School Manager**, not from the MDM, and shown for whichever device is selected.

The row reads **Enabled**, **Disabled** or **Unknown**, and when it is enabled it says *which kind* of lock is in place — an **MDM** lock, for which a bypass code is escrowed so that clearing it doesn’t need the owner, or a **user** lock, which does. That is the part that decides what to do next.

The organization is the right source for three reasons: it knows the live state rather than what an inventory last collected, it covers Macs as well as iPhones and iPads, and it is the only one that distinguishes the two kinds of lock. Jamf Pro does report a lock boolean for mobile devices in its inventory, and Checkpoint deliberately doesn’t show it: two rows that could disagree are worse than one that is authoritative.

Apple serves this one device at a time, so it is read on selection like warranty coverage rather than in a lookup. A device whose lock state Apple won’t report reads as Unknown rather than as disabled — Apple fails that read for a device reporting an internal-only lock state, and "Disabled" would be the wrong conclusion from a failure.

**Every Wipe confirmation shows it too**, for each device the wipe goes to, whichever product sends the wipe (Jamf Pro, Jamf School, Intune or Apple Business). A wipe doesn’t remove Activation Lock: a device that is locked stays locked to its Apple Account after the wipe, and can’t be set up again until someone signs in with that account or the lock is removed. When any device’s lock is enabled, the confirmation says so before you send. The statuses are read from Apple while the confirmation is open, one device at a time within Apple’s request limit; the confirmation never waits for them, and a device still being read shows “Reading…”. A device whose read failed shows Unknown with the reason, and Try Again reads it once more; failed reads in the inspector offer Try Again too. Unknown also means the device isn’t in an added Apple organization, was released from it, or Apple didn’t report a state — never that the lock is off. A status read in the last few minutes, for example in the inspector, is shown without reading it again.

Checkpoint reports the state and nothing more: it never reads or stores a bypass code — those are escrowed with Apple and the MDM — and it offers no way to clear a lock, which neither Apple service exposes in any case.

## Device management service migration

Assigning a device to a different device management service normally takes effect on the next wipe or enrollment. Apple can instead schedule a *migration*: the device keeps running under its current service until it moves, nothing is erased, and Apple prompts the user and enforces the deadline on-device. Checkpoint shows the migration status and deadline for each device, and can schedule, reschedule or cancel one, individually or in bulk.

Deadlines can’t be more than 90 days out, and shortening a deadline, or setting one in the past, applies immediately without giving the user a chance to delay. Devices Apple reports as not migration-capable are skipped, and the option only appears when a device is eligible.

## Software updates and declarations

Jamf Pro only. Neither Jamf School nor Intune reports any of this: Intune serves update state only through a tenant-wide report export, not per device.

**Software update state** comes from the device’s own declarative status report. `install-state` is what says whether anything is pending: `none` means nothing is, and that the last update succeeded. The version, deadline and failure beside it are kept by the report long after they stop being true — a Mac that updated months ago still carries the version it was offered — so they appear only while an update is outstanding, and a remembered failure is shown as history with its date. Beta enrollment is exempt, since Apple requires that key on every report, so it is stated either way.

**Declaration status** is read from the platform’s own declaration reporting when the connection is a [Platform API](platform-api.md) one, and otherwise parsed out of the status report, where Jamf Pro flattens it into one unquoted string. Same rows either way; the platform serves it as typed JSON, so it is preferred where it is available.

Declaration status is the device’s verdict rather than the server’s intent, and the two can disagree entirely: Jamf Pro reports a Blueprint as deployed once it has handed the declaration over, while the device decides whether it can be applied. A rejected software update declaration means nothing is enforcing updates, however healthy the Blueprint looks, and the device’s reason is shown as written because it names the version at fault. Declarations are counted by outcome — active, invalid, and held but not applied — since a device can carry two dozen with one in effect.

**The enforced target** is read back from the declaration, which the status report identifies without saying what it contains, then compared against the installed OS. An enforcement the device has already met reads as satisfied rather than as a missed deadline; one still owed keeps its deadline and names what is installed instead. A target in another major release is marked as an upgrade.

Two limits. Jamf Pro won’t serve a declaration whose identifier comes from a Blueprint, so the target can’t be read when a Blueprint is what enforces the update — the deadline still appears under Software Update, and a rejected declaration is still reported, both coming from the status report. And Blueprints have no endpoint on a Jamf Pro instance, so only a [Platform API](platform-api.md) connection can name one; a direct connection shows its identifier.

## Device compliance

Reported for Jamf Pro and Intune, which reach it differently.

**Intune** evaluates compliance itself and reports it with every device, so it arrives with the lookup.

**Jamf Pro** doesn’t evaluate compliance — it relays a verdict from the vendor its Device Compliance integration points at, one device at a time. Both a direct connection and a [Platform API](platform-api.md) one can read it. Checkpoint therefore reads it when a device is selected, and names the vendor alongside the verdict, because that is who to ask when the verdict isn’t what you expect. It checks once per server whether the integration is switched on at all, so a fleet without it never pays a request per device. A device outside the integration’s scope reports nothing rather than reporting as non-compliant.

Neither is filterable. Jamf Pro’s isn’t present until a device is selected, for the same reason warranty coverage isn’t filterable, and a filter that worked on one product and not the other would be worse than none.

## Apple Device Management

Apple Business can manage devices itself (Apple Device Management, its built-in device management), and its API reports on them: which devices are enrolled, when each last checked in, its OS, FileVault and firewall state, and whether it is locked, in Lost Mode or erased. When a Business organization carries the service, Checkpoint treats it as a device source automatically — nothing to configure, since the service’s existence in the organization is the whole answer.

Its devices appear in any scope — the service belongs to the Apple organization, not to the connection popup, so a device living only in Apple’s management never reads as recordless. When one connection is selected, that connection’s record still takes the row where both exist. In a lookup across [several connections](#several-mdm-connections-at-once) it appears as **Apple Device Management** in the Connection column and participates in the findings with an exact link: the assigned service *is* the source. The inspector shows the management state for its devices. While a Mac is locked or being erased, Apple Business answers its details with a server error; the inspector says so at once (“Apple Business can’t report this Mac’s state right now.”) and doesn’t try again by itself. After a Mac is unlocked, this lasts until its next check-in, which a change sent from Apple Business, for example assigning a configuration, brings sooner. Its devices take the [Apple Business commands](#mdm-commands) — Lock Computer, Clear Passcode, Lost Mode and Wipe — sent through Apple Business; there is no MDM record to change, so record actions (delete, site, PreStage) don’t apply, and the Apple ones — assign, unassign, release — work as for any device. Apple School Manager’s API has no such service.

## Device history

Apple Business keeps an audit log, and a device’s serial number is a valid subject to ask it about. The inspector’s **History** disclosure shows the device’s life in the organization — added, assigned, unassigned, released, erased, AppleCare changes — each with the date, the administrator who acted and Apple’s category for the event, with failures marked. Categories and event types Checkpoint doesn’t know yet still read as words. **Show Full History** opens the complete timeline and pages back as far as the log goes.

The disclosure is collapsed and fetches only when opened: Apple allows an organization about 20 requests a minute (Checkpoint keeps to 18), and selecting a device already spends two of them. The events come from Apple’s own log, so they cover every console and API actor, not just Checkpoint. Apple School Manager’s API has no audit endpoint, so the disclosure is absent there. The activity log masks administrator names in recorded responses, as it masks device owners.

## Hardware identifiers

The Apple record carries more than the table shows: product type, part number, IMEI, MEID, EID, and the Wi-Fi, Bluetooth and Ethernet MAC addresses. They live in an **Identifiers** disclosure in the inspector, collapsed because they are looked up rarely, with the values selectable for copying. The model row names the color and capacity, the order row the order date, and the purchase source its customer or reseller number. All of it arrives with the record the lookup already reads.

## Department and building

Jamf Pro only, shown when a device is selected: its **department**, **building** and **room**, for computers and mobile devices alike. Both connection types serve them, at no extra request per device — the assignment comes with the record the lookup already reads, and the two lists that turn its identifiers into names are read once per lookup, alongside the sites.

A device with no assignment gets no row, as does an account that can’t read the lists. Only the assignment is read: the same record names the assigned user, which Checkpoint neither shows, exports, nor keeps in the [activity log](#activity-log).

## Asset tag

Jamf Pro and Jamf School. An editable field in the inspector, a hidden-by-default column, and a filter whose None entry finds the devices that still need tagging. The value arrives with the record the lookup already reads, and setting or clearing it works one device at a time, since a tag identifies a single device. Intune’s API carries no asset tag, so neither the column nor the field is offered there.

## Setup Assistant, Lockdown Mode and Return to Service

Jamf Pro only (11.32 and later). The inspector shows whether a device is **waiting in Setup Assistant** for Jamf Pro to finish its configuration (Jamf’s “awaiting configuration”), whether **Lockdown Mode** is on, and for an iPhone or iPad whether **Return to Service** is on. They arrive with the record the lookup already reads, so they cost no extra request. Where Jamf answers with no value, the row says Unknown rather than No. A device waiting in Setup Assistant can be found with a filter and a hidden column, and across several connections it is a [finding](#several-mdm-connections-at-once). Jamf School and Intune don’t report these states, so neither the rows nor the columns are offered there.

## FileVault state

FileVault comes from the boot volume’s encryption state in Jamf Pro’s inventory. When that state is missing or unknown, Checkpoint reads Jamf Pro’s FileVault 2 Status next, and the FileVault enabled flag only after that: the flag reads Off on a Mac whose user turned FileVault on, even though the disk is encrypted.

## Recovery secrets

Jamf Pro only. Intune holds a FileVault recovery key, but only its beta endpoint serves one, so it is left out until that isn’t the case. For Macs, Checkpoint can show the **FileVault personal recovery key**, the **Recovery Lock password**, the **device lock PIN**, and the password for each **managed local administrator account**. Unlike the actions above these are single-device only, aren’t part of a lookup, and are fetched only when you ask for one. The value appears in a sheet for as long as it is open and is never written to the table, kept on the device record, or included in an export. It can’t be selected in the sheet: **Copy** is the way to take it, and the clipboard is cleared after 60 seconds if it still holds the value.

Managed local administrator accounts are listed as Jamf Pro lists them, one row per account with its source, so a Mac carrying both a PreStage account and one created by the Jamf binary shows both under their own usernames. Viewing a password causes Jamf Pro to rotate it after the instance’s rotation time, so Checkpoint asks for confirmation first and records the view as a change.

## Updates

Checkpoint checks GitHub once a day for a newer release, and Checkpoint › Check for Updates… asks on demand. When one exists, a sheet shows its release notes; Download fetches the zip and saves it where you choose, and installing remains replacing the app in Applications — the sandbox doesn’t permit an app to replace itself. The check is one request to GitHub’s release API, sends nothing but the request itself, and can be turned off in Settings › Updates.

## Activity log

Window › Activity Log (⇧⌘L) shows what Checkpoint asked each service to do and how it answered, in two tiers: the action you requested, and each HTTP request made to carry it out. It is searchable by serial number, so you can follow one device through a bulk operation, and it records reads of recovery secrets as well as changes.

Every service is logged the same way, including Microsoft Graph. The log is held in memory only and is discarded when Checkpoint quits. Nothing is written to disk, and no secret reaches it: request headers are never recorded, sign-ins are logged without either body, and the endpoints carrying a recovery key, password, PIN or unlock token withhold their bodies entirely. Personal details are masked wherever a product reports them beside a device: Jamf School attaches an owner to every record, which in a school is a pupil, and Jamf Pro’s user and location assignment carries a name, email address, telephone number and job title. Each is masked whole rather than field by field, so nothing inside it can be missed.

![The activity log listing requests to Apple School Manager and Jamf School, with the details of the selected request below](screenshot-activity-log.png)

Copy Log and the export each come in a masked form (Copy Log, Devices Masked and Export for Bug Report), replacing serial numbers, UDIDs and hardware addresses with `<device 1>`, `<device 2>` and so on — consistently, so a device stays recognizable without being named. Use it when attaching a log to a bug report. Copy Entry copies one entry unmasked.

## Waiting and Stop

While a service asks Checkpoint to wait before trying a request again (Jamf’s or Microsoft’s “try again in 40 s”, Apple’s per-minute limit), the wait shows in the window’s status bar with a Stop button (Lookup › Stop Waiting, ⌥⌘.), which ends the wait and stops those requests. A command stopped this way reports “Stopped: n sent, m not sent.”: the devices it reached received it and are never reported as failed, and its activity log entry names the devices it didn’t reach. Deleting records and moving devices to a site stop the same way (“Stopped: n removed, m not removed.”): the records after the stop are left as they are. An Apple action stopped while Checkpoint waits for Apple’s answer was already sent; it reads “Stopped: n sent, 0 not sent.” The same holds for an Apple Business command stopped while Checkpoint watches its status (Stop in the status bar or the inspector): it was sent, and Check Again in the inspector reads its status later. An Apple action’s activity log entry says to check the devices in Apple’s portal. A stopped lookup or other action reads “Stopped before it finished.”

## Demo Mode

Demo Mode shows Checkpoint with sample data and no tenant. Turn it on from either toolbar picker or the Connection menu, or with Try Demo Mode in the hint shown while nothing is configured. While it is on, every window’s title ends in "— Demo", the main window’s status bar shows a Demo Mode badge with Turn Off, and both pickers show the demo connections, with a test tube, above your own:

- Apple: **Contoso (Demo)** in Apple Business and **Contoso Academy (Demo)** in Apple School Manager, plus All Organizations.
- MDM: **Contoso Jamf Pro (Demo)**, **Contoso Intune (Demo)** and **Contoso Academy (Demo)** on Jamf School, plus All Connections.

It starts on Contoso and Contoso Jamf Pro; All is one click away, as with your own connections. Sample Serials (or Lookup › Fill In Sample Serials) fills in all 45 demo devices. They appear the same way in every service and include the gaps a real fleet has: three iPhones Apple sends to Intune that Intune doesn’t know, a Mac with expired AppleCare, a new iPad assigned to no device management service, a Mac Apple has released that Jamf Pro still manages, a Mac Jamf Pro hasn’t heard from in over four months, and a Mac in Jamf Pro that is in no Apple organization. Three more are in Contoso’s built-in device management, to try the Apple Business commands: a Mac that answers, an iPad that never answers (so “waiting for the device” shows), and an iPhone in Lost Mode with Activation Lock on, which answers.

Lookups, MDM commands, Apple’s assignments and migrations, asset tags, sites, PreStages and record deletions all work, with the usual confirmations naming the demo connection. Recovery secrets read back obviously fake values. Everything is answered inside Checkpoint: nothing is sent to Apple, Jamf or Microsoft, and changes last until Checkpoint quits. Apple’s request limit applies only to real organizations, so demo lookups don’t wait.

Your saved connections, the ones in use and their Keychain items are left untouched; Settings › Connections still shows and edits your real connections, and Test Connection there always uses the real service. Choosing one of your own connections in a picker leaves Demo Mode. Checking for updates still works.
