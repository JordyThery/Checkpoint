# Changelog

## Unreleased

- Switching Demo Mode while devices are being read or an action runs no longer quits the app; Checkpoint asks you to wait until it has finished.
- With All Connections, a device found on one connection while another couldn’t be read is no longer reported as a mismatch or as consistent. Its finding says which connection couldn’t be read, it counts among the devices that couldn’t be read, and Look Up Failed Again reads it again. With one connection, a failed read shows as such instead of Apple’s built-in device management record.
- Look Up Failed Again, and the refresh after an action, no longer report a device whose Apple organization couldn’t be read as not being in any Apple organization.
- With All Connections, a device moved from Jamf Pro to Jamf School, Intune or another service is no longer reported as assigned to the Jamf Pro connection it left.
- A lookup of fewer than 15 devices asks Apple again when the organization was last read more than 5 minutes earlier, so a recent reassignment shows. When results come from an earlier read of the whole organization, the status bar says when it was read.
- When Intune or Jamf Pro holds two records for one serial number, the one heard from last is shown and the other is listed in the inspector under “Another Record on …”, where it can be deleted. Previously whichever the server listed first was shown, and commands could go to an old record. Such a record is never part of Remove Stale Records: the device’s finding says that the connection holds more than one record for it. The filter for such devices is now “More than one MDM record”.
- Import Serial Numbers keeps the first serial number of a file saved as “CSV UTF-8” by Excel, reads tab-separated files, and says how many lines without a serial number were skipped.
- After a connection or Apple organization is changed to another server or account, its devices looked up before the change are no longer read in the inspector, and Assign, Unassign, Release and migrations wait until you look them up again, also when the results were brought back with Undo Clear. A device whose Apple organization was removed is no longer read from another organization.
- A command that reached Jamf Pro, Jamf School or Intune but got a server error, timed out or lost its connection is now shown as “Not Confirmed”, as for Apple Business, instead of “Couldn’t Send”: it may have been sent, so check the device before sending it again. The activity log lists it as a warning.
- After a Lost Mode command that ended in an error or wasn’t confirmed, the device’s Lost Mode state is unknown until it’s looked up again, so no Lost Mode command is dimmed by an outdated state.
- The refresh after an action no longer replaces a device’s Apple data with an older read of the organization, and a device Apple no longer holds (released since that read, for example) no longer comes back from it.
- The confirmation for deleting another record of a device says which record it is, with its last contact, and that the current record stays.
- Undo Clear no longer brings back results after Demo Mode was switched on or off; the status bar says why.
- Import Serial Numbers splits each line on whichever separator comes first: a comma, semicolon or tab.
- A server address with a username or password in it is refused in Settings › Connections, and the activity log no longer shows that part of an address.

## 2.14.1 — 2026-12-18

- When a Jamf Pro, Jamf School or Intune connection is changed to another server, devices looked up before the change take no action until you look them up again.
- Lock Computer through Apple Business: a lock clears once Apple Business reports the Mac unlocked. Lock is dimmed while Apple Business can’t report the Mac’s state or a lock may still be waiting.
- One action runs at a time, and its error stays visible when you select another device.
- A PreStage or Apple management state that can’t be read shows “Couldn’t load”, and clears after a later read succeeds.
- Success messages count only what the action changed, and confirmations describe exactly what you confirm.
- Delete Record, Move to Trash and every Apple Business or Apple School Manager change go only to the connection or organization named in the confirmation.
- “MDM server” is now “device management service”, as in Apple Business.

## 2.14.0 — 2026-12-17

- Lock Computer for a Mac in Apple Business’s built-in device management, one supervised Mac at a time, with an optional message and phone number. Apple Business creates the six-digit unlock PIN and shows it only in Apple Business. The confirmation says where to find it, and that a locked Mac can’t be wiped until someone unlocks it with the PIN.
- After a Mac is unlocked, Apple Business notices only at the Mac’s next check-in. Until then, Lock Computer stays dimmed and the inspector can’t show the Mac’s state.
- In Demo Mode, the demo Mac in Apple Business’s built-in device management can be locked.
- The Wipe Computer confirmation for a Mac in Apple Business’s built-in device management now says that macOS has to be installed again before the Mac can be set up.

## 2.13.1 — 2026-12-17

