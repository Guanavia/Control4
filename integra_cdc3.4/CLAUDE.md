# integra_cdc3.4 — Integra CDC-3.4 6-disc CD changer driver

**Status: OPEN, v0.1.0 (built 2026-11-30). Offline-tested only; nothing has touched the real changer.**

Package: `lensshift_integra_cdc34.c4z`, display name `Integra CDC-3.4 (LensShift)`. Build with
`./build.sh` (luac, scopecheck, XML checks, IR id cross-check, version auto-bump, @BUILD@ stamp).
Test with `lua test/simharness.lua <player|silent|echo|unit7lf> "<steps>"` (steps documented in
the harness header).

## What it is
lua_gen driver on the `discchanger` proxy (5001). Connections: Serial RS-232 (1), IR (2, IR_OUT),
Analog Audio Out 4000 (STEREO), Digital Coaxial Out 4001, Digital Optical Out 4002, Room
Selection 7000. Capabilities copied from Control4's own `discchanger_ir_integra_cdc-3.4.c4i`.

Control Method: **Serial (IR fallback)** default / Serial only / IR only. In fallback mode any key
the chosen serial command set lacks is sent over IR, so the driver is fully functional even while
the serial vocabulary is unconfirmed; feedback still comes from serial.

## Research findings (the part worth keeping)
- **Wire, confirmed from Integra's own doc** (`research/integra_cdc34_serial_protocol_physical.doc`,
  corebrands S3, 2004): DB9 female, pin 2 TX / 3 RX / 5 GND, 9600 8N1, no flow control,
  **male-to-male NULL MODEM** to a controller.
- **The CDC-3.4's command table and ISCP unit-type char are NOT published anywhere** — checked:
  Integra's documents page (CDC-3.4 bundle = spec sheet + manual only), owner's manual (one line:
  "can be connected to an external controller"), the 64-page service manual (main CPU uPD784225
  pins 8/9 RXD/TXD via MPD4721 transceiver on board NADG-8065 — hardware only, no commands),
  web/forums (a 2004 Crestron groups.io file "Integra CDC-3.4 RS-232_CD.zip" exists but groups.io
  is login-walled). **If Dave has a groups.io login, that zip is the one remaining likely source.**
- ISCP unit types seen in Control4's own Integra serial drivers: `1` receiver, `2` DVD
  (DV-SP504), `5` NVS, `6` tuner (TUN-3.7), `7` Blu-ray (DBS). CD is unassigned → detect.
- Official CD vocabulary = ISCP spec v1.15 **`CCD`** table (receiver RI relay): POWER, PON, STBY,
  PLAY, STOP, PAUSE, SKIP.F/R, FF, REW, OP/CL, DISC1-6, DISC.F/R, D.SKIP, REPEAT, RANDOM, MEMORY,
  CLEAR, DISP, D.MODE, 0-9, 10, +10. Offered as Serial Command Set "ISCP CD (CCD)".
- Player mnemonics (PWR01/00, PLYUP, STP, PAS, SKPUP/DN, SCNUP/DN, NUMnn, OPC, DSP, CLR) exactly as
  Control4's DV-SP504/DBS drivers send them. Default set "ISCP Player". **No disc select** in it.
- Status keys decoded: PWR (universal) + Blu-ray SST/STC/SET/DST (documented for DBS) as
  candidates. Everything else is recorded in `Status Keys Seen` for discovery.
- **IR set verified internally:** all 55 Control4 codes decode as NEC address D2 2C with valid
  inverse bytes; "11"-"20" are a sequential direct-track run (0x50-0x59). Carried verbatim.

## Design decisions
- Detection sweeps 9 unit types × 3 line endings with `PWRQSTN`, trusts the unit char in the
  REPLY, then probes 15 status keys including **`ZZZ` negative control**. If ZZZ answers, the
  report says the sweep proves nothing.
- **Replies during detection are evidence, not state** — never decoded. Harness caught the echo
  archetype putting "Playing" + Disc/Track Changed events into status before this.
- Multi-key track entry (">10" + digits) goes out on ONE surface, never split across IR/serial.
- Status properties are filled only from serial replies; under IR only they say so.
- Events: Disc Changed, Track Changed, Serial Link Lost (only for a link that existed), Restored.

## Next: bench session (needs the changer + a null-modem cable)
1. Bind serial + IR, load, watch for auto-detect (5 s after load). Record unit type + ending.
2. Run Detect Serial Protocol; record which keys answer and that ZZZ did not.
3. Log Serial Traffic = On; press every front-panel button; record what the changer announces
   (this gives the real status vocabulary → write decoders, prune SST/STC/... candidates).
4. Try both command sets with Send Raw / transport by ear. Prune the set that does not work;
   move confirmed keys from IR fallback to serial.
5. Confirm GO_TO_DISC/GO_TO_TRACK param names (driver logs them for the first 5 calls).

## Reference files (local only, gitignored — Control4/Integra copyright)
- `research/discchanger_ir_integra_cdc-3.4.c4i` — https://drivers.control4.com/discchanger_ir_integra_cdc-3.4.c4i
- `research/dvd_serial_onkyo_dv-sp504.c4i`, `research/dbs301.c4i`, `research/dbs303.c4i`,
  TUN-3.7 and NVS-7.7 serial `.c4i` — same catalog (Solr `drivers.control4.com/solr/drivers/browse`)
- `research/integra_cdc34_serial_protocol_physical.doc` —
  https://corebrands-resources.s3.amazonaws.com/Download/xist_files/integra_cdc34_serial_prodocol.doc
- ISCP spec v1.15 (CCD table): https://community.symcon.de/uploads/short-url/7mxbIQ7qRIghfbEQrvcrEkU57ad.pdf
