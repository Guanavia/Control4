# Nexus 21 Apex Mount (LensShift)

**Status: OPEN, v0.1.0 (2026-12-28), ON THE BENCH.** Build 4, on Dave's controller: manual IP went
Online, and Home and Memory 1 moved the mount from Actions. Failed: discovery (0 found), nothing to
press in Composer's device window, no button seen in the room's Navigator page. Build 6 addresses all
three, offline-tested only. Protocol facts and evidence: `research/PROTOCOL.md`.

## Why it exists
Chowmain's `nexus21_tv_wallmount.c4z` (20210413) failed on Dave's mount: with Debug Mode on Log it
threw `Restricted path specified: /var/log/` (OS 3.3.0 limits `FileSetDir`), and with Print it showed
IR being sent although Connection Status said connected. Direct HTTP commands moved the mount, so
the mount was fine. Its Lua is encrypted, so the exact flaw is unknown. This is a clean rewrite; no
Chowmain code or files are used or stored here.

## Decisions
1. **One `uibutton` proxy with a web panel**, not a media service bound to the TV (Chowmain's way).
   SELECT (opening the panel) must never move the mount.
2. **Movement is sent once: never retried or queued**, so Stop always goes straight out.
3. **Discovery never guesses.** One Apex found on first setup is used. Several: pick from Discovered
   Mounts. After that it only follows the SAME MAC to a new address. Order: SSDP, then a check of the
   controller's /24. Later automatic rescans are SSDP only.
4. **IR is one-way**: nothing is claimed beyond "sent".
5. **No position reporting (Dave, 2026-12-28).** The mount never reported one, even after moves, so Last
   Position, its variable, the Reached events and the LED feedback were removed in build 6. If a status
   reply ever carries a position (Check Status prints it), git has the code.
6. Keypad connections 301-305 (Home, Memory 1-3, Stop) act on DO_PUSH; DO_CLICK acts only if no push
   came first, for virtual buttons that send just a click.
7. Nothing is ever logged to file.
8. **IR Output is connection 2**, shaped like the hardware-proven YAS-209 one (id 1 is reserved for
   serial in a lua_gen driver). Builds 1 and 2 had it on 1; fixed in build 3 before any install.
9. **No address ships in the driver** (Dave, 2026-12-28): `Manual IP Address` is blank by default.
10. **Two proxies**: `uibutton` 5001 (Navigator) and `keypad_proxy` 5002, because Composer's window for a
   uibutton shows only its icon, never the web panel.
11. **Entering a manual IP switches Address Mode to Manual**, and picking a discovered mount switches to
   Auto. Before build 6 a typed IP was silently ignored in Auto (Dave hit it).
12. **Discovery reads the raw reply text**, not the decoded JSON: a null POSITION may vanish on decode.
   This is the best guess at build 4's 0 found, NOT confirmed.

## Bench checklist
- [ ] Clean install, no address entered: Auto Discovery alone gets to Online (Dave's test, 2026-12-28)
- [ ] Loads in Composer; icon and documentation show
- [ ] Auto Discovery finds the mount. Does SSDP answer, or only the subnet check? (Debug Mode: Print)
- [ ] Home, Stop and Memory 1-3 from Actions, programming and a bound keypad
- [ ] Composer window of Apex Mount Keypad shows five working buttons (first keypad_proxy in this repo)
- [ ] Button appears in Navigator after un-hiding it (they start hidden); panel opens on touchscreen and
      mobile. First web view run on this system
- [ ] What `/api/mac` returns; if no MAC is read, a mount that changes address must be re-picked
- [ ] IR through an emitter

## Build
`python3 build.py` (needs `lupa`). The package name is baked into driver.xml's `controller://` paths.
