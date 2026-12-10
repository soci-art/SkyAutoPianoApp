#!/usr/bin/env python3
"""Rewrite the bundled SkyAutoPiano service (sky-piano.swiplet) in place.

The swiplet is a build product of the piano plugin's own project; this script
is the bridge that lets the app repo carry the three fixes below without
forking that project. It looks for its own before/after text, so it applies to
whatever engine version the bundle happens to hold and refuses to guess: a
locale the anchors do not match fails loudly instead of silently losing the
changes.

Fix 1 — chords of three or more notes sound together.
    buildDispatches packed at most two keys into one gesture and flushed the
    rest into a second gesture, which had to wait for the first to finish: the
    third note landed a frame later (an arpeggio), and the sag correction then
    shifted the whole song by that gap. The host names fifteen digitizer
    points — the game's whole key row (internal/coredevice/hid/hid.go,
    touchPointKeys; internal/device/phone_input.go, maxTouchPoints) — so a
    gesture now carries a lane per key: a chord is one multi-finger press, not
    a rolled arpeggio.

Fix 2 — every finger of a gesture goes down at 0 ms.
    A lane merged in from the next group started at its own offset, while the
    host requires all fingers of one gesture to touch at 0 ms and lift
    together; a late lane got the whole gesture rejected, which dropped its
    notes silently (submitDispatch swallows the error). The first sample of
    every lane now sits at 0 ms, so a merged lane is pressed with the chord
    instead of losing it.

Fix 3 — the banner check no longer lands on a due note.
    Every 3 s the service read the whole springBoard accessibility tree to look
    for a notification banner. That await sat in the playback loop, so a note
    that fell due during the snapshot was submitted late. The check is now
    skipped while a note is due within 250 ms, and forced every 8 s regardless.

The build-8 three-finger probe is gone: `probe3` is no longer announced and the
settings row that ran it was removed with it. Running this script over a bundle
that still carries the old probe build reverts that build first, so the
before/after text below always matches.

Run from the repository root (make sky-piano runs it before an IPA build):

    python3 scripts/engine/patch-sky-piano.py

The version marker is bumped above whatever the bundle carried: the app only
replaces an installed swiplet when the bundled version is newer, so that bump
is what makes devices pick the patched engine up. The floor is this build
(0.4.15): the probe build (0.4.7) and the four-finger build (0.4.8) are both
already on devices, and neither replaces without a newer number.
"""

from __future__ import annotations

import json
import shutil
import sys
import zipfile
from pathlib import Path

SWIPLET = Path("SkyAutoPiano/sky-piano.swiplet")
FINGERS = 15
VERSION_FLOOR = "0.4.15"
PROBE_NAME = "probe3"

# Build-8 text, applied in reverse: over a bundle that already carries it, this
# restores the text the anchors below expect. (patched, restored) — build 8
# split three-note groups into individual taps (the arpeggio this script
# removes) and still announced the probe.
REVERTS = [
    (
        "        units.push({ t, key: key2, dur, solo: group.keys.length > 2 });\n"
        "        lastEnd.set(key2, t + dur);\n",
        "        units.push({ t, key: key2, dur });\n"
        "        lastEnd.set(key2, t + dur);\n",
    ),
    (
        "      if (unit.solo) {\n"
        "        flush();\n"
        "        out.push({ t: unit.t, lanes: [{ key: unit.key, spans: [[0, 20]] }], span: 20, notes: 1 });\n"
        "        continue;\n"
        "      }\n"
        "      if (current) {\n",
        "      if (current) {\n",
    ),
    # The four-finger text (engine 0.4.8): the same fix at the old point count.
    (
        "  // The digitizer takes four points, so one gesture may hold four keys:\n"
        "  // a three- or four-note group goes out as one multi-finger touch\n"
        "  // instead of a second gesture queued behind the first.\n"
        "  var MAX_FINGERS = 4;\n"
        "  var buildDispatches = (songGroups) => {\n",
        "  var buildDispatches = (songGroups) => {\n",
    ),
    (
        "          if (li < 0 && current.lanes.length < MAX_FINGERS) {\n",
        "          if (li < 0 && current.lanes.length < 2) {\n",
    ),
    (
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
        "  var lastCmdReadAt = 0;\n"
        "  var lastBannerCheckAt = 0;\n"
        "  var bannerStrikes = 0;\n",
    ),
    (
        '      if (status.state === "playing" && Date.now() - lastBannerCheckAt > 3e3 && '
        "(!noteDueSoon() || Date.now() - lastBannerCheckAt > 8e3)) {\n",
        '      if (status.state === "playing" && Date.now() - lastBannerCheckAt > 3e3) {\n',
    ),
]