- Macs in Apple Business’s built-in device management are shown as Macs again: they get Wipe Computer and the Mac’s FileVault and Firewall rows, and no longer a Lost Mode row.
- The Wipe Computer confirmation for a Mac in Apple Business’s built-in device management says where the PIN that unlocks the Mac after the erase is: in Apple Business, Devices › Inventory › the Mac, Overview.
- While a Mac is locked or being erased, Apple Business doesn’t report its state. The inspector now says so at once instead of trying for about a minute, and reads a device’s details once instead of twice.
- A command Apple Business refuses without giving a reason now says when that happens: when a device has only just enrolled, or when a Mac is already locked or has a lock waiting.

## 2.13.0 — 2026-12-16

- Device commands for devices in Apple Business’s built-in device management: Wipe Computer for Macs; Clear Passcode, Enable Lost Mode, Play Lost Mode Sound, Disable Lost Mode and Wipe Device for iPhone and iPad; Wipe Device for Apple Vision Pro, Apple TV and Apple Watch. They are in the inspector, the Device menu and the actions for several devices, and their confirmations name the organization. They need the permission “View and manage devices using built-in device management” in Apple Business.
- After a command is sent through Apple Business, the status bar shows Apple’s status, for example “Clear Passcode: 2 acknowledged, 1 waiting for the device.” While Checkpoint reads the status, Stop ends the wait; the command stays sent. The inspector keeps the last command for the device during the session, with Check Again, also for several devices that got it together. If Apple Business doesn’t confirm a command, Checkpoint never sends it again by itself. A command Apple Business refuses without giving a reason, which happens for a few minutes after a device enrolls, is shown as refused.
- Lost Mode for supervised iPhones and iPads on Jamf Pro (directly and over the Platform API) and Apple Business: Enable Lost Mode with a message, a phone number or both, and an optional footnote, Play Lost Mode Sound and Disable Lost Mode. The text is shown on the device and never stored. The inspector shows whether a device is in Lost Mode where Jamf Pro or Apple reports it, and Play Lost Mode Sound and Disable Lost Mode are dimmed with the reason when it isn’t, also for a device Apple Business doesn’t have details for yet. On Jamf Pro it goes through the MDM command endpoint and needs the privileges Send Mobile Device Lost Mode Command and View MDM command information in Jamf Pro API; over the Platform API, Device actions — Execute. Jamf School and Intune don’t offer Lost Mode through their APIs; the commands are shown dimmed with the reason.
- An action whose devices haven’t all answered yet, or that was stopped, no longer shows the success checkmark. A read that failed in the inspector or in a Wipe confirmation has Try Again. The Group and Order pickers can be resized. VoiceOver announces the Activation Lock warning when it appears.
- The Device menu lists every action of the inspector, always in the same order, including the record changes, secrets, removals and Check Again; an action that doesn’t apply is dimmed instead of left out. The window’s subtitle names the Apple organization and the MDM connection in use. The commands are under MDM Commands for every service, and Check Again shows a spinner while it reads. A confirmation with many devices keeps its buttons in view: its list scrolls.
- Demo Mode has three more sample devices in Apple Business’s built-in device management to try the new commands: a Mac, an iPad that doesn’t answer and an iPhone in Lost Mode.
- Every Wipe confirmation shows each device’s Activation Lock, read from Apple Business or Apple School Manager, and warns when it is enabled: the device stays locked to its Apple Account after the wipe. A device Apple doesn’t report on reads as Unknown, never as off. The statuses fill in while the confirmation is open; it never waits for them.

## 2.12.0 — 2026-12-03

