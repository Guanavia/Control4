# Integra CDC-3.4 (LensShift)

Control4 DriverWorks driver for the Integra CDC-3.4 six-disc CD changer: RS-232 two-way plus IR,
disc changer proxy, analog / coaxial / optical audio outputs.

- `driver.xml`, `driver.lua` — the driver
- `www/documentation.rtf` — dealer documentation shown in Composer
- `build.sh` — validates and packages `lensshift_integra_cdc34.c4z`
- `test/simharness.lua` — offline simulator (no controller, no changer)
- `research/` — Integra's serial wire spec, Control4's IR driver and the Integra serial drivers
  used as references

Status, findings and the bench checklist: [CLAUDE.md](CLAUDE.md).
