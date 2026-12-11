# dmx_drivers — Art-Net DMX driver set for Control4

**2026-12-11: light build 72** — offline-tested, NOT on hardware: White Mode (RGBW max
brightness), measured Color Calibration for EVERY tunable type, Multi-Emitter (Measured) type, and
the "a plain fixture is one pixel" channel model. See the last two sections.

**2026-11-17: dmx_light now handles PIXEL fixtures** (Alcon 11260 for a client job): see "Pixel
fixtures in dmx_light". Built + offline-tested, not yet on hardware. The multi-fixture/mover bench
plan below is paused, not dropped.

**Status: OPEN, v0.1.0 — ON THE BENCH (2026-10-11).** Node + one RGBW par proven on the real
controller (output, ping, channel test, colour picker, CCT, dimming, Max Brightness). Light Extras
proven NOT to render on this system; controls re-homed to Composer + programming. **Next bench
session (Dave, 2026-10-11 evening): several fixtures on one node output at different addresses,
then the moving head** (first time the mover driver is installed). See "Next bench session" below.

Spec: `dmx-artnet-driver-set-brief.md` (Dave's brief, v2). This file records status and every
decision; where it and the brief disagree, **this file wins** (several brief items were changed
by Dave's calls, listed below).

Three c4z's from one shared codebase:
- **`artnet_node`**: one universe on one node. Merges fixtures, runs every fade, sends ArtDmx
  unicast on UDP 6454, 1 Hz keepalive, frame-rate cap, ping health check, patch display.
- **`dmx_light`**: any non-moving fixture as ONE light_v2 load, including pixel fixtures (a repeated
  channel group, all pixels the same color); non-light channels via Set Control.
- **`dmx_mover`**: a moving head as ONE light_v2 load; position, beam, effects and presets on
  Extras; presets linkable to lighting scenes.

Hardware: Pknight CR011R, ColorKey MiniWash Quad 4 MKII, DazzlingStage 4x8W RGBW pars. Separate
universe from Control4's own Vibrant DMX.

## Layout and tooling

```
common/      util, artnet (packet), layouts (roles/types/built-ins/compiler), color (xy/CCT ->
             emitters), protocol (node<->fixture), extras (Extras XML), light (light_v2), fixture
             (the shared fixture engine)
artnet_node/ main.lua, universe.lua (slices, fades, overlap policy, frame), driver.xml, www/
dmx_light/   main.lua (thin), driver.xml, www/
dmx_mover/   main.lua, position.lua, presets.lua, driver.xml, www/
tools/       bundle.py, checks.py, scopecheck.py (from YAS209), make_icons.py
test/        unit.lua, scenarios.lua, c4sim.lua (offline Director), testlib.lua
build.sh     -> build/<name>/ (staged) and dist/<name>.c4z (both gitignored)
```
- `./build.sh` builds all three, then runs both test suites. **Needs `luajit`** (`brew install
  luajit`): Director runs drivers with `jit="1"` (confirmed in Control4's own DMX Light
  driver.xml), so tests run under LuaJIT for 5.1 semantics. `luac` 5.5 would accept 5.3+ syntax
  the controller rejects.
- **`bundle.py`** inlines `main.lua` + required modules into one driver.lua behind a LOCAL
  `require`, so the drivers never depend on Director's package system.
- **`checks.py`** fails the build if the Lua reads a property driver.xml does not declare, or if an
  Action's command is never handled. Both fail silently on a controller. Negative-controlled (a
  typo'd property and a renamed action command were both caught). Shared code that reads a
  mover-only property declares it with `-- @optional-properties:`.
- The 64 Custom channel properties are expanded from `<!-- @CUSTOM_CHANNELS@ -->` at build time.
- Versioning per repo rule: `VERSION` = product (0.x until release), integer `<version>`
  auto-bumped per driver only when its package changes (rebuild is idempotent, verified), both
  stamped into `@BUILD@` and logged unsilenceably on load.
- **Package files are `lensshift_artnet_node.c4z`, `lensshift_dmx_light.c4z`,
  `lensshift_dmx_mover.c4z` (Dave, 2026-11-17)**, so no generic name can collide with another
  vendor's in Composer, which keys drivers by file name. Source folders keep the short names;
  `build.sh`'s `PKG_PREFIX` makes the package name. **The file name IS the driver's identity: a new
  name is a different driver, so installed copies cannot update across a rename** (Dave removed the
  old bench instances to switch). The node finds duplicate copies of itself with
  `GetDevicesByC4iName(P.NODE_C4Z)`: change `PKG_PREFIX` and `P.NODE_C4Z` together (a wrong name is
  caught by the duplicate-node scenarios, mutation-checked). Lights and the node otherwise find
  each other only through bindings.
- **Display name (Dave, 2026-11-17): `Adv DMX Light (LensShift)`** (`<name>`; `<model>` Adv DMX Light),
  to tell it apart from Control4's own "DMX Light" driver, Chowmain-style suffix.

## Decisions (all Dave's calls unless noted)

1. **One fixture = one driver = one load.** The brief's second light_v2 "Positions" proxy and the
   `uibutton` web-view "Controls" proxy are DROPPED: each proxy shows as its own room item.
   The mover has exactly one proxy, light_v2.
2. **Mover controls on the light's Extras tab.** No web page, no hold-to-move d-pad. Position is
   **Pan/Tilt sliders** (absolute % of travel) plus nudge buttons (Fine/Medium/Coarse) and Home.
   Presets: slot list, Recall, Name, Save mode (Position only / Position + Color / Everything),
   Save, Link to Last Scene, Unlink.
3. **Positions in scenes (my design, Dave to judge on the bench):** the mover declares
   `advanced_scene_support=true` (FULL ALS), so ACTIVATE_SCENE carries the scene id. A preset
   linked to a scene id is recalled whenever that scene fires (position/beam/effects only: the
   scene owns intensity and color). `dmx_light` stays reduced ALS. Dave was unsure whether
   position needs to be in scenes at all: let the bench decide.
4. **Overlap policy:** light<->light shares channels (HTP, both told, mismatched layouts warned);
   anything touching a mover is REFUSED, the incumbent (earlier registration, kept across
   re-registers while the node runs) keeps running. After a node restart, registration order
   decides the incumbent again: in practice stable, noted in case it ever is not.
5. **Node IP must be static**, stated in the documentation and the property tooltip.
6. **Health check is ICMP ping** (`C4:CreatePingClient`, OS 3.3.1), not ArtPoll as first
   proposed: Art-Net nodes reply to ArtPoll on port 6454, which a Control4 UDP connection may
   not be listening on, so ArtPoll could have produced a false "offline". Ping cannot. If ping
   is unavailable the state stays "unknown": never reported as a failure without evidence.
7. **Snap One's light template is NOT used (my call, forced by its licence).** The template repo
   is licensed confidential, needs a Control4 licence to use, and assigns derivative works to
   Control4. This repo is PUBLIC. `common/light.lua` is our own light_v2 implementation, written
   from the public Light V2 protocol docs. Reading the template to learn protocol facts (param
   names, the PUSH_SCENE element XML) is fine; copying its code is not.
8. The brief's `Default Position` property and the Positions level mapping (1-32 = slot,
   33-100 = default) went with the Positions proxy. Home = centre of the soft limits.

## What the offline tests prove (282 checks: 125 unit + 157 scenario)

`test/c4sim.lua` runs the **built** drivers together (node + 2 pars + mover), one Lua environment
each, and reads the Art-Net bytes off the wire. Its C4 stub only has doc-verified APIs (anything
else raises), honours `bRepeat` (a one-shot fires once, no `Reset()`), queues SendToDevice with
string params, and does not fire OnPropertyChanged on UpdateProperty. Every section also fails
if any driver logged a thrown handler error.
Covered: both boot orders, color/CCT/white extraction/virtual-dimmer gamma on the wire, fades
(no level streaming, one CHANGING + one CHANGED), frame cap, 1 Hz keepalive, hold-to-ramp
buttons, 8ch Extras, every config refusal/revert, Custom mirror both ways, overlap policy all
ways, mover position/limits/invert/16-bit fades, reset + events, presets (exact restore,
position-only, cross-layout, export/import, bad import), scene links, blackout, test channel,
ping failure/recovery, duplicate node drivers, node reload, controller reboot with **no frame
differing from the restored look**.
**Mutation-tested:** disabling the overlap policy, dropping persistence restore, keepalive every
tick, removing white extraction, a one-shot frame engine, ignoring scene links and dropping the
button echo are EACH caught.
**Found by the harness, fixed:** a `nudge` field shadowing the `Pos:nudge` method (the driver
logged the error and did nothing; the new no-failures guard exists because of it); no frame
sent until the first keepalive on an all-dark rig.
**What it cannot prove:** anything about Director itself. That is the bench list below.

## Bench session (brief Phase 0), in order. Back up the project first.

**Bench found (2026-10-08): `artnet_node` was "added" but never listed; `dmx_light` listed fine.**
The node declared NO proxy. Every driver without a standard proxy still names a SELF-proxy
(ButtonTimer, LEDWizard, Chowmain, Control4's own Enttec master `ExtraVeg_ArtNet_IP_Cloud`).
Fixed in build 5: `<proxy name="Art-Net Node">artnet_node</proxy>`, category `Others` (the Enttec
master declares none and lands in Other). `checks.py` now fails any driver with no proxy
(negative-controlled). The CR011R itself is proven: Control4's Enttec set drives a par through it.
Remove/unbind that master before testing ours, or two senders fight over the universe.
**Test Channel Action REPLACED by live Channel Test properties (Dave's ask, 2026-10-08):** one
channel for 5 s could not drive a fixture with master on 1 + RGBW on 2-5. Now: `Test Channels`
(Off/1-16), `Test Start Channel`, `Test Ch 1..16` sliders (shown/hidden to match the count),
`Test Addresses` readout. Properties, not an Action, because an Action dialog is a fixed form that
applies only on OK. Overrides fixtures (not HTP), holds until Off, forced Off on every load,
flagged in Status. Bench-confirmed working. **`RANGED_INTEGER` renders as a numeric box, not a
slider**; Composer's slider types are `SCROLL` (continuous) and `TRACK` (discrete ticks), both
documented since OS 2.10 (fundamentals, Advanced Properties). Test Ch now `SCROLL` (build 11),
UNVERIFIED: no shipping driver sample uses either type. If it renders well, consider it for the
fixture drivers' level-type properties too.
**Property edits always need Composer's Set** (no driver can make the Properties tab live), so the
node's test can never be drag-live. Live sliders are only plausible on a fixture's Extras tab
(light_v2 only; the node has no light proxy, and adding one would put a fake light in the room).
Possible later: a per-fixture channel test on Extras, once the Extras tab is bench-verified.
**Bench item 1 DONE (2026-10-08):** node lists, Status reads "node answers ping" (ICMP health check
works on the controller), and the channel test drives the par through the CR011R, so UDP output,
IP and Net/Sub-Net/Universe are confirmed. Node items still open: binding (several fixtures on ONE
output), reboot behaviour, keepalive holding the look; all need a fixture driver bound.

1. **Node output:** set the IP, watch Status reach "node answers ping", Test Channel a par's
   first channel. If nothing arrives: CreateNetworkConnection is called with no type argument,
   then `NetConnect(6001, 6454, "UDP")`. Try `"UDP"` as the third CreateNetworkConnection arg,
   or a static `<connection>` in driver.xml. Confirm Net/Sub-Net/Universe mapping on the CR011R.
2. **Binding:** one node output with several fixtures bound (Director may allow only one consumer
   per provider; if so, 24 numbered outputs). Confirm `GetBoundProviderDevice` / OnBindingChanged
   give the node's device id and SendToDevice round-trips (Patch fills in).
3. **light_v2 on a par:** color picker, brightness, CCT, scene, keypad link, Room Off, voice.
   Watch that DYNAMIC_CAPABILITIES_CHANGED is honoured (a Dimmer-type layout must hide color).
4. **Extras tab:** the slider (`min`/`max`/`resolution`/`value`) and button (`buttontext`)
   ATTRIBUTE NAMES are from documented field names, not a captured sample: UNVERIFIED. Also
   whether `textfield` (preset name) renders. All in `extras.lua` `object_xml()`, one place.
   Also confirm Extras commands arrive with a `value` param (a shipping driver says yes).
5. **Mover full ALS:** put the mover in a scene; confirm PUSH_SCENE arrives, ACTIVATE_SCENE fires
   with the id, the scene applies, and a linked preset moves the head. Keypad LED tracking.
6. **Fixture facts** (then set `verified=true` in `layouts.lua`): ColorKey strobe 0 = no strobe?
   speed direction? reset hold time? DazzlingStage 4/8ch channel order from the paper manual.
7. **What the CR011R does when Art-Net stops** (hold vs blackout): reboot the controller and
   watch for a jump.
8. Reboot restore, keepalive ~1 Hz (Wireshark/DMX-Workshop), frame-rate cap, overlap warning.

## Next bench session: multiple fixtures, then the moving head

1. **Several fixtures on ONE node output** (open item from bench item 2). Bind every fixture's Art-Net
   Node input to the node's single Fixtures output. If Composer refuses a second binding, the node
   needs numbered outputs: a STRUCTURAL change, so stop and report rather than work around it.
   The node's **Patch** should list every fixture with its range.
2. **Addresses:** each fixture's Start Address matches its DIP/menu address; Footprint shows the
   range. Lights may share channels (both told, Patch says shared); anything overlapping the mover
   is refused, and Status names the collision.
3. **Moving head (dmx_mover, first install: add it new, no restart issue):** set **Pan/Tilt
   Min/Max soft limits before moving it**; choose the ColorKey layout matching the fixture's DMX
   mode (16ch preferred, both UNVERIFIED); then Aim Pan/Tilt, Nudge, Home, save a preset, Recall
   Preset from programming, link a preset to a scene. Check bench item 6 facts: strobe 0 = no
   strobe? speed direction? reset hold time?
4. If anything misbehaves: Debug Mode on, Lua output, plus the node's Patch and the fixture's Status.

## Control4's "Artnet DMX via Enttec" driver set — evaluated as a master, NOT adopted (2026-10-08)

Dave got the CR011R + a par working with Control4's own catalog set (`ExtraVeg_ArtNet_IP_Cloud.c4i`
master + `light_ExtraVeg_ArtNet_*` children, Control4/ExtraVeg, last modified 2016). That proves
the node, network and Net/Universe config independently of our drivers. Question: reuse their master
and only write light drivers? Findings from the catalog files (all `.c4i`, XML readable):
- **Master and every child have ENCRYPTED Lua** (`<script>` is ciphertext). Their binding class
  `ArtNet_DMX_CIRCUIT` (master id 1 provider, child id 1 consumer) and properties are visible; the
  **messages over that binding are not**, and are documented nowhere.
- Children: Dimmer/Relay (light), Dimmer V2/Relay V2 (light_v2, single channel), RGB and RGB-M
  (**four `light` v1 proxies**, i.e. the master + R + G + B sub-lights Dave saw). No white, no CCT,
  no color picker: the set predates light_v2 color.
- Master: one universe, `Fade Interval` 20-500 ms (default 500, 20/50 "use at your own risk"),
  universe entered as one number with Sub-Net as the high nibble (Sub-Net 1 Uni 0 = 16).
**Why not adopted:** using it means reverse-engineering an encrypted, undocumented, abandoned
protocol we can never fix or extend (16-bit pan/tilt, mover overlap refusal, color cross-fades as one
fade, keepalive/reboot restore all depend on the master), and our `artnet_node` is already built
and tested, so it saves no work. If ever wanted, the cheap way in is a spy driver: declare an
`ArtNet_DMX_CIRCUIT` provider, bind their Dimmer V2 to it, and log what arrives.

## Light driver bench feedback (2026-10-08/10)

- **Color picker, CCT and dimming work flawlessly on the par. Protect them**: any redesign of the
  fixture section must leave the color engine (`color.lua`, the mixed-emitter path) untouched, and
  the scenario checks on wire bytes are the guard.
- **`has_leds` KEPT (Dave's instinct, confirmed by the keypad BUTTON_LINK protocol).** The light's
  LED colors are what a keypad button bound to its On/Off/Toggle Button Link shows: the light sends
  `BUTTON_COLORS {ON_COLOR, OFF_COLOR}` + `MATCH_LED_STATE` down the link and answers
  `REQUEST_BUTTON_COLORS`. **Our light implemented none of the color half** (only MATCH_LED_STATE),
  and never sent `BUTTON_INFO {BUTTON_ID, ON_COLOR, OFF_COLOR, CURRENT_COLOR}` to the proxy, which
  is the likely reason the device screen's buttons were black. Fixed in light build 7: handles
  `SET_BUTTON_COLOR` / `REQUEST_BUTTON_COLORS`, persists colors, reports both ways. Defaults: On and
  Toggle blue-when-on, Off blue-when-off. Param names read from Snap One's template (facts only,
  decision 7). UNVERIFIED on hardware: that the black buttons were these, and keypad follow.
- **Fixture section REDESIGNED (Dave's call, 2026-10-10; light build 11).** Fixture Type now says
  HOW a light maps onto Control4's controls, never which product: Single Color (On/Off), Single
  Color Dimmable, Tunable White, RGB, RGBW, RGB + Tunable White, Manual Color. **The Layout dropdown
  and every light model preset are GONE**: a light is Fixture Type + Start Address + Channel Count +
  per-channel Function (Channel Map mirrors them). Known maps live in the light's documentation.
  Rules worth keeping:
  * **Capabilities still come from the channels present**, never the type, so the color engine is
    untouched; `color.lua` was not edited. Single-color types use `mix_as = "dimmer"` for the one
    type check color.lua has. **RGB/RGBW/RGB+TW all keep the color TEMPERATURE slider**: Dave's
    RGBW par does CCT beautifully by mixing (one white LED), and that must not be lost.
  * **Proven unchanged: old build vs new build, byte-identical on the wire** for a dimmer+RGBW par
    across primaries, a pastel, D65, two CCTs, dim and fade; and identical for an OLD project
    migrated on load. Re-run that A/B (scratch worktree of the previous commit + a fixed command
    script) before any change near color.
  * On/Off: light_v2 `dimmer=false`, any level outputs full, fades forced to 0.
  * Manual Color: no picker, no CCT; brightness drives ONLY the Dimmer channel (refused without one);
    every color channel is an Extras slider.
  * Type change keeps the map only if it FITS: every channel allowed AND the channels the type
    depends on are present (an RGB+TW "fit" with no RGB would show no picker); else the type's
    starting map. First version kept a white-only map on RGB+TW: caught by the new scenarios.
  * Migration on load: old type labels ("Color Par / Wash", "Strobe / Effect", "Dimmer") resolve
    from the existing channels; the Channel Map text is the source of truth (it was the only record
    of a chosen built-in); a brand-new fixture starts from RGBW's map.
  * **Composer "default color rate ... DefaultColorRateMinimum 0 / Maximum 0 ... out of range"
    (bench, 2026-10-10):** we never declared `color_rate_behavior` (default 0 = unchangeable, with
    a 0-0 range, per the proxy's documented defaults) and our DYNAMIC_CAPABILITIES_CHANGED omitted
    the rate ranges. Fixed (light/mover build 12): `color_rate_behavior` 2 in driver.xml AND every
    dynamic update restates behavior + color/brightness rate min/max; `UPDATE_COLOR_RATE_DEFAULT`
    now handled. **Rule: a dynamic capability update should restate the rate ranges every time.**
    Colour output re-checked byte-identical. UNVERIFIED: that this clears the dialog.
  * **Extras live in NAVIGATOR only** (app / touch screen), never Composer (Snap One: "Extras Tab
    located on the main Navigator screen for the Proxy"). In Composer the only route is the `Set
    Control` programming command, which Dave confirmed lists Strobe. **First bench run: no Extras
    tab in Navigator.** Evidence gathered (light build 14): Snap One's own sample
    (`docs-driverworks/sample_drivers/thermostat_v2/get extras setup.xml`) shows a button's text as
    a CHILD ELEMENT `<buttontext>`, which we had as an attribute: fixed. No public sample of a
    slider exists anywhere searched (Snap One docs, templates, GitHub code search, local drivers);
    its min/max/resolution are now written as BOTH attributes and child elements. Also answering
    `GET_EXTRAS_SETUP`/`GET_EXTRAS_STATE` (a public YeeLight driver does), and the setup XML is
    logged in Debug. If the tab is still missing: force-quit/reopen the app (has_extras is a
    capability the UI may have cached), then try a section with only a list object (the one shape
    confirmed by several shipping drivers) to split "slider XML" from "Extras at all".
  * **Build 14 bench: still no Extras tab**, although the log proves a well-formed setup is sent
    and updated, and Navigator NEVER sent GET_EXTRAS_SETUP. Suspect: has_extras never reaches the
    proxy (static driver.xml says False; only our dynamic update says True, and NO dynamic
    capability has yet been confirmed applied on hardware). Build 15 adds the **Show Proxy
    Capabilities** action: reads light_v2 proxy variable 6661 ("Light Dynamic Capabilities") via
    `C4:GetDeviceVariable(C4:GetProxyDevices(), 6661)` and prints it beside what we last sent. If
    has_extras reads False there, the dynamic path is not applied and the fix is static
    `<has_extras>True</has_extras>` (structural: batch with color_rate_behavior, one restart).
  * **Show Proxy Capabilities result (bench, build 15): the DYNAMIC PATH WORKS.** The proxy held
    has_extras=True and color_rate_behavior=2, so runtime capabilities are applied (the colour-rate
    fix is confirmed at the proxy) and Extras is NOT blocked by the proxy. **Found a new bug the
    same way:** our numeric capabilities arrived as `6.5535e+06` (the static XML values read
    `6553500`). Lua numbers through SendToProxy can be float-formatted. Build 16: `Light:notify`
    sends every whole number as an integer string. **Rule: send integers to a proxy as strings.**
    (Harness: notifies now keep `raw` (as sent) beside number-normalised `params`.)
  * **Navigator still shows no Extras tab with the proxy saying has_extras=True.** Build 16 adds a
    temporary **Extras Test** property (Diagnostics; forced Off on load): replaces the setup with ONE
    fixed object (Snap One sample list / slider as attributes / as elements / both / button) and
    logs every command Navigator sends back. One bench pass then says which shape renders. Remove
    the property once settled.
  * **Extras Test result (bench, build 16): NOTHING renders, not even Snap One's sample list shape**,
    after force-quit / restart / app update. So it is NOT our XML and NOT the proxy flag (proxy
    variable 6661 says has_extras=True). The 6.5535e+06 persisted after we sent "6553500": that
    formatting is the PROXY's own, harmless, not ours. Remaining suspect: Navigator decides on the
    Extras tab from the STATIC capability at device load and ignores the dynamic one (our static
    was False; the mover's is True; Control4's own DMX Light declares True statically).
    **Build 17 = the structural batch** (one Director restart, back up first): dmx_light static
    `has_extras` True, plus `color_rate_behavior` 2 on both drivers. If the tab then appears, keep
    static True and let the dynamic value drive it; if not, Extras for lights may not render in the
    Control4 app at all, and the next check is a touch screen or a known-good Extras driver.
  * **Build 17 result (after the Director restart): still no Extras tab, on the phone app AND a
    T4.** Navigator has never once sent GET_EXTRAS_SETUP to the driver: it does not ask and fail, it
    never asks. Every driver-side cause found is ruled out, and no working light Extras example has
    ever been seen on this system (Control4's own DMX Light declares has_extras but sends nothing).
    **Decisive test = `tools/extras_probe/`** (Dave approved): a bare light_v2 dimmer, static +
    dynamic has_extras, ONE object (Snap One sample checkbox / Hue-shape switch / list, one Action
    each), logs every proxy/UI message. Packaged by hand to `dist/extras_probe.c4z` (zip the folder's
    contents), sim-checked. Tab appears -> something in dmx_light blocks it, bisect. Nothing -> light
    Extras do not render on this system: stop, record it, and give extended channels another home
    (Set Control already works; properties need Set; a separate device was ruled out by Dave).
  * **SETTLED (2026-10-11): LIGHT EXTRAS DO NOT RENDER ON THIS SYSTEM. DO NOT RE-INVESTIGATE.**
    `extras_probe` (bare light_v2, static + dynamic has_extras, one object each in Snap One's sample
    checkbox / Hue switch / list shapes) showed NO Extras and no sub-menus on the phone app or the
    T4 (OS 4.1 Director). Its log shows the UIs NEVER sent GET_EXTRAS_SETUP: only
    SET_BRIGHTNESS_TARGET. So the documented light Extras path is dead here regardless of driver.
    Everything built for it is correct per the docs and stays (harmless; may work on a later OS),
    but nothing user-facing may DEPEND on it. **This breaks decision 2: the mover's whole control
    surface (pan/tilt sliders, nudges, presets) was designed for Extras** and must be re-homed
    before the mover's bench session. Extended light channels (strobe, program, speed) need a home
    too; `Set Control` in programming is confirmed working. Decision pending with Dave.
  * **RE-HOMED (Dave's call, 2026-10-11; build 19): options 1 + 2.** Clients reach extended
    channels and mover presets through PROGRAMMING (Set Control, Recall Preset, Set Position) on
    Custom/Experience buttons, keypads and scenes; dealers set up in COMPOSER. Mover gained `Aim Pan
    (%)` / `Aim Tilt (%)` (SCROLL; each Set moves the head; they always show the real, clamped
    position), `Nudge Size` + four Nudge Actions, `Save Mode` (was an Extras list), and Actions
    `Link Selected Preset to Last Scene` / `Unlink Last Scene` (were Extras buttons). The Extras
    Test property is removed; the Extras code stays, unused. A scenario section drives the mover
    with NO Extras command at all. Docs rewritten for both drivers. Option 3 (extra light proxies as
    live sliders) not taken; option 4 (driver-hosted web page) is for discussion only, not built.
  * **Any edit to static `<capabilities>` makes Composer demand a Director restart** (Dave hit it
    on build 12: the only structural diff was one added `<color_rate_behavior>` line). Build 13
    takes it back out; the dynamic update carries the value. **PENDING STRUCTURAL BATCH** (apply
    together, one restart, back up first): add `<color_rate_behavior>2</color_rate_behavior>` to
    the static capabilities of dmx_light and dmx_mover. Before shipping any build, diff its
    capabilities/connections/proxies against the installed build to know which kind of update it is.
    (Batch APPLIED in build 17.)
  * **MAX BRIGHTNESS (Dave: "the light wasn't as bright as it should be", 2026-10-11; build 20).**
    Root cause, measured on the wire: white extraction moved the common R/G/B part to the W
    emitter and normalised, so pure white ran W ALONE with R/G/B at 0 (one emitter of four), and
    pale colours left R/G/B headroom unused; a WW/CW pair ran constant-sum (50%/50% mid-range). New
    `Max Brightness` property (On default; shown for RGB+W or WW/CW): once W is full, the remaining
    white also comes from R=G=B (scale s = min(2/(w+maxc), 1/maxc)); WW/CW normalised to peak.
    **Proven:** Off is byte-identical to build 19 on the A/B script; On changes ONLY whitish rows
    (D65 0,0,0,255 -> 255,255,255,255; 4600K default brighter) and leaves primaries, the pastel,
    warm CCTs and dimming identical. Unit sweep: chromaticity preserved exactly under the engine's
    model (W == R+G+B white), never over full, never dimmer than Off, saturated colours unchanged.
    **Warm whites cannot get brighter while staying warm** (red is already pegged, the W LED is
    cooler): an inherent limit of an RGBW fixture, not a bug. Real W LEDs are not exactly D65, so
    very pale colours may tint slightly with On: that is what the Off setting is for.
  * **dmx_mover still has Layout + its ColorKey presets** (shared code treats Layout as optional).
    Revisit when the mover reaches the bench.

## Pixel fixtures in dmx_light (2026-11-17, light build 27) — BUILT + offline-tested, NOT on hardware

**Why:** Dave's client job uses an **Alcon Lighting 11260 RGBW, 3 ft**, whose LEDs are
individually addressable: factory address 1, RGBW per pixel in order (ch1-4 = pixel 1, ch5-8 =
pixel 2...). With "2-inch" pixel control that is believed to be **18 pixels / 72 channels:
UNVERIFIED** (Alcon's docs are unreliable: their "single pixel control" product turned out to mean
the whole fixture is one pixel). Control4's stock DMX driver needs one driver per pixel. Dave's ask:
one flexible light driver for pars, this bar, pixel tape, any RGBWW pixel layout; **movers and
animation explicitly out of scope** (still).
**Model (my design, Dave asked for a clear UX):** a fixture = **fixture channels** (the existing
Channel N rows; masters like dimmer/strobe/program) + an optional **pixel group** repeated
`Pixel Count` times, placed after `Fixture Channels Before Pixels` of the fixture channels. **Pixel
Count 1 = no pixels = exactly the old driver.** Every pixel gets the same values: still ONE light_v2
load. Composer sections: **Fixture** (Type, Start Address, Footprint, new read-only **Layout
Summary** numbered like a manual, Channel Map) / **Pixels** (Pixel Count, Channels Per Pixel 1-12,
Pixel Channel 1-12 Function/Default) / **Fixture Channels** (Channel Count now 0-32, Before
Pixels, Channel 1-32). Rows hide unless in use.
- **Channel Map text** carries the whole layout: `dimmer,strobe,18x(red,green,blue,white),program`
  (`Nx(...)`, also `N x (...)`, `N*(...)`; one group; `1x(...)` = inlined). Without a group the text
  format is unchanged character for character. Pasting it sets Pixel Count too. A pixel map on the
  mover is refused (it has no pixel properties).
- **Pixel Count 1 -> N auto-splits** the map: the longest run of color/color_extra channels becomes
  the pixel group (single-color types: dimmer + its fine), the rest stay fixture channels around it.
  So the Alcon is two edits: RGBW + Pixel Count 18. **N -> 1 flattens** one copy back in place.
- Type change on a pixel fixture keeps the count; pixel group -> the type's default map; masters the
  type allows AND that do not clash with the group are kept (single color: the master dimmer goes,
  because the dimmer now repeats per pixel).
- Validation is per ROW (fixture rows + one pixel group): a role once across both; coarse/fine must
  be in the same group; total over 512 refused with the arithmetic. 16-bit pairs are emitted per
  pixel. Extras / Set Control list a pixel role ONCE and apply it to every pixel.
- Engine change is small: `layouts.compile` expands the group into `layout.channels` (each copy
  tagged `pixel = p`, `layout.offsets[role]` = all offsets); `fixture.compute` no longer treats
  pixel copies as "repeated role -> default". **color.lua untouched.** Node needed no change.
**Proven offline:** the par A/B (8 light configs x 38 frames incl. colors, CCTs, levels, a fade, Set
Control, Manual Color) is **byte-identical** to build 20; every one of 18 pixels matches a reference
4ch par on the wire across colors, CCT, gamma, a mid-fade sample and OFF; Composer flows (1->18->1,
masters split, Before Pixels move, Channel Count growth, Channels Per Pixel growth, type changes);
zones (two drivers on one bar, exact boundary); refusals (mover overlap, >512, past universe end,
mover pixel map). Mutation: treating pixel copies as repeats is caught by 12 checks. Tests now
186 unit + 302 scenario.
**Bench next (Alcon):** confirm 18 pixels and RGBW order with the node's Channel Test (start 1, 8
channels; then the last pixel at 69-72 and nothing past it), then mark the docs row verified. Zones
are free: one driver per zone by Start Address.

## eDIDIO gateway as an output — RESEARCHED, NOT BUILT (2026-11-17)

The Alcon job's light is wired to a **Creative Lighting eDIDIO S10** (Control4's "Vibrant
DALI/DMX gateway"), not the CR011R. Our light never touches the network (it only talks to its
bound node), so supporting the eDIDIO is a GATEWAY-side change; dmx_light needs nothing.
- **Control4's own driver (`edidio_dmx_dali.c4z`, catalog v127424, Snap One): `driver.lua` is
  ENCRYPTED** (`encryption="2"`). It connects over SSL 443, creates DMX/DALI connections
  dynamically for Control4's "DMX Light" drivers, and auto-pushes a Control4-variant firmware
  (`edidio_firmware_4P_C4 ... 1.0.83`). The message protocol to its lights is undocumented, so
  binding our light to it is not viable (same conclusion as the ExtraVeg Enttec master).
- **Creative Lighting publishes the gateway protocol** (github.com/CreativeLightingAdmin/
  Control-Freak-Protocol-Public-Release, proto v1.3.2): TCP 23 or TLS 443; frame = `0xCD`, 2-byte
  big-endian length, protobuf `EdidioMessage`; keepalive within 20 s or the device drops the
  connection. **`DMXMessage` = zone 1, universe_mask 2, channel 3 (1-based start), repeat 4, level 5
  (repeated), fade_time_by_10ms 6**: the GATEWAY fades. nanopb bound 256 levels per message. TCP
  client slots: **4, or 3 while Art-Net/sACN holds one**, so a second client beside Control4's driver
  fits. If the device's **Secure Session** is on, a client must log in (NONCE + secure_login, role
  CONTROL); whether Control4's driver turns it on is UNKNOWN.
- **Art-Net/sACN:** Creative Lighting's spec sheet lists the S10 as an "Art-Net 4 Node", and the
  proto's slot comment confirms Art-Net/sACN exist in firmware, but nothing public documents
  enabling it or the universe-to-line mapping, and whether the Control4-variant firmware keeps it is
  unknown. Not in the user manual (pdftotext found no mention).
- **Open on site:** does Control4's eDIDIO driver also run other DMX loads on that line, and does it
  rewrite the whole universe (which would clobber another client) or only its own channels?
Options put to Dave: (1) zero-code test, point `artnet_node` at the eDIDIO's IP and use Channel
Test; (2) build a native eDIDIO output driver speaking DMXMessage, with the same fixture binding as
the node so any light binds to either; (3) bind to Control4's driver: not viable.
**CORRECTION, same day: (3) IS viable.** Control4's own **DMX Light Driver (`control4_dmx_light.c4z`,
OS 3.3.0+) is NOT encrypted**, so the gateway protocol is readable from the light side (protocol
facts only; the code is Snap One copyright, decision 7 applies):
- Light connection id **1 "DMX Device"**, control (type 1), consumer, class **`DMX_DLG`**,
  `autobind` True. **The gateway is chosen by this BINDING in Connections**, which is why the light
  has no gateway property (Dave noticed). Autobind presumably binds it when there is only one
  gateway: with two, check the binding by hand. **Line** is the `Gateway Line` property, a list
  built from the gateway's DMX lines and auto-picked when there is only one.
- Light -> gateway, `C4:SendToProxy(1, cmd, params)`, every message carries `LINE` and
  `DEVICE_ID`: **`DMX_LEVEL {TIME = fade ms, [channel] = value, ...}`** (the gateway fades) and
  **`DMX_QUERY {[channel] = true, ...}`**.
- Gateway -> light: **`LINES_INFO {[line] = "DMX"|"DALI"|...}`**, **`NETWORK_STATUS {STATUS}`**
  (online), **`DMX_LEVELS {[channel] = value}`** (query reply; arrives via ExecuteCommand).
- UNVERIFIED: that `[channel]` is the absolute DMX address 1-512 (likely: their per-color Channel
  properties are absolute), and that the gateway merges per channel with Control4's own lights.
So the cleanest design: dmx_light gains a SECOND input, `DMX Gateway` (DMX_DLG); whichever input
is bound decides the output. Adding a connection is STRUCTURAL (Director restart).
**BUILT (Dave approved, 2026-11-17; light build 34) — offline-tested, NOT on hardware.**
- Connection **id 2 "DMX Gateway"**, class DMX_DLG, consumer, NO autobind (deliberate: a project
  with both an Art-Net node and a gateway must not get both inputs bound by Composer). Property
  **`Gateway Line`** (DYNAMIC_LIST from LINES_INFO's DMX lines; persisted). **ALWAYS shown (Dave):**
  like Control4's DMX Light it lists only valid lines but always shows what the fixture is on.
  **Bench (2026-11-17): it listed lines 1 AND 2 on a gateway with no line 2.** Cause: LINES_INFO
  never arrived, and the "unknown" fallback was a hard-coded {1, 2}. Fixed: until LINES_INFO arrives
  only the current setting is listed, Status says the lines are not reported yet, and EVERY gateway
  message (bar level replies) is logged unsilenceably. OPEN: when Control4's eDIDIO driver sends
  LINES_INFO. Its own light never asks, so the gateway pushes it, apparently on connecting to the
  eDIDIO; a light bound afterwards may wait until the next connect. Test: run the gateway's
  `Connect to Edidio` action and read the Lua output. Gateway Line now sits ABOVE Start Address.
- **Both inputs bound = refused** in Status; nothing is sent to either. Unbinding one hands over to
  the other with the current look.
- Each change is ONE `DMX_LEVEL` with absolute channels and `TIME` = the fade (the gateway fades;
  no streaming). Line/address/footprint changes send 0 to channels no longer driven
  (`gw_written`, persisted). `NETWORK_STATUS` false -> light offline; back true -> full resend.
  Gateway messages accepted via the binding AND ExecuteCommand, as Control4's light does.
- **No overlap policy on a gateway** (the node's refusal/sharing logic cannot see it): documented.
- 16-bit pairs fade as two independent channels on the gateway (a possible low-end step on a 16-bit
  dimmer; irrelevant to the Alcon, which is 8-bit).
- Tests: 2 gateway scenario sections (fake gateway replays DMX_LEVEL per line; every pixel on the
  gateway matches a reference par on the node); par A/B still byte-identical; mutations (no release
  of old channels, no resend on reconnect) both caught. 186 unit + 388 scenario.
- **Bench check first:** that `[channel]` is the absolute address (a test light at a known address
  on the same line as a Control4 DMX Light), and that our light and Control4's coexist on one line.

## Option 4: driver-hosted web page — RESEARCHED, NOT BUILT (2026-10-11, discussion only)

Dave asked whether Control4's own rich config pages (Core5, Lux keypads) are web pages, whether we
can build drivers like that, and whether they really show in Navigator. Findings, from Snap One's
published docs (uibutton proxy protocol, DriverWorks API/fundamentals):
- **Composer: no.** Those Core5 / keypad editors are Composer's own compiled UI (managed .NET
  `Control4.Designer.*` modules; see better_composer/CLAUDE.md), not driver pages. A third-party
  driver cannot add a pane to Composer. Its Composer surface is properties (incl. SCROLL, TRACK,
  LINK), Actions and programming. A `LINK` property opens a URL in the dealer's browser, so a
  driver CAN host its own setup page (`C4:CreateServer`, OS 2.10+, TCP/HTTP on the controller) and
  link to it from Composer: a real, if unusual, route to a rich dealer UI. LAN only.
- **Navigator: yes, documented and long-standing.** The **`uibutton` proxy ("Experience button")**
  supports an HTML WebView: capability `web_view_url` (OS 2.10+), and with
  `controller://driver/<c4z name>/...` the page is served from the driver's own `www/` folder in the
  .c4z. **JavaScript API** (Navigator 321.46+, OS 3.1.3+): the page can `sendCommand` to its own
  driver, `subscribeToDataToUi`, `subscribeToVariable`, over the normal channels, so it works
  remotely in the mobile app too (`mobile_web_view_enabled`). T4 browser: Gecko/Firefox 96.
  4-tap on the header opens a JS console.
- **Rules Snap One attaches:** uncertified, the developer self-certifies on T3/T4/mobile browsers
  and owns all support; Snap One may decline to list it and support may tell a dealer to remove it.
  For our own installs that is acceptable.
- **What it would mean here:** a live pan/tilt pad (including press-and-hold, which Extras could
  never do), live strobe/effects, preset buttons, per-fixture panels. Crucially it need not be one
  per fixture: ONE separate "DMX Control" uibutton driver per room/system could address every
  fixture via SendToDevice, which keeps decision 1 (one fixture = one load) intact and adds one
  Experience button, not one per light. UNVERIFIED on this system: nothing web-view has been run
  here. **Positive control first, before any build:** add Snap One's
  `docs-driverworks/JS Demo Driver/JavascriptAPIDemo.c4z` and check it on the T4 and the app
  (the Extras saga is the lesson: confirm the UI path with a known-good driver before writing ours).

## Carried-over lessons applied (from YAS209)

Repeating timers pass `bRepeat=true`; every C4 call used was checked against Snap One's published
API; misconfiguration logs through `C4:ErrorLog` regardless of Debug Mode; the Channel Map mirror
cannot echo-loop (UpdateProperty does not fire OnPropertyChanged, and init reads properties once);
structural changes (proxies/connections) must be batched and backed up before install.

## Out of scope (brief 13)

QLC+ link, sACN, ArtPoll discovery, multi-element scenes beyond what full ALS gives the mover,
Amber/Lime/Cyan in color mixing (they are Extras sliders), per-pixel color / pixel mapping
(pixel FIXTURES are supported, all pixels one color), Control4-generated chases.

## White handling on RGBW vs tunable white — RESEARCHED (2026-11-18), decision pending

Dave on the Alcon (RGBW): the temperature slider "works" only by mixing R/G/B into the white,
which is not accurate without a spectrometer; his instinct is that an RGBW fixture's white should
be the white LED alone, dimmed, not tuned. Findings:
- **Control4's own DMX Light Driver (`control4_dmx_light.c4z`, readable) declares
  `supports_color_correlated_temperature = false` for RGB AND RGBW.** Colour temperature is only
  declared for modes with real warm/cool white emitters: Tunable White, RGB + Tunable White, RGBW
  with Tunable White, the table-based RGBTW, and HSIC/IC. So Control4 does NOT offer a temperature
  slider on an RGBW fixture at all.
- **Its RGBW white comes from the colour picker:** `ColorXYtoRGBW` converts the picked xy to
  hue/saturation (`C4:ColorXYtoHSV`), puts `W = 255 x (1 - saturation)` and scales R/G/B by
  saturation, then `White Mixing Ratio` scales W. At the picker's white point (saturation 0) the
  output is **the white LED alone**, R/G/B at 0; dimming then moves only W. Dave's instinct matches
  Control4's behaviour exactly.
- **Ours differs in two ways:** (1) RGB/RGBW types keep the temperature slider (decision recorded
  2026-10-10 because the par mixed CCT "beautifully"); CCT on RGBW = kelvin -> xy -> R/G/B, then the
  common part moves to W. (2) The engine assumes the W LED IS the D65 white of R+G+B. A real W LED
  is usually 3000-6500 K, so "white" picks get R/G/B added to bend W towards D65, and Max Brightness
  On adds R=G=B on purpose. That is the inaccuracy Dave sees.
- **Proposed (not built): a per-fixture choice, `White Control` = Mixed (tunable, today's
  behaviour, default so the par is unchanged) / White LED only (Control4's behaviour): no
  temperature slider (supports_cct false, a DYNAMIC capability, no restart), and the picker's white
  point drives W alone.** Optionally a `White LED Temp (K)` so the engine treats the W LED's real
  colour, not D65, as white (needs the Alcon's W spec). Guard: the par A/B must stay byte-identical
  with the default.
- Comparison test available on site: a Control4 DMX Light in RGBW mode on the same gateway line
  shows exactly what Navigator offers without a temperature capability.

## Wide-gamut / multi-emitter fixtures (ETC x7-style) — RESEARCHED (2026-11-18), nothing built

Dave asked whether Control4's colour picker is locked to RGBWW, given 7-8 emitter fixtures (ETC).
- **Not locked.** Light V2 carries colour as **CIE 1931 xy** (+ a mode flag: 0 full colour, 1 CCT).
  No capability declares a gamut, emitter count or RGB/RGBW type (Snap One Light V2 proxy docs:
  snap-one.github.io/docs-driverworks-proxyprotocol-lightv2). Mapping xy onto emitters is entirely
  the driver's job. The docs warn that hue/saturation (presets) "is confined to the sRGB gamut",
  and C4's conversion helpers take a gamut ("srgb", "rec2020", "custom").
- **Not documented: what xy range Navigator's picker can actually produce** (it may be sRGB-bound
  even though the protocol is not). Check on site: pick the most saturated green/cyan and log the
  xy our driver receives (Debug Mode).
- **Control4's own DMX Light** handles such fixtures by letting the FIXTURE mix: HSIC and IC modes
  send hue/saturation/intensity/colour-temperature channels, which ETC-class fixtures accept.
- **Ours today:** colour mixing uses R/G/B/W/WW/CW only; Amber, UV, Lime, Cyan are Set Control
  channels (brief: out of scope). True n-emitter mixing from xy needs each emitter's measured
  chromaticity and output, and has many valid solutions per colour; it is a real project, not a
  property. The practical routes: (1) an HSIC/xy fixture-mode type that sends the fixture's own
  colour channels; (2) n-emitter mixing from published emitter data.

## Fixture types follow Control4 + RGBWW option + Extended Range (2026-11-18) — BUILT, offline-tested

Dave's decision after the RGBW and wide-gamut research above (supersedes the 2026-10-10 "RGBW keeps
the temperature slider" decision and the 2026-10-11 Max Brightness property):
- **RGB, RGBW, RGBWW, Tunable White behave like Control4's own DMX Light.** Temperature slider only
  with a CCT channel or warm + cool whites (`supports_cct = has_cct or has_ww_cw`). RGBW: picker
  only; the picker's white is the W LED alone (white extraction, normalised to peak, no R=G=B
  top-up). Tunable white pairs always run the stronger LED at full (Control4's
  ColorCCTtoMaxChannels). RGBWW: colour from RGB only, temperature from whites only. A light with
  no colour yet starts at D65 (plain white) when it has no temperature control, not at 4600K.
- **Max Brightness RETIRED** (property removed from light and mover). **`Tunable White Mode`**
  (RGBWW only): Standard Tunable White Fixture (default) / RGB White Mixing (RGB adds the same
  temperature on top of the whites; colours untouched).
- **RGBWW = RGBTW (Dave's rule, root CLAUDE.md).** Composer label is "RGBWW"; the old label
  "RGB + Tunable White" migrates on load (legacy_type), channels kept.
- **New type `Extended Range / High Color Gamut`** (route 1 from the research: the FIXTURE mixes).
  Roles Hue, Hue Fine (16-bit, fades as a pair), Saturation added; needs Dimmer + Hue + Saturation,
  CCT optional. Colour -> HSV hue/sat (transfer-encoded RGB, the usual HSV) in a chosen space:
  `Color Space` sRGB (Control4 standard) / Rec. 2020 / Custom (`Custom Primaries` rx,ry,...; bad
  entry -> Status + sRGB), matrix built from primaries + D65 (unit-checked against the published
  sRGB matrix). `Hue Offset (deg)`; `CCT In Color Mode` (255 as Control4). CCT request -> sat 0 +
  CCT channel. Limits documented: picker gamut unknown; hue-channel fades sweep through hues.
- **A/B vs build 34:** 35 of 38 rows byte-identical. The 3 that differ are intended: RGBW/RGB
  default-colour and D65-white rows (W LED alone; plain white instead of 4600K). Tests 218 unit +
  407 scenario.
- UNVERIFIED on hardware: everything above; and real HSIC hue conventions vary per fixture (hence
  Hue Offset).

## On/Off did not work (bench, 2026-11-21) — FIXED, structural

Dave: the light dimmed to 0 but the device On/Off switch did nothing, so lighting scenes that
turn it OFF (they use On/Off, not dim-to-0) could not turn it off. Cause: **`<on_off>` was never
declared** (light_v2 treats it as absent), although ON/OFF/TOGGLE/RAMP_TO_LEVEL were always handled
in light.lua. Compared with Control4's own DMX Light, which declares `on_off` and `ramp_level`.
Fixed in dmx_light AND dmx_mover: both declared statically in `<capabilities>` and in every
DYNAMIC_CAPABILITIES_CHANGED. **Static capability edit = Director restart on update** (back up
first). Scenario checks both declarations. Other Control4 capabilities we still do not declare
(`supports_default_on`, `has_preset`, `brightness_on_mode_*`, `load_group_support`) are not needed
for On/Off; revisit only if a specific control is missing.

## Driver Version showed a stale build (bench, 2026-11-21) — FIXED

Dave read "build 37" in Composer while build 43 was installed. Cause: a property's driver.xml
`<default>` applies only on FIRST install; updates keep the stored value, and our drivers never
wrote Driver Version at runtime (YAS209 does, with UpdateProp). So every update since the first
lensshift_ install (build 37) displayed 37. Now light, mover and node write it on every load;
scenario feeds a stale value and checks it is replaced. **The trustworthy build number is the
"loaded v0.1.0 (build N, ...)" line in the Lua output.**
The same update RESTARTED Director: build 42 (`on_off` in static `<capabilities>`) was the
structural change, and it was first installed in this update.

## Scenes turned the light ON but never OFF (bench, 2026-11-21) — dmx_light now FULL ALS, structural

Debug log of a scene Off: `SET_BRIGHTNESS_TARGET {LIGHT_BRIGHTNESS_TARGET=100, RATE=750}`. Under
reduced ALS the lighting agent computes a scene's off side itself (the project stores NO levels for
an OffToggleScene: better_composer capture 17->18), and for our light it computed 100. Our
reports back to the proxy were checked in the sim and are correct (100 + exact xy on arrival, 0
after an off), so the fault was not state tracking. **Supersedes decision 3 ("dmx_light stays
reduced ALS"):** the light now declares `advanced_scene_support` True / `reduced_als_support`
False, exactly as Control4's own DMX Light, so the agent pushes each scene (off side included) with
PUSH_SCENE and fires it with ACTIVATE_SCENE; light.lua runs the elements (the mover's path).
Element field names cross-checked against Control4's own parser (delay, rate|brightnessRate,
level|brightness, brightnessEnabled, colorEnabled, colorRate, colorX/Y/Mode); its brightness/
colour PRESET ids (brightnessPresetID, colorPresetID) are NOT resolved by us yet: if a pushed
scene uses presets, the Debug log's PUSH_SCENE ELEMENTS will show it. **Structural: Director
restart on update.** Scenario: push an on scene and an off scene, fire both, wire goes dark.
**Presets (Dave: "all scenes use brightness and colour presets"), same day, light build 46.** Pushed
elements carry `brightnessPresetID`, `colorPresetID`, `colorPresetOrigin`; their level/colour
values are not authoritative. As Control4's own DMX Light does, the light asks its proxy
`C4:SendUIRequest(proxy, "GET_SETUP", {})` and reads `<brightnesses><brightness id level/>` and
`<colors><color origin id color_x color_y [color_mode]/>` (ATTRIBUTES). Ours resolves when the
scene FIRES (Control4's resolves at push), so an edited preset needs no re-push. Unknown preset ->
element's own values + unsilenceable log line. Debug Mode logs the GET_SETUP XML. UNVERIFIED on
hardware: the exact GET_SETUP attribute names (taken from Control4's parser). Scenarios: preset
scene on, 'Off' preset scene off, edited preset without re-push, unknown preset; mutation (no
resolution) caught.

## Control4 DMX Light parity (Dave: "emulate exactly how C4's DMX light works, with our channel
## topology"), 2026-11-21, light build 49 — BUILT, offline-tested, structural

Inventory of Control4's `control4_dmx_light.c4z` (readable; facts only, decision 7) vs ours, then
the gaps closed in light.lua (shared, so the mover gets them too):
- **Commands added:** UPDATE_BRIGHTNESS_ON_MODE (ON goes to its level: Control4's GetPresetLevel),
  UPDATE_BRIGHTNESS_PRESET (cache; on-mode level follows; DELETED clears), UPDATE_COLOR_ON_MODE
  (on preset + dim/fade preset; origin 0 = none), UPDATE_COLOR_PRESET (ids 1/2 = default On/Off
  colours; updates matching on-mode presets), COLOR_SEQUENCE_COMMAND (X Y [BRIGHTNESS] TIME
  COLOR_MODE), SET_ALL_LED (COLOR to every button LED), DO_PUSH/DO_CLICK/DO_RELEASE on link
  bindings 300-302, PROTOCOL_COMMAND (ignored), UIRequest GET_BUTTON_LINK_BINDING_UP/DOWN/TOGGLE
  (`<BUTTON_LINK_BINDING_TOGGLE><ID>302</ID>...`).
- **Turn-on / turn-off colours (Control4's SetBrightnessTarget):** a level command with no colour of
  its own takes, when turning ON from off, the colour picked while off, else the colour on-mode
  preset, else colour preset 1; when turning OFF from on, the dim preset, else colour preset 2.
  Only on lights with colour or temperature. Presets seeded from GET_SETUP on load.
- **Capabilities added (static, light + mover):** level_target, has_preset, supports_default_on,
  min_max False, buttons_are_virtual, num_buttons 0, hide_proxy_events/properties False,
  brightness_on_mode_preset/previous, color_on_mode_previous/preset/fade.
- **Deliberately NOT matched:** load groups (Control4 declares load_group_support True and forwards
  commands to group devices: not built); its driver-specific programming commands (Random/3-colour
  colour sequences: animation, out of scope) and warm dimming (CCT follows brightness, properties).
  Colour preset scenes: we resolve at fire time, Control4 at push.
- **Behaviour change Dave should expect:** after an OFF, the next ON returns to the On colour preset
  (Control4's default) unless Color On Mode is set to Previous in Composer.
- Tests: 457 scenario (new parity section), mutations caught (no colour transitions; no on-mode
  level; no link presses). UNVERIFIED on hardware: all of it, and the GET_SETUP attribute names.
**Bench, same day: the scene OFF still sent 100.** Show Proxy Capabilities: the proxy held
`advanced_scene_support=False` although driver.xml declares True, so the static change did not
reach the proxy (static capabilities are read at instantiation; an update evidently does not
re-read them, restart or not). It IS in the proxy's dynamic set, so every
DYNAMIC_CAPABILITIES_CHANGED now carries `advanced_scene_support` / `reduced_als_support` (light
build 58). **Rule: anything the proxy must see changed on an EXISTING device goes in the dynamic
capability update too, not only driver.xml.** Also fixed: every ExecuteCommand (e.g. LUA_ACTION)
was logged as "from gateway".
**CONFIRMED ON HARDWARE (Dave, 2026-11-21, light build 58): scenes now turn the light on AND off;
"working as expected".** Full ALS via the dynamic capability is the fix. Still unverified in
detail: preset resolution edge cases, colour on-mode presets, colour sequences.
**Also confirmed (Dave, 2026-11-21):** colour on-modes, edited presets re-firing in scenes,
everything tested on the bench works. **Only untested: Gateway Line on a TWO-DMX-line gateway**
(no such unit available). Offline coverage: scenarios list both lines, move the look between them
and release the old line; check on site when one is installed.

## Output maths now Control4's too (Dave, 2026-11-22: "significantly dimmer than expected")

The parity pass the day before matched the proxy BEHAVIOUR (commands, capabilities, scenes,
presets) but **left our own output maths in place, and I did not flag that as a deviation. Dave's
correction, keep it: brightness and luminosity are integral to a light's capabilities, scenes and
presets; "emulate Control4" includes the output, not just the protocol.** Measured vs Control4's
formulas, ours was far dimmer: white at 50% W55 vs W128; 3000K at 100% R255 G98 W47 vs R255 G130
W192. Two causes, both fixed (light build 6x / mover):
1. **Dimming Curve Auto was 2.2 without a dimmer channel** -> now LINEAR, Control4's ScaleByte.
   1.8/2.2/2.6 remain as options.
2. **Colour -> LEDs used our linear-light extraction** -> now Control4's own: RGB via
   C4:ColorXYtoRGB; RGBW via ColorXYtoRGBW (C4:ColorXYtoHSV + ColorHSVtoRGB(h,100,100), W = 1 -
   saturation, scaled to the brightest, then W x White Mixing Ratio); tunable white via
   ColorCCTtoMaxChannels (linear in K around the mid, nearer white full); CCT via
   C4:ColorXYtoCCT/ColorCCTtoXY; Extended in sRGB via C4:ColorXYtoHSV. **On the controller the
   driver calls Director's own functions**, so values are Control4's exactly; off-controller,
   encoded-sRGB equivalents stand in (they reproduce the reference values within a byte or two).
Unchanged: pixels, channel layouts, Extended wide-gamut spaces, RGBWW RGB White Mixing option.
**Fixture fact (Dave, 2026-11-22): the Alcon 11260's white LED is 2700K.** No code change: with
Control4's RGBW maths the W LED is used by saturation, not by its colour temperature. (Under
Control4's model D65 "white" = W alone, so on this bar the picker's white shows as 2700K.)

**BUILD 60 GAVE NO VISIBLE BRIGHTNESS CHANGE (Dave, 2026-11-22), AND THE DRIVER IS NOT CAPPING.**
Wire dump at 100% (offline sim, 18x RGBW): white = `0,0,0,255`, red = `255,0,0,0`, amber =
`255,126,0,0`, 2700K = `255,129,0,136`. Every channel the colour uses reaches 255, so there is no
headroom left in the driver. At white only the W LED is lit (Control4's RGBW rule, same as the
reference strip). The remaining gap is on the FIXTURE side: Alcon output, its own mode/master level,
supply or voltage drop. Next step is a positive control, not more maths: run the Alcon's first
4 channels on Control4's own DMX Light (or the reference strip on ours). Same brightness = the
fixture; different = us.

## White Mode and color calibration (Dave, 2026-12-11; light build 65) — BUILT, offline-tested, NOT on hardware

**Why:** Alcon quotes "total brightness of RGB+W" for the 11260; Dave wants to measure it and push
back if their figure is wrong, and wants a general max-brightness test tool. Also wants any colour
(not only whites) to come out exactly as asked, checked with a light meter (Litt Duo 1; others use
Sekonic C-800/C-7000). **History, so it is not misremembered again:** the RGBW max-brightness option
was `Max Brightness` (build 20, 2026-10-11), RETIRED 2026-11-18 with the Control4-parity rework;
it was discussed but never re-added until this build.
**Design decisions (Dave):**
- **NO per-driver colour preset slots.** Control4's **Color agent** already defines colour and white
  presets (RGB / hue-sat / xy / Kelvin) and propagates them to Composer, Advanced Lighting and
  Navigator, and can **"get current light color"**. The driver's job is only to make the light
  produce exactly the xy the agent asks for. Calibration drives everything; presets stay in the agent.
- **Everything in Composer properties + Actions, nothing in Navigator** (light Extras do not render
  on this system, 2026-10-11; and calibration is a dealer task, not a client one).
- Defaults are Control4's behaviour, so existing installs are unchanged: all 459 earlier scenario
  checks still pass, byte-for-byte.
**What was built (shared code: color.lua, fixture.lua; properties only in dmx_light):**
- `White Mode` (RGBW): `White LED Only (as Control4)` / `All Emitters (Max Brightness)`.
  Uncalibrated All Emitters = Control4's RGBW result with its white part ALSO on R=G=B, renormalised
  (`C.c4_xy_to_rgbw_max`): white = 255,255,255,255, saturated colours byte-identical.
- `Color Calibration` (RGB/RGBW): `Off (as Control4)` / `Measured Emitters`, plus `Red/Green/Blue/
  White Emitter Reading` = `x, y, lux` of each LED alone at full. `C.solve_emitters` solves the mix
  in linear XYZ: RGB weights are linear in the W weight t, feasible t interval from non-negativity;
  `white_led` takes the max t (most W), `max` minimises the largest weight (convex piecewise-linear,
  optimum at an end or a crossing), then scales to full. Out-of-gamut: RGB only, clipped to the
  gamut edge. Calibrated CCT requests keep their exact xy (Control4's Kelvin re-derivation, clamped
  to CCT Min/Max, is skipped). White Mix ignored when calibrated. Incomplete/bad readings ->
  Status `CALIBRATION: ...`, falls back to Control4 maths.
- `Meter Test` (Off / Red / Green / Blue / White Only / All Emitters Full): emitter overrides +
  level 100 (dimmer channel full); forced Off on load; Status flag while active.
- Action `Show Output`: requested xy/level, modes, every channel value (first pixel), and when
  calibrated the predicted x, y, CCT, lux and % of all-emitters-full.
- **Distance (Dave asked):** no property, documentation instead. The maths uses readings only
  relative to each other, so distance cancels IF every reading is from the same spot; lux in Show
  Output is valid only at that spot; meter at >= 5x the emitting dimension so LEDs blend; warm up.
**Tests:** 277 unit (sweep: every in-gamut target lands on its xy exactly in both modes, nothing
past full, All Emitters never dimmer, 2700K W's own white = W alone, D65 on 2700K W = W full +
blue) + 482 scenario (wire bytes incl. 255x4, 8-bit rounding still D65, Meter Test, Show Output).
Mutation (calibrated path ignoring White Mode) caught by the scenario.
**Known limits / open:** assumes linear DMX-to-light (per-channel curves not modelled); the light
reports the REQUESTED xy to the proxy even when the colour was clipped out of gamut, so "get
current light color" on an out-of-gamut colour records the request, not the output (option: report
the predicted xy when calibrated; not done, could make the proxy see an unrequested change).
(RGBWW / Extended / tunable white / CCT channel calibration: added in build 72, next section.) **Bench next:** Meter Test each LED on the Alcon, enter
readings, compare Show Output with the meter at D65 / 2700K / a saturated preset; All Emitters
uncalibrated for the RGB+W total-output figure. Property-only change: no Director restart.

## Channel model + calibration for every type (Dave, 2026-12-11; light build 72) — BUILT, offline-tested, NOT on hardware

**Channel model (Dave's call): a plain fixture is ONE pixel.** Composer always shows an emitter
group: section **"Emitter / LED Channel Setup"** (was "Pixels") with a read-only **`Emitter Setup
Note`** = "1 Pixel = 1 set of emitter channels. See documentation." (written on every load, since a
default applies only on first install), and **"Other Channels"** (was "Fixture Channels") holding
only non-emitter channels (dimmer, strobe...). `Fixture Channels Before Pixels` RENAMED `Other
Channels Before Pixels` (old value recovered from the Channel Map on load). On load a flat map is
split by `L.split_for_pixels(..., keep_all)`: the colour run becomes the group (capped at 12; never
invents channels), the rest Other Channels. **Compiled layout, Channel Map text and wire bytes are
unchanged at Pixel Count 1** (compile still flattens; all earlier scenarios pass). Pixel Count now
only repeats the group. New Other Channels on a 0-other fixture join BEFORE the pixels. Type change
on a plain par now keeps the Other Channels the type allows (was: whole map reset). Docs: new
"Emitters and pixels" section.
**General solver (`C.solve_mix`):** a dense two-phase simplex (`C.lp_min`, Bland's rule) over any
emitter set. "white" = max white-LED luminance, then brightest; "max" = minimise the largest weight
(then scale to full). Out of gamut = nearest reachable (min |dX|+|dZ| at equal Y). **Verified
identical to build 65's closed-form RGBW solver on 866 colour/mode cases (worst 2.6e-9)**, kept
verbatim in unit.lua as the reference. Two solver bugs found by the tests: the feasibility probe
passed no cost vector (n = 0 variables), and phase 2 read the RHS from an artificial column.
**Calibration per type** (readings shown only where needed, `F.calib_needs`):
- Tunable White WW/CW: `C.solve_whites` bisects the mix for exact McCamy CCT; out-of-range ->
  nearer LED. CCT Min/Max are SET from the readings (`F.calibration_changed`, logged), so the app's
  slider range is the measured one.
- CCT channel (any type with one): 5 readings at channel 0/64/128/191/255 -> Kelvin<->channel,
  interpolated in mired (`C.cct_lookup`). White emitters on such fixtures are not metered (they run
  full, the channel tints).
- RGBWW: Standard = whites only (solve_whites); RGB White Mixing = R,G,B,WW,CW "white" mode exact;
  **new `Tunable White Mode` item `All Emitters (Max Brightness)`** = "max" (uncalibrated = same as
  RGB White Mixing). Colours: RGB(+W) only, or all five under All Emitters.
- Extended Range: hue wheel, 12 readings (every 30 deg, full sat) + Hue White -> `C.wheel_lookup`
  (ray from white crosses the measured outline; outline straight between readings; saturation
  assumed linear). Replaces Color Space / Custom Primaries / Hue Offset while on.
- **New type `Multi-Emitter (Measured)`** (Dave: "define exactly what the LED elements are"): WE
  mix every colour LED from readings. New roles Indigo / Royal Blue, Deep Red, Mint (all types may
  carry them as Set Control). UV never mixed (not visible light). Needs >= 3 colour emitters;
  offers picker AND temperature. Uncalibrated: Control4 maths on its R/G/B/W, other LEDs off.
- `Meter Test` is now a DYNAMIC_LIST of exactly the setups the fixture needs (emitter alone, All
  Emitters Full, CCT Channel N, Hue N, Hue White). Show Output adds Duv (Ohno 2014) and the CCT /
  wheel predictions.
**Tests:** 299 unit + 526 scenario. Mutations caught: CCT table ignored; Multi-Emitter extra LEDs not
put on the wire. A local-before-declaration bug (cct_prop/hue_prop used in refresh_visibility) was
caught in review before running; scopecheck would also flag it.
**Open:** a saturation table for Extended fixtures whose saturation is not linear (add if a bench
fixture shows it); reporting the clipped colour back to the proxy (see build 65 notes); none of
this is on hardware yet. Property-only update (Fixture Type item added, new properties, Meter Test
now DYNAMIC_LIST): no Director restart expected.

## Bench checklist: light build 72 (Dave, evening 2026-12-11, Composer on another machine)

Back up the project first. Property-only update (no restart expected); confirm with the "loaded
v0.1.0 (build 72, ...)" line in the Lua output, not the Driver Version property.
1. **Channel layout migrated:** the Alcon still shows Pixel Count 18, 4 emitters, Other Channels 0;
   the Channel Map text and the output are unchanged; the section headers read "Emitter / LED
   Channel Setup" and "Other Channels", and the Emitter Setup Note row shows. UNVERIFIED: that a
   LABEL property's `<tooltip>` shows on hover.
2. **Max brightness for Alcon:** White Mode = All Emitters, Color Calibration Off, full white ->
   Show Output lists 255 on all four channels per pixel; meter it against Alcon's "total RGB+W" figure.
3. **Calibration:** Color Calibration = Measured Emitters; Meter Test each of Red/Green/Blue/White
   Only, enter `x, y, lux` from one fixed position (>= 5x the bar length away, or off a diffuse
   surface), Meter Test Off. Status's CALIBRATION line must clear.
4. **Check:** Color agent presets (a Kelvin white, D65, a saturated colour) -> Show Output's
   "Expected at the meter" vs the Litt Duo. Try both White Modes. "Get current light color" into a
   preset and re-fire it.
5. Watch: Meter Test is now a DYNAMIC_LIST (should list only Red/Green/Blue/White Only + All
   Emitters Full on the Alcon); low-level mismatch with full-level match = the fixture's own curve.

