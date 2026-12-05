#!/usr/bin/env python3
"""Rewrite the bundled SkyAutoPiano service (sky-piano.swiplet) in place.

The swiplet is a build product of the piano plugin's own project; this script
is the bridge that lets the app repo carry the three fixes below without
forking that project. It looks for its own before/after text, so it applies to
whatever engine version the bundle happens to hold and refuses to guess: a
locale the anchors do not match fails loudly instead of silently losing the
changes.

Fix 1 — chords of three or more notes.
    buildDispatches packed at most two keys into one gesture and flushed the
    rest into a second gesture, which had to wait for the first to finish: the
    third note landed ~60 ms after the first (an arpeggio), and the sag
    correction then shifted the whole song by that gap. Notes of a three-plus
    group now go out as individual taps (dispatch of one lane, one press), so
    all of them start within ~18 ms and stay inside SAG_MS.

Fix 2 — the banner check no longer lands on a due note.
    Every 3 s the service read the whole springBoard accessibility tree to look
    for a notification banner. That await sat in the playback loop, so a note
    that fell due during the snapshot was submitted late. The check is now
    skipped while a note is due within 250 ms, and forced every 8 s regardless.

Fix 3 — a three-finger probe action.
    `probe3` presses three neighbouring keys at once. The host accepts up to
    four digitizer points now (internal/device/phone_input.go, maxTouchPoints);
    this action answers whether the device actually honours pointThree: an
    error means no, three notes sounding means yes.

Run from the repository root (make sky-piano runs it before an IPA build):

    python3 scripts/engine/patch-sky-piano.py

The version marker is bumped one patch above whatever the bundle carried: the
app only replaces an installed swiplet when the bundled version is newer, so
that bump is what makes devices pick the patched engine up.
"""

from __future__ import annotations

import json
import shutil
import sys
import zipfile
from pathlib import Path

SWIPLET = Path("Swipt/sky-piano.swiplet")
PROBE_NAME = "probe3"

# (anchor, replacement): each anchor must occur exactly once.
EDITS = [
    # 1. Chords of three or more notes go out as individual taps.
    (
        "        units.push({ t, key: key2, dur });\n"
        "        lastEnd.set(key2, t + dur);\n",
        "        units.push({ t, key: key2, dur, solo: group.keys.length > 2 });\n"
        "        lastEnd.set(key2, t + dur);\n",
    ),
    (
        "    for (var unit of units) {\n"
        "      var unitEnd = unit.t + unit.dur;\n"
        "      if (current) {\n",
        "    for (var unit of units) {\n"
        "      var unitEnd = unit.t + unit.dur;\n"
        "      if (unit.solo) {\n"
        "        flush();\n"
        "        out.push({ t: unit.t, lanes: [{ key: unit.key, spans: [[0, 20]] }], span: 20, notes: 1 });\n"
        "        continue;\n"
        "      }\n"
        "      if (current) {\n",
    ),
    # 2. Keep the springBoard snapshot off a due note.
    (
        "  var lastCmdReadAt = 0;\n"
        "  var lastBannerCheckAt = 0;\n"
        "  var bannerStrikes = 0;\n",
        "  var lastCmdReadAt = 0;\n"
        "  var lastBannerCheckAt = 0;\n"
        "  var bannerStrikes = 0;\n"
        "  // The banner check reads the whole springBoard tree, which costs long\n"
        "  // enough to delay a note that is already due; skip it while one is\n"
        "  // within reach (it still runs at least every 8 s).\n"
        "  var noteDueSoon = () => {\n"
        '    if (status.state !== "playing" || dispatchIdx >= dispatches.length) {\n'
        "      return false;\n"
        "    }\n"
        "    return songStartAt + dispatches[dispatchIdx].t / status.speed - Date.now() <= 250;\n"
        "  };\n",
    ),
    (
        '      if (status.state === "playing" && Date.now() - lastBannerCheckAt > 3e3) {\n',
        '      if (status.state === "playing" && Date.now() - lastBannerCheckAt > 3e3 && '
        "(!noteDueSoon() || Date.now() - lastBannerCheckAt > 8e3)) {\n",
    ),
    # 3. The three-finger probe.
    (
        "    deletemine: (0, import_swiplet.defineAction)({\n",
        "    probe3: (0, import_swiplet.defineAction)({\n"
        '      title: "Probe: three-finger touch (does the device take a third point?)",\n'
        "      output: report,\n"
        "      run: async (_, { signal }) => {\n"
        "        var size = landscapeSize(await device3.info({ signal }));\n"
        "        var cal = await loadCalibration2(size.width, size.height);\n"
        "        var started = Date.now();\n"
        "        var fingers = [0, 1, 2].map((key) => {\n"
        "          var [x, y] = keyPoint(cal, key);\n"
        "          return [[x, y, 0], [x, y, 180]];\n"
        "        });\n"
        "        try {\n"
        "          await input2.touch(fingers, { signal });\n"
        "        } catch (error) {\n"
        "          return `三指手势被拒：${error instanceof Error ? error.message : String(error)}`;\n"
        "        }\n"
        "        return `三指手势已送出（${Date.now() - started} ms）：前三个琴键同时响就是支持三点，只响一两个就是不支持。`;\n"
        "      }\n"
        "    }),\n"
        "    deletemine: (0, import_swiplet.defineAction)({\n",
    ),
]

