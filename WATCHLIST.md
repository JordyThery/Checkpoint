# Checkpoint: watchlist

What this app is waiting for from Apple, Jamf or Microsoft, or must recheck. Check each item when the vendor ships an update.

- **Activation Lock clearing (Apple):** clearing will only ever go through Apple’s API, when Apple offers it. When the Apple Business or Apple School Manager API gains it, propose a clear action.
- **Graph beta-only features (Microsoft):** Checkpoint ships only what is in Graph v1.0. Recheck when a beta-only feature Checkpoint could use reaches v1.0.
- **Platform API for Jamf School (Jamf):** not worth it until an inventory permission or more actions appear. Recheck when Jamf adds them.
- **Renew MDM Profile over the Platform API gateway (Jamf):** returns 200 but lists every device under `udidsNotProcessed`, so it is dimmed there. Still so on 11.34.0 (2026-11-16): the device was listed and no command was queued. Recheck after Jamf Pro updates; if fixed, undim it.
- **Jamf Pro `serverUuid` (Jamf):** findings depend on it; if Jamf drops it, classification degrades silently. Still returned on 11.34.0, direct and over the Platform API (2026-11-16). Recheck after Jamf Pro updates.
- **Non-OIDC sign-in on Jamf Cloud (Jamf):** Jamf plans to remove local Jamf Pro accounts, LDAP and SAML sign-in on cloud-hosted instances, estimated for the second half of 2027. Checkpoint's username-and-password method signs in as a local account, so it is affected. When the date firms up, mark the method as legacy in Settings and `docs/permissions.md` before it stops working.
- **Actions for Apple Business's built-in device management (Apple):** the API reads `mdmDevices` and their details only; it publishes no lock, erase, lost mode or other command. Checkpoint shows those records read-only (`docs/features.md`). When Apple adds action endpoints, propose them.
- **Jamf School's API gaps (Jamf):** compared with Jamf Pro it has no FileVault state, MDM profile expiry, software update state, recovery secrets, PreStage scope, or administrative Lock, Shut Down, Lost Mode and Clear Passcode (Clear Passcode exists only in a teacher session). Recheck when Jamf School's API changes; each one that appears is a parity gap to close.
- **Platform API rate limit (Jamf):** the gateway allows each API client 100 requests a second and answers 429 above it, with `x-ratelimit-*` headers. A lookup stays well under it, and JTKit's retry rules wait on a 429. Jamf said it may test lower limits and will announce them in the Platform API changelog; act only if the limit drops toward what a lookup sends.
