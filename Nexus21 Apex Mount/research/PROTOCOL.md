# Nexus 21 Apex: IP and IR protocol

"Confirmed" means seen on Dave's mount (2026-12-28). Everything else names its source.

## HTTP, port 80, no authentication

| Request | Result | Evidence |
|---|---|---|
| `GET /api/status` | `{"STATUS":"OK","POSITION":""}` | Confirmed. Shown blank by PowerShell; raw value not seen, probably null. Still blank after moves. |
| `POST /api/command` `{"COMMAND":"HOME"}` | moves to Home | Confirmed |
| `POST /api/command` `{"COMMAND":"MEMORY POSITION 1"}` | moves to Memory 1 | Confirmed |
| `POST /api/command` `{"COMMAND":"MEM1"}` | `{"STATUS":"ERROR","EXCEPTION":"Unknown Command!"}` | Confirmed |
| `MEMORY POSITION 2`, `MEMORY POSITION 3` | same pattern | Assumed, untested |
| `POST /api/command` `{"COMMAND":"STOP"}` | stops the mount | Confirmed |
| `IN`, `OUT`, `LEFT SWIVEL`, `RIGHT SWIVEL`, `SAVE` | | Listed by Ultamation's Crestron recipe, untested. `SAVE` may overwrite a stored position. |
| `GET /api/mac`, `/api/identity`, `/description.xml` | | Paths used by Nexus 21's IP Scanner 2.0.0; replies never seen |

Send `Content-Type: application/json`.

**The lift API is different.** Nexus 21 support's Insomnia article covers the LIFT module, whose words
are `UP`, `DOWN`, `MEM1`, `MEM2`, `MEM3`. An Apex rejects them. Lift status has `VERTICAL` and
`HORIZONTAL` instead of `POSITION`, which is how the driver tells the two apart.

## Discovery

SSDP M-SEARCH to 239.255.255.250:1900 with `ST: urn:Nexus21:service:basicevent:1`, `MX: 2`. Read from
the text inside Nexus 21's IP Scanner 2.0.0 (not run). Confirmed: Dave's mount answers all 3 requests sent. The
reply text itself has not been seen yet. The scanner expects a USN of
`uuid:4e455855-3231-4000-8000-<MAC>` and tells `nexus21-apex` from `nexus21-uch`.

## IR

The Apex uses 32-bit NEC-style codes at 38 kHz, address `00 FF`. The driver sends Home `45`,
Memory 1 `47`, Memory 2 `5A`, Memory 3 `19`, Stop `09`; patterns are in `driver.xml` and each passes
its complement check. Nexus 21 publishes them in "Hex Codes for Nexus 21 IR Remote Control"
(tvlift.com). The short `0000 006D 0000 000C` codes are for the lifts, not the Apex.
The mount has a Direct/Indirect IR switch on the back of the arm.

## Testing without Control4

Windows PowerShell:

```powershell
Invoke-RestMethod http://MOUNT_IP/api/status | ConvertTo-Json
Invoke-RestMethod http://MOUNT_IP/api/command -Method Post -ContentType "application/json" -Body '{"COMMAND":"HOME"}'
```
