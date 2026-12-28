# Nexus 21 Apex Mount (LensShift)

**Status: OPEN, v0.1.0 (2026-12-28). Offline-tested only: NOT yet run on a controller or driving the
mount.** Protocol facts and their evidence: `research/PROTOCOL.md`.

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
4. **IR is one-way**: no confirmation, position or Reached events are claimed.
5. Position comes only from the mount, never inferred from a command being accepted.
6. Keypad connections 301-305 (Home, Memory 1-3, Stop) act on DO_PUSH; DO_CLICK acts only if no push
   came first, for virtual buttons that send just a click.
7. Nothing is ever logged to file.
8. **IR Output is connection 2**, shaped like the hardware-proven YAS-209 one (id 1 is reserved for
   serial in a lua_gen driver). Builds 1 and 2 had it on 1; fixed in build 3 before any install.
9. **No address ships in the driver** (Dave, 2026-12-28): `Manual IP Address` is blank by default.

## Bench checklist
- [ ] Clean install, no address entered: Auto Discovery alone gets to Online (Dave's test, 2026-12-28)
- [ ] Loads in Composer; icon and documentation show
- [ ] Auto Discovery finds the mount. Does SSDP answer, or only the subnet check? (Debug Mode: Print)
- [ ] Home, Stop and Memory 1-3 from Actions, programming and a bound keypad
- [ ] **What POSITION says at Home and at each memory.** `matchPlace` in driver.lua guesses the wording;
      Reached events, keypad LEDs and the panel highlight depend on it
- [ ] Panel in Composer (double-click), touchscreen and mobile. First web view run on this system
- [ ] What `/api/mac` returns; if no MAC is read, a mount that changes address must be re-picked
- [ ] IR through an emitter

## Build
`python3 build.py` (needs `lupa`). The package name is baked into driver.xml's `controller://` paths.
