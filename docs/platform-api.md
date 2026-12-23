# Platform API

> Jamf Pro only. Jamf School has no gateway, and Checkpoint never routes it through one.
>
> See [Permissions](permissions.md) for a direct connection, and [Features](features.md) for what each feature does.

Checkpoint can talk to Jamf Pro through the [Jamf Platform API](https://developer.jamf.com/platform-api/reference/getting-started-with-platform-api) gateway instead of connecting to the server directly. This is optional: a direct Jamf Pro connection with an API client is simpler and carries every command.

> This page describes the release it ships with. What the gateway can and can’t carry changes as Jamf extends it, so opening this page from a tag shows what was true for that version.

## Setting one up

Create an **environment-scoped** integration in **Jamf Account**. Then in Checkpoint choose the **Platform API** method and supply:

- the client ID and client secret
- the gateway region
- the environment ID, found on the environment pill in the integration’s **Integration details** panel
- the Jamf Pro URL, as for any other connection

A Jamf Pro API client won’t work here — it has to be a Jamf Account integration. The region must match your environment, because gateway tokens are region-locked.

The Jamf Pro URL is still required even though requests go to the gateway: device rows link to their records in the Jamf Pro web interface, and the gateway host can’t serve those.

### Why environment scope

Environment scope is required rather than tenant scope. The Jamf Pro passthrough accepts either, but Restart and Shut Down of an iPhone or iPad run on Jamf’s platform device actions, which accept only an environment ID. Environment scope is therefore a superset, and is what makes those two commands reachable.

Most Jamf Account instances already have an environment grouping their tenants, and you can create one if not.

## What the gateway does better

Declaration status is the one thing a gateway connection reports more reliably than a direct one. Jamf Pro’s API returns the device’s declarations flattened into a single unquoted string, which has to be parsed; the platform’s declaration reporting serves the same information as typed JSON, with each failure reason structured rather than embedded in free text. Checkpoint uses it whenever the connection is a gateway one and falls back to parsing when it isn’t, so the rows are the same either way.

It costs one extra request: the platform keys devices by its own UUID rather than by the management ID the status report uses, so the serial has to be resolved first — the same lookup Restart and Shut Down already do.

## Scopes

Permissions are granted per capability on the integration, rather than per privilege as on a [Jamf Pro API role](permissions.md). The scope names below are the ones the API declares; the Jamf Account interface groups them under capability toggles, so a label there may read a little differently.

| Feature | Scope |
| --- | --- |
| Device lookup, including FileVault state and passcode state | `devices:read` |
| Software update state | `devices:read` |
| Looking up a group | `device-groups:read` |
| Sites | `sites:read` |
| Asset tag and site changes | `devices:update` |
| Department, building and room | `departments:read`, `buildings:read` |
| PreStage display and changes | `prestage-enrollments:read`, `prestage-enrollments:update` |
| PreStage filtering per ADE token | `device-enrollment-program-instances:read` |
| MDM commands, including Restart and Shut Down Computer, except the rows below | `device-actions:execute` |
| Lock, Wipe, Remove MDM Profile and Update Inventory | `destructive-device-actions:execute` |
| Enable Lost Mode, Play Lost Mode Sound and Disable Lost Mode | `device-actions:execute` |
| Deleting a device record | `destructive-device-actions:execute` |
| Redeploy Jamf Framework | `device-actions:execute`, `computer-check-in:read` |
| Restart and Shut Down (iPhone, iPad) | `devices:read` to resolve the device, plus the device actions above |
| FileVault recovery key | `disk-encryption-recovery-key:read` |
| Recovery Lock password | `recovery-lock:read` |
| Device lock PIN | `computer-device-lock-pin:read` |
| Managed local administrator accounts and passwords | `local-admin-passwords:read` |
| The rotation time quoted before a local administrator password is shown | `local-admin-passwords:update` |
| Blueprint names on declarations | `blueprints:read` |
| Declaration status, read from the platform rather than parsed, and the enforced software update target (`GET pro/v1/dss-declarations/{id}`) | `declarations:read`, plus `devices:read` to resolve the device |
| Device compliance | `device-compliance-information:read`, and `conditional-access:read` to check whether the integration is on |

Device compliance takes two scopes because Checkpoint asks two questions: whether the Device Compliance integration is switched on at all, and what it says about a given device. Without `conditional-access:read` the first answer is simply unknown, and the per-device read decides on its own.

The four secrets take four separate scopes, so granting one doesn’t grant the others. Update Inventory is sent through the Classic API’s mobile device command, which the gateway counts as a destructive device action, as it does deleting a device record. The Lost Mode commands go through Jamf Pro’s MDM command endpoint (`/pro/v2/mdm/commands`), like Lock, but the gateway counts them as ordinary device actions, not destructive ones.

## What the gateway can’t carry

**One command is unavailable over the Platform API.** Checkpoint dims it and explains why, so nothing fails halfway.

| Command | Why |
| --- | --- |
| Renew MDM Profile | Accepted by the gateway, but renews nothing: every device comes back under `udidsNotProcessed`, for computers and mobile devices alike, on an instance that renews them fine over a direct connection |

Everything else works, including lookups, PreStages, sites, Lock, Clear Passcode, Lost Mode, Wipe, Remove MDM Profile, Restart and Shut Down. A Mac’s Restart and Shut Down go through the Jamf Pro passthrough (`/pro/v2/mdm/commands`) with its management ID, as on a direct connection; an iPhone’s or iPad’s use the platform device actions. Use a Jamf Pro connection when you need to renew an MDM profile.

FileVault state, mobile passcode state, software update state, managed local administrator accounts and the group lookup were each checked over both connections and returned identical results, so there is no difference in what Checkpoint can show.

Group membership comes from the Classic endpoints, which the gateway serves under `/proclassic`. The modern computer equivalent returns bare record IDs rather than serial numbers, which would cost a request per device to resolve.

## What only the gateway can do

Blueprints are a platform feature with no endpoint on a Jamf Pro instance. A direct connection can show only the identifier a declaration carries; this one resolves it to the Blueprint’s name and links to it. Without `blueprints:read` the name is absent and the identifier is shown instead.

## Notes on gateway behavior

Two things worth knowing if you are debugging a connection with the [activity log](features.md#activity-log) open:

- The gateway fronts the Jamf Pro API under `/pro` and the Classic API under `/proclassic`, replacing the product segment rather than prefixing it. Each platform API has its own prefix too: device inventory under `/devices`, device actions under `/device-actions`.
- An unknown product prefix answers `404 page not found`, while an unknown route within a valid prefix answers `403 BAD_PERMISSIONS`. A 403 therefore doesn’t necessarily mean your capabilities are wrong.
