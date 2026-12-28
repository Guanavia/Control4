#!/usr/bin/env python3
"""Check, package and test lensshift_apex_mount.c4z.  Usage: python3 build.py

The package FILE NAME is part of the driver: driver.xml's controller:// paths (panel, icons) use it.
VERSION holds the product version. The integer <version> is bumped here when the content changed,
because Composer refuses an update whose version is unchanged. Both are stamped into @BUILD@.
"""
import hashlib, os, re, subprocess, sys, xml.dom.minidom, zipfile

os.chdir(os.path.dirname(os.path.abspath(__file__)))
NAME = "lensshift_apex_mount"
OUT = NAME + ".c4z"
VERSION_TAG = re.compile(rb"<version>(\d+)</version>")
STAMP = re.compile(rb"v[\d.]+ \(build \d+, [0-9a-f]{8}\)")


def read(p):
    with open(p, "rb") as f:
        return f.read()


def neutral(files):
    return {k: VERSION_TAG.sub(b"", STAMP.sub(b"@BUILD@", v)) for k, v in files.items()}


subprocess.run([sys.executable, "scopecheck.py", "driver.lua"], check=True)
xml.dom.minidom.parseString(read("driver.xml"))

files = {n: read(n) for n in ("driver.lua", "driver.xml")}
for root, _, names in os.walk("www"):
    for n in names:
        if n != ".DS_Store":
            p = os.path.join(root, n)
            files[p.replace(os.sep, "/")] = read(p)
for ref in re.findall(rb"controller://driver/([^<\s]+)", files["driver.xml"]):
    pkg, path = ref.decode().split("/", 1)
    assert pkg == NAME and "www/" + path in files, "bad path in driver.xml: " + ref.decode()

icons = re.findall(rb'(?:_image="|image_source="c4z">)(icons/[^"<]+)', files["driver.xml"])
assert len(icons) == 14 and all("www/" + i.decode() in files for i in icons), "Composer icon paths start below www/"

product = read("VERSION").decode().strip()
number = int(VERSION_TAG.search(files["driver.xml"]).group(1))
if os.path.exists(OUT):
    with zipfile.ZipFile(OUT) as z:
        old = {n: z.read(n) for n in z.namelist()}
    old_number = int(VERSION_TAG.search(old["driver.xml"]).group(1))
    if number <= old_number and neutral(old) != neutral(files):
        number = old_number + 1
        files["driver.xml"] = VERSION_TAG.sub(b"<version>%d</version>" % number, files["driver.xml"], count=1)
        with open("driver.xml", "wb") as f:
            f.write(files["driver.xml"])

digest = hashlib.sha256(files["driver.lua"] + files["driver.xml"]).hexdigest()[:8]
stamp = "v%s (build %d, %s)" % (product, number, digest)
with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
    for n in sorted(files):
        data = files[n]
        if n in ("driver.lua", "driver.xml"):
            assert b"@BUILD@" in data, n + " lost its @BUILD@ stamp"
            data = data.replace(b"@BUILD@", stamp.encode())
        z.writestr(zipfile.ZipInfo(n, (2026, 1, 1, 0, 0, 0)), data, zipfile.ZIP_DEFLATED)
print(OUT, stamp)
subprocess.run([sys.executable, os.path.join("test", "test_driver.py")], check=True)
