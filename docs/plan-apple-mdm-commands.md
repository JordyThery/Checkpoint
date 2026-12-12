# Plan: commands for Apple Business’s built-in device management

A plan, not a description of the app. No code is written yet, and nothing here is in a release. It is a file of its own because [Features](features.md) describes the release it ships with; the user pages change together with the code.

Status: waiting for Jordy’s decisions (last section). Written 2026-12-12 against Apple Business API 2.9.

## What Apple’s pages state

Read on 2026-12-12: [Execute a Device Management Command](https://developer.apple.com/documentation/applebusinessapi/create-a-mdmcommandexecution), [Get Device Management Command Execution Status](https://developer.apple.com/documentation/applebusinessapi/get-mdmcommandexecution-information), every object they link to, and the [changelog](https://developer.apple.com/documentation/apple-school-and-business-manager-api/apple-school-manager-and-apple-business-api-changelog).

- **New in Apple Business API 2.9 (2026-12-08). Apple Business only**: the pages and the changelog name no Apple School Manager version.
- **Send:** `POST v1/mdmCommandExecutions`. The body names a `commandType`, a `channel` and `targets`, all three required, and optional `commandParam`. Targets are serial numbers, at most 100 per request. Apple’s example uses `"channel": "DEVICE"`.
- **The answer to a send** (201) carries the execution’s ID, `devicesAccepted` and `devicesRejected`. Other answers: 400, 401, 403 (“Request not authorized”), 409, 422, 429.
- **Status:** `GET v1/mdmCommandExecutions/{id}`. Apple says to poll it. It returns a summary (`total`, `pending`, `acknowledged`, `error`) and, per device, the serial number, a `status`, the time the device answered and, when the command failed, the device’s error chain (description, code, domain). The example shows the statuses `Acknowledged` and `Error`.
- **Nine command types:**

| Apple’s type | What Apple says |
| --- | --- |
| `DEVICE_LOCK` | Lock a Mac or Apple Vision Pro, with an optional message and phone number. Not for `BYOD` enrollments, while a lock is pending, or when already locked |
| `ERASE_DEVICE` | Erase all content and settings. Not for `BYOD`, or while an erase is pending. Options: keep the cellular data plan, disallow proximity setup |
| `CLEAR_PASSCODE` | A supervised iPhone or iPad that has a passcode and an escrowed unlock token, and isn’t in Lost Mode. Not for `BYOD` |
| `ENABLE_LOST_MODE` | A supervised iPhone or iPad. Needs a message, a phone number or both; a footnote is optional. Not for `BYOD` |
| `DISABLE_LOST_MODE` | An iPhone or iPad. Not for `BYOD` |
| `PLAY_LOST_MODE_SOUND` | An iPhone or iPad in Lost Mode. Not for `BYOD` |
| `SET_RECOVERY_LOCK` | A Mac with Apple silicon; new and current password |
| `SET_FIRMWARE_PASSWORD` | An Intel-based Mac; new and current password |
| `ROTATE_FILE_VAULT_KEY` | A Mac; a `keyType` |

- **Lost Mode:** while a device is in Lost Mode it rejects other commands with error 12078 until Lost Mode is turned off.
- **The same release changed the device list:** `GET v1/mdmDevices` now filters by serial number, enrollment type (`ORGO`, `UAORGO`, `BYOD`), supervision and more, and the device detail gained `isSupervised`, `isAppleSilicon`, `udid` and `lastEnrollment`. Checkpoint’s note that this list has no filters is out of date; using the filters is a separate, later change.

## What Apple’s pages don’t state

Each of these is settled by the hand check, never by a guess in code.

1. **Which devices a command reaches.** No sentence says “only devices in built-in device management”. Everything points that way: the changelog says “managed devices”, and the `BYOD` enrollment type exists only in the built-in service’s device list. What Apple answers for a serial number it doesn’t manage isn’t described.
2. **The role or permission.** Neither page names one; 403 is the only hint. Apple’s user guide lists the permission **View and manage devices using built-in device management** ([default roles](https://support.apple.com/guide/business/default-roles-and-permissions-axm27678acfb/1/web/1), [API accounts](https://support.apple.com/guide/business/create-an-apple-business-api-account-axm33189f66a/web)): always on for Organization Administrator and IT Administrator, off by default for Device Enrollment Manager, the role Checkpoint’s docs ask for today. That this permission is the one the endpoint checks is likely, not stated.
3. **Lock has no PIN field.** A locked Mac asks for a PIN. Where the admin finds it isn’t stated.
4. **The values of `channel`** (only `DEVICE` appears) **and of `keyType`**, and what the separate `password` of the firmware command is for.
5. **Which devices were rejected, and why.** The send answers with a count. Whether the status lists the rejected devices isn’t stated.
6. **The status values.** Only `Acknowledged` and `Error` appear; the word for a device that hasn’t answered doesn’t.
7. **How long a command waits for a device, and how long an execution can be read.** There is no list of executions and no way to cancel one.
8. **Repeating a send.** No idempotency key. A send repeated after an unclear answer could reach the device twice.
9. **The request limit.** 429 is listed; whether these requests count toward the organization’s roughly 18 a minute isn’t stated. Checkpoint counts them.
10. **What Erase leaves behind.** The API page doesn’t say whether the device stays in the built-in service. Apple’s [user guide](https://support.apple.com/guide/business/use-the-apple-business-app-axm88c150epd/web) says Apple Business no longer manages an erased device, and that a device must be unlocked to be erased.

## Which devices

Only devices Apple Business reports in its built-in device management (`APPLE_MDM`, shown as **Apple Device Management**), in an Apple Business organization. Not “any device Apple knows”:

- Checkpoint offers the commands only on a record that came from the built-in service’s device list. A device that is merely in the organization, or managed by Jamf Pro, Jamf School or Intune, never gets an Apple command; those keep their own product’s commands.
- A serial number is never sent to Apple on the chance that Apple manages it. Apple’s pages don’t say what happens then (point 1).
- Apple School Manager has no such endpoint: nothing is offered there.
- One organization at a time, as for every Apple action. A selection spanning organizations is blocked and names them. The command resolves its organization from the record, never from the toolbar choice.
- Only visible, selected rows, as for every action.

## Which commands, in which order

JTKit’s `MDMCommand` gains a fourth product, Apple Business, next to Jamf Pro, Jamf School and Intune. Titles, consequences and confirmation rules live there; which commands Checkpoint offers and their order stay in Checkpoint.

Proposed first version:

| Device | Commands, in order |
| --- | --- |
| Mac | Lock Computer, Wipe Computer |
| iPhone, iPad | Clear Passcode, Wipe Device |
| Apple Vision Pro, Apple TV, Apple Watch | Wipe Device |

The order follows Checkpoint’s other products: the erase comes last.

| Command | Apple’s type | Consequence text (draft) | Button | Names the organization | Typed number | PIN |
| --- | --- | --- | --- | --- | --- | --- |
| Lock Computer | `DEVICE_LOCK` | “The Mac will lock the next time Apple Business reaches it. Apple sets the unlock PIN: find it in Apple Business.” (second sentence only once the hand check confirms it) | Red | Always | From 2 devices | None: Apple’s request has no PIN field |
| Clear Passcode | `CLEAR_PASSCODE` | “The device passcode will be removed.” (JTKit’s existing text) | Normal | No | No | None |
| Wipe Computer, Wipe Device | `ERASE_DEVICE` | “All data on the Mac will be erased, and Apple Business no longer manages it. This can’t be undone.” (“device” for the others) | Red | Always | From 2 devices | None |

- **Typed confirmation** follows JTKit’s rule for every app: a command that can’t be undone always names where it goes, also for one device, and from two devices asks to type their number. Erase is such a command. Lock is treated the same on Apple Business, because the admin doesn’t choose the PIN there (decision 3).
- **Confirmed means exactly that:** the approval is for one command, on Apple Business, for a number of devices. Another count is refused: “The confirmation was for 5 devices, not 9. Nothing was sent.”
- **Lock’s optional message and phone number** are two optional fields in the confirmation sheet, not stored.
- **Erase options** (keep the data plan, disallow proximity setup) aren’t offered: Checkpoint sends a plain erase.
- **A device that can’t take a command** is dimmed with the reason where Checkpoint already knows it from the selected device’s detail: already locked, or in Lost Mode (Apple’s error 12078). What Checkpoint can’t know beforehand (a `BYOD` enrollment, no escrowed unlock token) Apple refuses, and Checkpoint shows Apple’s reason for that device.
- **More than 100 devices** are sent in groups of 100, Apple’s limit, one execution each.

Not in the first version:

- **Lost Mode** (turn on, turn off, play sound): new to Checkpoint on every product, so it is a parity question first (Jamf Pro has it and Checkpoint doesn’t offer it). Proposed as the next step (decision 1).
- **Set Recovery Lock, Set Firmware Password, Rotate FileVault Key:** not proposed. Each sets or changes a secret. Checkpoint shows secrets and never sets one; Apple doesn’t state `keyType` or where a rotated key is kept; and a mistyped Recovery Lock password locks an admin out of recovery. They go on the watchlist.
- **Lock for Apple Vision Pro:** left out until one can be checked by hand.

## Role and permission

- `docs/permissions.md` will say: device commands need an Apple Business API account whose role has **View and manage devices using built-in device management**. The Device Enrollment Manager role doesn’t have it by default; add the permission to the role, or use a role that has it. Everything else Checkpoint does keeps working without it.
- This sentence is written only after the hand check confirms the permission (point 2). Until then the plan treats it as likely.
- **Without the permission**, Apple most likely refuses reading the built-in service’s devices as well. Then the device never shows as Apple Device Management and no command is offered: the feature is absent, not broken, as with every optional permission. To be confirmed by hand.
- **When Apple refuses a command with 403**, nothing was sent and nothing is repeated. Checkpoint says: “Apple Business refused the command: the API account isn’t allowed to send device commands. Add “View and manage devices using built-in device management” to its role in Apple Business.” The same sentence in the status bar, the inspector and the activity log.
- Apple’s API has no way to ask what an account may do, so Checkpoint can’t dim the commands beforehand.
- The README’s Permissions table gets the two endpoints in the same commit as the code (`ReadmePermissionsTests` checks it).

## Status, Stop and server errors

**Reading the status**

1. The send answers with the execution’s ID and how many devices Apple accepted and rejected.
2. Checkpoint then reads the status for a short time (proposed: up to 30 seconds, first after 2 seconds, then less often), and stops early once no device is pending. These reads count toward Apple’s per-minute limit.
3. Per device, in the status bar, the inspector that started it and the activity log:
   - acknowledged: “SERIAL: acknowledged.”
   - error: Apple’s description and code for that device, as written by the device.
   - not answered yet: “waiting for the device.” A warning, never a failure: a device that is off answers when it is back.
   - rejected by Apple: “Apple Business didn’t accept it”, with Apple’s reason when it gives one. If Apple gives only a count (point 5), Checkpoint says how many were rejected and lists the devices it sent, without guessing which.
4. Summary line, as for other commands: “Lock Computer: 2 acknowledged, 1 waiting for the device.”
5. The inspector of an Apple Device Management device keeps the last command of this session with **Check Again**, one status read. It is kept in memory only: Apple has no list of executions, so after quitting Checkpoint the effect is read from the device’s own state (locked, erased), which the inspector already shows.
6. Status words Checkpoint doesn’t know are shown as written, never as a failure.
7. After the command, only that device’s detail is read again.

**Stop**

- Stopped while waiting for Apple’s limit, before a group is sent: that group isn’t sent. “Stopped: n sent, m not sent.”
- Stopped while the status is read: the command was sent. The devices count as sent, never as failed, and the log entry says the status wasn’t read and to use Check Again.
- Stop never recalls a command. Apple has no cancel, and the confirmation sheet doesn’t promise one.

**Never repeated after a server error**

- The send follows JTKit’s rule for Apple writes: one attempt. After a server error (5xx) or a dropped connection it is not sent again, because Apple may have carried it out and has no idempotency key. It is repeated only after a 429, when nothing was done, and once after a 401 with a new token.
- What the user reads then: “Apple Business didn’t confirm the command. It may have been sent: check the device in Apple Business before sending it again.” Logged as a warning with the devices, not as a failure and not as sent.
- 400, 409 and 422 show Apple’s own detail; nothing is repeated.
- Status reads are reads: they follow the normal retry rules.

## Under tests, Demo Mode and docs

**Under tests**

- Command executions are refused under tests like every Apple write, before anything is sent, on both layers Checkpoint already has: `sendCommand` (the commands guard, which already covers every product) and Checkpoint’s Apple client (the Apple-writes guard, next to `submitActivity`). Each attempt is written to the attempts folder, and the release check fails on any.
- No Apple command is ever a live command: `UnderTest.liveCommands` stays Blank Push and Update Inventory, and an Apple organization never receives commands under the live switch.
- `UnderTestTests` gets one test per Apple command: refused, nothing reaches the mock server.
- The release check gets a third app fault, `apple-command-attempt`: an Erase of a made-up serial number through the Apple route, which must be refused.
- JTKit’s live-check network already refuses every non-read request to Apple (an Apple entry is always read only). It gets an explicit rule and test for `mdmCommandExecutions`, so the report names it: “Apple Business device commands are never run.”
- Unit tests use JTKit’s `MockServer` with Apple’s documented answers and made-up serial numbers. Demo connections are exempt as today: they reach the in-app demo server only.

**Demo Mode server (JTKit)**

- Today the demo Apple Business server reports no devices in built-in device management, so Demo Mode can’t show this feature.
- Add a small built-in service to Contoso (Demo): a Mac, an iPad and an iPhone, opt-in per app as with Contoso Europe, so every other app’s Demo Mode stays as it is.
- The demo server answers the device list and detail, the send and the status. It behaves as Apple documents: at most 100 serials, unknown serials rejected, a device in Lost Mode answers error 12078, a locked Mac refuses a second lock. A device first reads as pending and then acknowledged, and one sample device never answers, so “waiting for the device” is visible. Lock and Erase change the demo device’s state until Checkpoint quits.
- Apple School Manager’s demo server answers 404, as Apple would.
- One demo smoke test sends Lock Computer in Demo Mode. Nothing leaves the Mac.

**Docs, in the same commit as the code**

- `docs/permissions.md`: the paragraph above, under Apple Business.
- `docs/features.md`: an Apple Business line under MDM commands; “Apple Device Management” no longer says its devices take no commands; the Stop paragraph and Demo Mode gain the Apple wording.
- README Permissions table; `WATCHLIST.md` (the built-in device management item is rewritten to what is still missing: Lost Mode, the three secret commands, Vision Pro lock); `CLAUDE.md`’s verified Apple behavior, only with what the hand check showed; CHANGELOG.

## The release check never sends an Apple Business command

So these are checked by hand, by Jordy, with the built app and a real Apple Business organization. Nothing below is run by a script or a test.

**What is needed**

- An Apple Business organization with built-in device management turned on.
- A spare Mac with Apple silicon, owned by the organization, enrolled in the built-in service, holding nothing that matters. It gets locked and erased. Never the Mac Checkpoint runs on.
- For Clear Passcode: a spare supervised iPhone or iPad in the built-in service, with a passcode set. Without one, Clear Passcode isn’t checked and shouldn’t ship (decision 6).
- The API account Checkpoint uses, with a role that has the permission, and a way to take the permission away for step 1 (edit the role, or a second API account).

**Commands sent by hand, in this order**

| # | What Jordy does | What to look for |
| --- | --- | --- |
| 1 | Role without the permission. Look up the Mac | Does it still show as Apple Device Management? If commands are offered: Lock Computer is refused with the permission sentence, and the Mac doesn’t lock |
| 2 | Role with the permission. Lock Computer, with a message and phone number | Accepted, then acknowledged. The Mac shows the message. Where the unlock PIN is in Apple Business. Unlock the Mac |
| 3 | Mac switched off. Lock Computer, then Stop while the status is read | “waiting for the device”, then “Stopped: 1 sent, 0 not sent.” |
| 4 | Lock Computer again while the first is pending | Apple rejects it; Checkpoint shows why. Shows what a rejection looks like (point 5) |
| 5 | Mac switched on. Check Again | Acknowledged. The inspector reads Locked. Unlock the Mac |
| 6 | Clear Passcode on the iPhone or iPad | Acknowledged; the passcode is gone |
| 7 | Clear Passcode again, with no passcode set | The device’s error is shown as Apple wrote it |
| 8 | Wipe Device on the iPhone or iPad | The confirmation names the organization. Acknowledged; the device erases |
| 9 | Wipe Computer on the Mac, last | The same. Afterwards: does the Mac still show in Apple Device Management (point 10)? |

After each step, the activity log shows the request and Apple’s answer; steps 2 to 5 give the real status words (point 6).

Not checked by hand, and why: the typed number needs two spare devices of the same kind, so it is covered by unit tests and Demo Mode; a server error can’t be provoked at Apple, so “never repeated” is covered by unit tests on the mock server.

## What goes where

**JTKit** (a minor release; every app is built before tagging)

- **Apple client** (`ABM/`): sending a command execution and reading one, the short status watch on the existing poller, groups of 100, serial numbers checked before they go into a request, Apple Business only (refused before sending for Apple School Manager).
- **Requests:** the body for each offered command, `channel` `DEVICE`, Lock’s message and phone number. Message and phone number are masked in the activity log.
- **Models:** the execution (ID, accepted, rejected, summary, per-device status with the error chain), read tolerantly: every field optional, unknown status words kept as text.
- **Errors:** the 403 sentence naming the permission, “didn’t confirm, may have been sent” after a server error or dropped connection, Apple’s detail for 400, 409 and 422, error 12078 as “The device is in Lost Mode. Turn it off first.”
- **`MDMCommand`:** the Apple Business product with its titles, consequences, no PIN, which device kinds each command reaches, the confirmation and approval check, the outcomes Apple adds (acknowledged, waiting for the device, rejected) and the activity log’s Action entry.
- **Demo server:** the built-in service’s sample devices (opt-in), the device detail, the send and the status, as described above.
- **Live checks** (`JTKitLiveCheck`): the explicit refusal of Apple command executions.
- **Tests** for all of it with no real network, the CHANGELOG, and the README where a statement changes.

**Checkpoint**

- Which commands it offers for an Apple Device Management record, and their order.
- Where they appear: the inspector, the Device menu and the bulk actions, through the existing confirmation dialog and sheet (with Lock’s two optional fields).
- The one-organization rule, resolving the organization from the record, and the dimming reasons from the selected device’s state.
- The under-tests guards on both layers and the release check’s app fault.
- What is shown: the outcome in the status bar and inspector, the last command with Check Again (memory only), the Stop texts, every error through `describe(_:)`.
- Reading the device’s detail again after a command.
- Its docs, README table, watchlist, changelog, the demo smoke test, and listing the new demo devices among its demo connections.

**Order of work:** JTKit first, released; then Checkpoint on it (it also moves from JTKit 1.15.0 to the current version); the hand check before Checkpoint’s release. A new feature: Checkpoint’s next minor version.

## Decisions for Jordy

1. **Which commands in the first version.** Recommended: Lock Computer (Mac), Clear Passcode (iPhone, iPad) and Wipe (every device). Lost Mode as the next step, decided together with Jamf Pro’s Lost Mode. Never: Set Recovery Lock, Set Firmware Password, Rotate FileVault Key.
2. **“Wipe” or “Erase”.** Apple says Erase; Checkpoint says Wipe Computer and Wipe Device on every product. Recommended: keep Wipe, one name for one thing across the app, with the consequence text saying “erased”.
3. **Lock on Apple Business.** Apple’s request takes no PIN, so the admin doesn’t hold one as on Jamf Pro. Recommended: always name the organization and ask for the number from two devices, and ship Lock only if step 2 of the hand check shows where the unlock PIN is. If it can’t be found, Lock is dropped.
4. **Typing for a single device.** JTKit’s rule asks for the number from two devices; one device gets a confirmation naming the serial number and the organization. Recommended: keep that rule, the same in every app. The stricter option, typing for one device too, would be a JTKit rule change for all apps and products.
5. **How long Checkpoint reads the status.** Recommended: up to 30 seconds, then “waiting for the device”, with Check Again in the inspector for this session. A longer watch spends Apple’s per-minute limit and still can’t outwait a device that is off.
6. **Devices for the hand check.** Recommended: a spare Mac and a spare iPhone or iPad, and a command that wasn’t checked by hand doesn’t ship. With only a Mac, the first version is Lock Computer and Wipe Computer.
7. **Demo Mode.** Recommended: three new Contoso devices in built-in device management (a Mac, an iPad, an iPhone), opt-in in JTKit so only Checkpoint shows them. Checkpoint’s sample serials go from 42 to 45, and the Demo Mode text and screenshots move with it.