- Restart and Shut Down for Macs on Jamf Pro, directly and over the Platform API. Restart can instead ask the Mac’s user to restart (macOS 11.4 and later), an option in its confirmation that is off by default; the activity log says which was sent.
- Jamf Pro’s Setup Assistant, Lockdown Mode and Return to Service states in the inspector, and columns and filters for the first two. Across several connections, a device that Apple and Jamf Pro agree on but that is still waiting in Setup Assistant is a finding. A state Jamf Pro doesn’t report reads as Unknown in the inspector.
- FileVault reads correctly on Macs whose user turned it on, when Jamf Pro’s boot volume state is missing or unknown.
- The device history names Apple’s newer event categories and types, including access management, roles, identity providers, invitations and webhooks.
- A read that fails is shown as “Couldn’t load” with the reason, never as an answer: the PreStage column no longer reads “None”, and the inspector’s Software Update, Passcode, Compliance and local administrator rows say when they couldn’t be read. Findings that rest on a token or Apple Device Management read that failed are marked unverified, so Remove Stale Records never acts on them.
- After a lookup, the status bar says how many devices couldn’t be read, a filter finds them, and Look Up Failed Again reads only those.
- Edit › Undo Clear brings back the serial list and the results.
- A search field in the toolbar finds devices by serial number, name or asset tag (Edit › Find Device, ⌘F). Like the filters, it decides which devices an action can reach: a selected device the search hides is no longer selected.
- The inspector can be hidden and shown without losing the selection, with the toolbar button or View › Show Inspector (⌥⌘I). With nothing selected it says so.
- The outcome of an action also shows in the inspector that started it, not only in the status bar.
- Pressing Return in the Asset Tag field asks to apply it; a tag not yet applied is marked.
- VoiceOver announces the outcome of every action and the messages in the group and order pickers; history rows, revealed keys and table placeholders read more clearly.
- The order picker says which organization couldn’t be read and offers Read Again; the group picker offers Try Again.
- Requests to Jamf, Apple and Microsoft identify Checkpoint and its version in the form Jamf recommends.

## 2.11.0 — 2026-11-28

- Every action goes to exactly the devices its confirmation showed, including Release, Assign, Unassign and the migration actions, even while rows are still loading.
- While a lookup runs, the inspector's actions and the Device menu are dimmed, with a note saying why; no lookup starts while an action runs.
- An Apple action ends as soon as Apple has done its part; the changed devices are read again afterwards, with the progress in the status bar.
- Stop ends a record deletion or site move at that point and says how many were done; the activity log records it as a warning.
- An Apple action stopped while waiting for Apple's answer is recorded as sent, not as failed.
- Clearer messages for a PreStage change that fails part of the way, a selection without MDM records, and stopped lookups.
- If one of the saved connection lists can't be read, the other still loads and Settings says which one has the problem.
- Corrected Jamf Pro privilege in the documentation: Update Inventory needs "Send Inventory Requests to Mobile Devices".

## 2.10.0 — 2026-11-02

### Lookups

- **Small lookups ask Apple for up to fifty devices at once,** using Apple’s
  new serial number filter. With several organizations in scope, a device
  barely costs anything in an organization that doesn’t hold it, so these
  lookups finish sooner and use less of Apple’s per-minute limit.
- **After an Apple change, only the changed devices are read again,** however
  many there are; the organization is never read in full without asking.
  Their AppleCare coverage loads when you select a device.
- **Renaming an Apple organization keeps what was read from it.** The next
  large lookup no longer asks to read the organization again.
- **When a service asks Checkpoint to wait before trying again,** the wait
  shows in the window with a Stop button, which ends it at once. A command
  stopped this way says what happened: “Stopped: 3 sent, 7 not sent.” The
  devices it reached are never reported as failed, and the activity log
  names the ones it didn’t reach. A stopped lookup or action reads “Stopped
  before it finished.”
- **Jamf School check-in times** are read exactly as Jamf School reports them,
  so a time near a daylight-saving change is no longer an hour off.
- **An on-premises Jamf Pro under a path** (such as `/jamf`) opens records and
  Blueprints at the right address.
- **A Keychain that can’t be read is reported as such,** instead of as a
  missing secret.

### Window and menus

- **One main window.** Every window showed the same results, so File › New
  Window is gone; File › Import Serial Numbers… (⌘O) takes its place.
- **A Lookup menu:** Look Up (⌘↩), Look Up Group…, Look Up Order… (⇧⌘O),
  Stop Waiting (⌥⌘.) and Clear List (⌘K).
- **A Device menu** with the inspector’s actions for the selected device or
  devices: Open in Jamf Pro (⌥⌘O), the Apple assignment actions and the MDM
  commands, each through the same confirmation as its button.
- **Opening more than 10 records asks first,** since each opens in its own
  browser tab.
- **A status bar** at the bottom of the window shows a lookup’s progress,
  waits, the device count and the outcome of the last action, failures
  included. It clears when the next action starts, and replaces the “Command
  Sent” message, which had to be dismissed.
- **Demo Mode is marked in the window,** with a button to turn it off.
- **Statuses read in words and badges,** not by color alone: Assigned,
  Unassigned, Released, Not in organization, expired coverage, an expired
  MDM profile, an overdue report. A dimmed action says why below it.
- **Bulk actions show their device count the same way,** e.g. “Apply Site
  (4)”. The single-device buttons read “Apply Site”, “Apply Location” and
  “Apply PreStage”.
