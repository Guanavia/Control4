# integra_cdc3.4 — Integra CDC-3.4 6-disc CD changer driver

**Status: SHIPPED v1.0.0 (2026-12-11).** Installed at a client and working well (Dave). Two
follow-ups, neither blocking: two-digit track entry (any 10+ track CD tests it) and multi-disc
select / disc-then-track timing (needs several discs loaded). See "Follow-ups" below.

Package: `lensshift_integra_cdc34.c4z`, display name `Integra CDC-3.4 (LensShift)`. Build with
`./build.sh` (luac, scopecheck, XML checks, IR id cross-check, version auto-bump, @BUILD@ stamp).
Test with `lua test/simharness.lua <changer|quiet|silent> "<steps>"` (steps in the harness header).

## What it is
lua_gen driver on the `discchanger` proxy (5001). Connections: Serial RS-232 (1), IR (2, IR_OUT),
Analog Audio Out 4000 (STEREO), Digital Coaxial Out 4001, Digital Optical Out 4002, Room
Selection 7000. Capabilities copied from Control4's own `discchanger_ir_integra_cdc-3.4.c4i`.
Control Method: **Serial** (default, two-way, every function) or **IR** (one-way, status props
say "Serial control only").

## The protocol (source of truth)
Onkyo, *Integra Serial Communication Protocol for CD Player/CD Changer*, v1.00, 19/22 Sept 2003,
written for the CDC-3.4 — `RS-232_CD.xls`, found by Dave on Remote Central (file 7355-19431-1,
`int-cd-cdc34.zip`, needs a free login). Local copy + text dump in `research/rc_protocol/`
(gitignored: Onkyo copyright). Key facts:
- 9600 8N1, no flow control, DB9F pin 2 TX / 3 RX / 5 GND.
- **CABLE: STRAIGHT-THROUGH to a Control4 controller (hardware-confirmed, 2026-12).** I first wrote
  "null modem" everywhere, generalising from Integra's wire sheet - but that sheet says null modem
  only for a Xantech MRC-88 (and straight-through for a SmartPAD). Read per-controller cabling notes
  as per-controller.
- **Unit type `4`.** TX `!4<CMD><param>` + CR/LF/CRLF. RX `!4<NOTICE><param>` + EOF (0x1A).
- **Questions are `!4?STxx`**, not receiver-style `QSTN`; `!4?CH0n` for disc slot n.
- Unsolicited notices on every change while `PMS01` (default on). Driver sends PMS01 on connect.
- **No power notice: `SST00` = standby**, 01 play, 02 pause, 03 stop.
- Commands: PWR00/01/02, PLY, STP, PAS, SKPUP/DN, SCNFF/FR/UP/DN, OPC, NUM01-09 / 00 (= 0 or
  10) / 10 (= +10), SRCDC/FD/TR ("the number keyed is a disc/folder/track"), RPT, MEM, RND, NSL,
  CLR, DSC01-06/UP/DN, DSP, DIM00-03/DN, PMS00/01.
- Notices: SST, DST (00 none/04 CD/07 MP3/FF), CDS, CFS, CTS (001-499/ALL), CDN/CFN/CTN names,
  TFS/TTS number-entry echo, CTI/CAR/CAL title/artist/album, MMS/RNS/RPS, MST dimmer, FST rate,
  C01-C06 slot status, SPM.

The first build (v0.1.0) was written BEFORE this sheet was found and guessed unit type and
vocabulary. **Two guesses were wrong** (would have needed detection to find `4`; used `QSTN`
which this changer does not speak). Lesson: Remote Central's RS232/IP library is worth checking
early for legacy gear — it held the vendor sheet that Integra's own site, the manuals and the
service manual did not.

## Design decisions
- GO_TO_TRACK over serial = digits via NUM + `SRCTR`. **UNVERIFIED on hardware:** how the changer
  composes multi-digit entry (the sheet says NUM00 is "0 or 10" and NUM10 is "+10"); watch the
  TTS notice / Get Device Status "number entry" on the bench.
- GO_TO_DISC = `DSCnn` (discrete). GO_TO_DISC_TRACK waits 3 s for the carousel between them.
- Repeat/Random/Memory are toggles on the changer but writable On/Off properties in the driver:
  **read (`?STRP` etc.) then toggle only if different**, never from cache. One operation in flight
  per setting; wanted value read at reply time; readbacks do not overwrite the property while a
  set is in flight. All three of those were real bugs the harness caught (stale shared reply;
  readback cancelling the edit). If the changer does not change it (e.g. standby), the log says
  so and the property shows what the changer reports.
- Display Dimmer = discrete DIM00-03 with MST readback.
- Settings properties are updated only from the changer, and OnPropertyChanged acts only when the
  property differs from the last changer report → no echo loop.
- Disc/Track Changed fire only on a change from a KNOWN value (first report after load is not an
  event). Serial Link Lost only for a link that existed; Restored triggers a full re-read.
- Poll = `?STST` every 30 s, only as a link keepalive; the changer pushes changes itself.
- IR: all 55 Control4 codes verbatim (all NEC D2 2C, valid inverse bytes; "11"-"20" direct-track
  run 0x50-0x59). Track entry over IR: 1-10 direct, 11-20 direct, else `>10` + digits.

## Follow-ups after 1.0.0 (not blocking)
1. GO_TO_DISC 1-6 and Next/Previous Disc; Disc Slots and Disc Changed should follow.
2. GO_TO_DISC_TRACK (e.g. disc 3 track 12) - checks the 3 s carousel wait is long enough.
3. GO_TO_TRACK 12 and 23 if not already tried - multi-digit NUM + SRCTR entry is still the one
   protocol point the sheet leaves ambiguous.

## Reference files (local only, gitignored — Control4 / Onkyo / Integra copyright)
- `research/rc_protocol/RS-232_CD.xls` (+ `.txt` dump) — Remote Central, see above.
- `research/discchanger_ir_integra_cdc-3.4.c4i` — https://drivers.control4.com/discchanger_ir_integra_cdc-3.4.c4i
- `research/dvd_serial_onkyo_dv-sp504.c4i`, `dbs301.c4i`, `dbs303.c4i`, TUN-3.7, NVS-7.7 serial
  `.c4i` — Control4 catalog; used for proxy-notification conventions.
- `research/integra_cdc34_serial_protocol_physical.doc` —
  https://corebrands-resources.s3.amazonaws.com/Download/xist_files/integra_cdc34_serial_prodocol.doc