# (anchor, replacement): each anchor must occur exactly once.
EDITS = [
    # 1. One lane per key: the game's whole row can press in one gesture.
    (
        "  var buildDispatches = (songGroups) => {\n",
        "  // The digitizer names fifteen points, one per key of the game's row:\n"
        "  // a chord goes out as one multi-finger touch, every key at 0 ms,\n"
        "  // instead of a second gesture queued behind the first.\n"
        f"  var MAX_FINGERS = {FINGERS};\n"
        "  var buildDispatches = (songGroups) => {\n",
    ),
    (
        "          if (li < 0 && current.lanes.length < 2) {\n",
        "          if (li < 0 && current.lanes.length < MAX_FINGERS) {\n",
    ),
    # 2. Every lane of a gesture touches at 0 ms (the host rejects otherwise).
    (
        "        var samples = lane.spans.map(\n"
        "          ([off]) => [x, y, off]\n"
        "        );\n",
        "        // The host takes one gesture only when every finger touches at\n"
        "        // 0 ms and lifts together; a lane merged in at an offset would\n"
        "        // otherwise get the whole gesture rejected and its notes lost.\n"
        "        var samples = lane.spans.map(\n"
        "          ([off], index) => [x, y, index === 0 ? 0 : off]\n"
        "        );\n",
    ),
    # 3. Keep the springBoard snapshot off a due note.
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
]


class AnchorMiss(SystemExit):
    pass


def apply_edits(source: str) -> str:
    for anchor, replacement in EDITS:
        # An edit that is already in place is left alone: a bundle from
        # an earlier build may carry some of these and not the others.
        if replacement in source:
            continue
        count = source.count(anchor)
        if count != 1:
            raise AnchorMiss(
                f"anchor matched {count} times, expected 1:\n{anchor[:120]!r}\n"
                "re-check the anchors against this engine drop"
            )
        source = source.replace(anchor, replacement)
    return source


def revert_build(source: str) -> str:
    for patched, restored in REVERTS:
        if patched not in source:
            continue
        if source.count(patched) != 1:
            raise AnchorMiss(
                f"the earlier text matched {source.count(patched)} times, expected 1:\n"
                f"{patched[:120]!r}\n"
                "re-check the anchors against this engine drop"
            )
        source = source.replace(patched, restored)
    return source


def version_key(version: str) -> tuple[int, ...]:
    parts = []
    for piece in version.split("."):
        digits = "".join(ch for ch in piece if ch.isdigit())
        parts.append(int(digits) if digits else 0)
    return tuple(parts)


def target_version(version: str) -> str:
    """0.4.6 -> 0.4.7, but never below VERSION_FLOOR."""
    parts = version.split(".")
    try:
        parts[-1] = str(int(parts[-1]) + 1)
    except ValueError:
        parts.append("1")
    bumped = ".".join(parts)
    return VERSION_FLOOR if version_key(bumped) < version_key(VERSION_FLOOR) else bumped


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

    declared = manifest.get("actions", [])
    actions = [action for action in declared if action.get("name") != PROBE_NAME]
    probe_dropped = len(actions) != len(declared)

    patched = all(replacement in source for _, replacement in EDITS)
    if patched and not probe_dropped:
        print(f"{SWIPLET} already carries the piano fixes ({version}), nothing to do")
        return 0

    source = apply_edits(revert_build(source))
    manifest["actions"] = actions

    next_version = target_version(version)
    while version_key(next_version) <= version_key(version):
        next_version = target_version(next_version)
    manifest["version"] = next_version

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
    print(f"{SWIPLET}: {version} -> {next_version}, multi-finger chords, probe removed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