- The Group and Order lists have a visible search field, and a double-click
  picks a group or an order.
- The link column is named “Link”; the right-click menu names the product
  the records are in.
- The Settings button left the toolbar: Settings is in the Checkpoint menu
  (⌘,).
- Import offers text and CSV files only.
- The Appearance setting is gone: Checkpoint follows the Mac’s appearance.

### Settings and the activity log

- **An Apple private key can be pasted,** or imported from any text file
  that holds it (`.pem`, `.p8`, `.txt`).
- **Copy Log and Copy Log, Devices Masked** are back in the activity log.
- Changing a connection’s service now says plainly that the stored secret is
  removed on Save.

## 2.9.1 — 2026-11-01

- **A Jamf Pro or Jamf School server URL saved without `https://` works
  again,** as it did in 2.8.1. In 2.9.0 every lookup on such a connection
  failed and Settings wouldn’t save it. Settings now shows the address with
  `https://` and saves it so at the next edit; the stored secret is kept.
  An `http://` address is still refused: change it to `https://`.
- **The Activity Log shortcut is ⇧⌘L** since 2.9.0 (it was ⌥⌘L).
- **Command confirmations ask for the PIN twice, and for the device count
  when two or more devices are selected,** since 2.9.0.

## 2.9.0 — 2026-10-31

### Findings

- **A record is called stale only on evidence:** its device is no longer
  managed there, or it was last heard from before the working record.
  Enrollment type alone no longer decides. When Apple’s assignment couldn’t
  be read, the finding is unverified rather than “Unassigned”.
- **Remove Stale Records removes exactly the records the finding names.**
- **Jamf Pro reports whether a device is managed and supervised** (columns,
  filters and inspector), as Jamf School and Intune do.
- **All Connections reads two Platform API connections to different
  environments separately.** They could collapse into one when neither had a
  Jamf Pro web address.

### Actions

- **An action on an “Also on…” record goes to that record’s own
  connection.** If that connection was removed in Settings after the lookup,
  the action is refused with “The connection this record came from is no
  longer configured. Look the device up again.” It no longer falls back to
  the toolbar’s connection, which could hold a different record under the
  same ID.
- **Records with the same ID on two connections are told apart.** Two Jamf
  Pro servers that both have record 7 no longer share one “Also on…” section
  or one removal button.
- **Every record removal is refused without its confirmation:** Delete
  Record, Move to Trash and Remove Stale Records, for Jamf Pro and Jamf
  School as for Intune.
- **The refresh after an action reads the connections and organizations the
  lookup read,** even when the toolbar has changed since.
- **A partly failed Apple write, PreStage change or location move refreshes
  the rows and says what was done,** for example how many devices moved, or
  that devices were removed from their PreStage but couldn’t be added to the
  new one.
- **The bulk Site, Location and PreStage buttons and their confirmations
  count only the devices that would change,** and are unavailable when none
  would.
- **A command that reached some devices says how many,** beside the
  failures.
- **A refused command confirmation shows why.**
- **Schedule Migration skips released devices,** as Assign and Unassign do.
- **Irreversible commands and Lock Computer are sent only with the answer to
  their confirmation.** The confirmations themselves are unchanged.

### Lookups and the inspector

- **Choosing Order… asks before reading an organization in full.**
- **The confirmation for a large group or order always appears after picking
  it.**
- **The inspector never shows another device’s history or read errors** after
  the selection changes, and the Blueprint link opens the record’s own Jamf
  Pro.
- **A revealed secret can’t be selected and copied.** Copy, which clears the
  clipboard after 60 seconds, is the only way to take it.
- **Blueprint names that couldn’t be read are tried again.**
- **The Keychain is read less often while browsing.** The main window no
  longer reads it on every redraw.

### Other

- **Upgrading from 1.x:** if the Keychain refuses to copy the Apple key, the
  move is retried at the next launch instead of leaving the organization
  without its key.
- **Under tests (the release check), record changes are refused too:**
  delete, Move to Trash, site, PreStage, location and asset tag.
- **`-JTKitSandbox NO` is an ordinary launch.** The argument is read as
  JTKit’s demo mode reads it (YES, true or 1).
- **JTKit 1.0.0.** Command and error texts follow JTKit’s wording (“can’t be
  undone”), and the activity log names Apple’s service “Apple Business”,
  also in Checkpoint’s own Action entries.

Earlier releases: see GitHub Releases.
