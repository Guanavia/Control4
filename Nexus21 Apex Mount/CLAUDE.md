# Nexus 21 Apex Mount (LensShift)

**Status: v0.9.1 (2026-12-28), PARKED BY DAVE'S CALL.** Works on his controller. It stays at 0.9 because
part of it was never tested on real equipment; whoever tests the rest can take it to 1.0.0. The tested
and untested lists are in `www/documentation/index.html` ("What has been tested"): keep them current.
Protocol facts: `research/PROTOCOL.md`.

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
3. **Which mount is used (Dave, 2026-12-28): the last one discovered**, when none is chosen yet or when
   Find Mounts is run and the chosen one is gone. A chosen mount that still answers is kept. Background
   rescans (SSDP only) follow the same MAC and never move to a different mount.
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
10. **No control window in Composer (Dave's call).** A uibutton's window shows only its icon. Build 6 tried
   a second `keypad_proxy`: its window was BLANK and Dave does not want a separate keypad item. Removed
   in build 7. Testing is from Actions. Do not retry the keypad.
11. **Entering a manual IP switches Address Mode to Manual**, and picking a discovered mount switches to
   Auto. Before build 6 a typed IP was silently ignored in Auto (Dave hit it).
12. **A device that announces itself is trusted.** SSDP replies carrying `nexus21` get 4 tries, use the
   sender's address (the reply may have no LOCATION), take the MAC from the uuid, and are refused only
   if the status has VERTICAL (a lift). Addresses from the subnet check still need STATUS and POSITION
   in the raw text. Exactly why build 6 dropped the mount is NOT known: its lines had scrolled off. The
   end of every scan now repeats what each announced device said.
13. **Changing a LIST property's items strands the old value**: Composer showed Debug Mode Off while the
   driver probably still held "Print" (inferred). Unknown values are now reset to Off at load.
14. **Say up front whether a build restarts Director** (Dave was dropped from the controller by build 6).
   Lua-only builds are safe live; proxies, connections and capabilities are not. Batch those.
15. **Icon paths in `<small>`, `<large>` and `<proxy>` start BELOW `www/`** (`icons/device_sm.png`), per
   Control4's docs and samples. `www/icons/...` showed the Control4 logo. Icons apply when an instance is
   added, not on update. The YAS-209, YAS-108 and DMX drivers also use `www/icons/...`: worth checking.
16. **Icon stays ours (Dave, 2026-12-28).** Nexus 21's logo is their trademark and this is a LensShift driver
   in a public repo; if they want it changed they can ask. `tools/make_icons.py logo.png` swaps it in.
17. **Network names are a reverse DNS lookup to `<subnet>.1`, shown as given (Dave, 2026-12-28).** His
   Dream Machine Pro returns the mount's own hostname (`omega-0000`), not the UniFi alias, which is not
   in DNS. SETTLED: take what the network gives. Not building a UniFi API lookup: it would put a
   network key in the Control4 project for a dealer-only label. A better default name is Nexus 21's to fix.
18. **Dave found that deleting the device and then updating the driver avoids the Director restart.** The
   root CLAUDE.md forbids that sequence (it emptied a project on 2026-07-27): back up first, always.

## Bench checklist
- [x] Clean install, no address entered: Auto Discovery alone gets to Online (Dave's test, 2026-12-28)
- [x] Loads in Composer; icon and documentation show
- [x] Auto Discovery finds the mount. Does SSDP answer, or only the subnet check? (Debug Mode: Print)
- [ ] Home, Stop and Memory 1-3 from Actions, programming and a bound keypad
- [x] Button appears in the Watch menu and works (build 8)
- [ ] Panel checked on both a touchscreen and the mobile app (2026-12-28: button appears in the phone app; panel buttons there not confirmed)
- [ ] Halo remote: the button does NOT appear (Dave, 2026-12-28). Likely cause, not proven: `web_view_url` needs a browser and the Halo has none (c4forums topic 42074). 0.9.1 adds five one-touch `uibutton` proxies without a web view (5002-5006: Home, Memory 1-3, Stop; SELECT sends the command). Fallback: Halo custom buttons programmed to the driver's commands
- [ ] One-touch buttons: do they show on the Halo, does one tap send one command, and do they start hidden in the room menus? Dave: no big deal if the Halo still won't show them
- [x] Our icon shows on a freshly added instance (build 10)
- [x] Network name shows next to the address (build 10)
- [x] Stop (Dave, 2026-12-28)
- [ ] Memory 2 and 3: not set up on Dave's mount, assumed to work like Memory 1 (his call)
- [ ] Two mounts on one network (no second unit to test with)
- [ ] What `/api/mac` returns; if no MAC is read, a mount that changes address must be re-picked
- [ ] IR through an emitter

## Build
`python3 build.py` (needs `lupa`). The package name is baked into driver.xml's `controller://` paths.