PROBE_ACTION = {
    "name": PROBE_NAME,
    "title": "Probe: three-finger touch",
    "output": {"type": "string"},
}


def apply_edits(source: str) -> str:
    for anchor, replacement in EDITS:
        count = source.count(anchor)
        if count != 1:
            raise SystemExit(
                f"anchor matched {count} times, expected 1:\n{anchor[:120]!r}\n"
                "re-check the anchors against this engine drop"
            )
        source = source.replace(anchor, replacement)
    return source


def bumped(version: str) -> str:
    """0.4.6 -> 0.4.7: one patch above the base, whatever the base is."""
    parts = version.split(".")
    try:
        parts[-1] = str(int(parts[-1]) + 1)
    except ValueError:
        parts.append("1")
    return ".".join(parts)


def main() -> int:
    if not SWIPLET.is_file():
        raise SystemExit(f"{SWIPLET} is missing; run me from the repository root")

    with zipfile.ZipFile(SWIPLET) as archive:
        entries = [(info, archive.read(info.filename)) for info in archive.infolist()]

    names = [info.filename for info, _ in entries]
    for required in ("manifest.json", "src/extension.js"):
        if required not in names:
            raise SystemExit(f"{SWIPLET} has no {required}; not a piano swiplet")

    manifest = json.loads(entries[names.index("manifest.json")][1])
    source = entries[names.index("src/extension.js")][1].decode("utf-8")
    version = manifest.get("version")
    if not isinstance(version, str) or not version:
        raise SystemExit("the manifest carries no version")

    actions = manifest.get("actions", [])
    patched = all(replacement in source for _, replacement in EDITS)
    announced = any(action.get("name") == PROBE_NAME for action in actions)
    if patched and announced:
        print(f"{SWIPLET} already carries the piano fixes ({version}), nothing to do")
        return 0

    if not patched:
        source = apply_edits(source)
    if not announced:
        actions.append(PROBE_ACTION)
        manifest["actions"] = actions
    manifest["version"] = bumped(version)

    backup = SWIPLET.with_suffix(".swiplet.orig")
    if not backup.exists():
        shutil.copy2(SWIPLET, backup)

    temporary = SWIPLET.with_suffix(".swiplet.patched")
    with zipfile.ZipFile(temporary, "w", zipfile.ZIP_DEFLATED) as archive:
        for info, data in entries:
            if info.filename == "manifest.json":
                data = json.dumps(manifest, ensure_ascii=False, indent=2).encode("utf-8")
            elif info.filename == "src/extension.js":
                data = source.encode("utf-8")
            written = zipfile.ZipInfo(info.filename, date_time=info.date_time)
            written.compress_type = info.compress_type
            written.external_attr = info.external_attr
            archive.writestr(written, data)

    temporary.replace(SWIPLET)
    backup.unlink()
    print(f"{SWIPLET}: {version} -> {manifest['version']}, piano fixes applied")
    return 0


if __name__ == "__main__":
    sys.exit(main())
