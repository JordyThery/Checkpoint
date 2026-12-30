# Checkpoint roadmap

Ideas and follow-ups that need the owner’s go-ahead before they’re built. Each says why it waits.

## Session caches

- **Read ADE membership and Apple Device Management again during a session.** A combined lookup reads each connection’s ADE device list and each organization’s Apple Device Management fleet once per session. A device that moves to another service, or enrolls in Apple Device Management, after the first combined lookup is judged on the older list until Checkpoint quits. Since December 2026 a Jamf Pro connection whose tokens don’t carry Apple’s assigned service is no longer taken for the assigned one, which settles the common case (a move from Jamf Pro to Jamf School, Intune or a service outside Checkpoint). What’s left: re-read the lists when they’re older than about 15 minutes, or offer a command to read them again. Waits because it changes the decided rule that the ADE walks are paid once per session: a Jamf Pro walk can take the best part of a minute, and Apple Device Management is a whole-list read against Apple’s per-minute limit. Dropping the lists right after an Apple write was considered and left out: Jamf Pro and Jamf School only see the move after their own sync, so a read straight after the write would return the old list.
- **Lookup › Read Organization Again.** A lookup of 15 devices or more reuses the session’s organization read however old it is; the status bar now says when it was read, and a smaller lookup asks Apple again after 5 minutes. A menu command to read the organizations in scope again (the order picker’s Read Again, for any lookup) would let you refresh a large list on purpose. Waits because it is a new command: a whole-organization read costs about a minute of Apple’s quota per organization and needs the same consent as a first bulk read.

## Wording and layout

- **A released device’s finding.** The finding reads “Unassigned in Apple, yet has an MDM record”, next to the badge “Released”. For a released device it could say “Released in Apple, yet has an MDM record”. Waits because it is cosmetic: the finding and its filter are right.
- **Apple’s values in capitals.** The inspector shows some of Apple’s values as they arrive, such as RESELLER for the purchase source and MIDNIGHT for the color. Show the known ones as words (“Reseller”, “Midnight”) and an unknown one as it is. Waits for a list of the values Apple documents.
- **The serial number field in a small window.** With the inspector open in a narrow window, the buttons beside the field leave it little room. The buttons could move below the field or into a menu when the window is narrow. Waits because it changes the main window’s layout.

## Commands

- **An Apple Business command with a failed and an unconfirmed device.** When a command through Apple Business goes to several devices, one fails and another isn’t confirmed, the result shows as failed. For Jamf Pro, Jamf School and Intune, “Not Confirmed” is shown instead, because the command may have been sent. Do the same for Apple Business. Waits for a later version: it has always worked this way there, and each device’s own result is already listed.
