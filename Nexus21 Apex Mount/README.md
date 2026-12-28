# Nexus 21 Apex Mount (LensShift)

Control4 DriverWorks driver for the Nexus 21 Apex motorized TV wall mount: IP or IR, auto
discovery, an Experience button with a five-button panel, a virtual keypad for Composer, and keypad connections.

- `driver.xml`, `driver.lua`: the driver
- `www/panel/index.html`: the panel (Home, Memory 1-3, Stop)
- `www/documentation/index.html`: dealer documentation shown in Composer
- `lensshift_apex_mount.c4z`: the built package. Do not rename it, the panel path uses the file name.
- `build.py`: checks, packages, stamps the version and runs the tests
- `test/test_driver.py`: offline tests (`pip install lupa`)
- `tools/make_icons.py`: draws the icons (`pip install pillow`)
- `research/`: the mount's IP protocol, and an Insomnia collection for testing it directly

Status, decisions and the bench checklist: [CLAUDE.md](CLAUDE.md).
