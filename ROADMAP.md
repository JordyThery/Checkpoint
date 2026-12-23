# Checkpoint roadmap

Ideas and follow-ups that need Jordy’s go before they’re built. Each says why it waits.

## Session caches

- **Read ADE membership and Apple Device Management again during a session.** A combined lookup reads each connection’s ADE device list and each organization’s Apple Device Management fleet once per session. A device that moves to another service, or enrolls in Apple Device Management, after the first combined lookup is judged on the older list until Checkpoint quits. Since December 2026 a Jamf Pro connection whose tokens don’t carry Apple’s assigned service is no longer taken for the assigned one, which settles the common case (a move from Jamf Pro to Jamf School, Intune or a service outside Checkpoint). What’s left: re-read the lists when they’re older than about 15 minutes, or offer a command to read them again. Waits because it changes the decided rule that the ADE walks are paid once per session: a Jamf Pro walk can take the best part of a minute, and Apple Device Management is a whole-list read against Apple’s per-minute limit. Dropping the lists right after an Apple write was considered and left out: Jamf Pro and Jamf School only see the move after their own sync, so a read straight after the write would return the old list.
