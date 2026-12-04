#!/usr/bin/env python3
"""Build the merged hot-songs chart for SkyAutoPiano (spec item 19).

Fetches the public Top-50 charts of four platforms (NetEase Cloud
Music, QQ Music, Kugou, Douyin's Soda Music), normalizes and merges
them into ONE combined chart (a song charting on more platforms and
at better ranks scores higher), then intersects with the built-in
library index so the app only ever shows songs it can actually play.

Output: data/hot.json  {"date": "YYYY-MM-DD", "songs": [
  {"name": ..., "meta": "N 家上榜 · X 音", "bid": <library id>}, ...]}

Failure policy: if fewer than two platforms answer, the script
exits non-zero and writes nothing - a loud failure in the Actions
log, never a silently empty chart. Soda Music's public chart is
the least open of the four: its fetcher is best-effort and may
return nothing until a working public endpoint is confirmed.
"""

import json
import os
import re
import sys
import urllib.request
from datetime import date

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
# The workflow extracts the library index from the current plugin
# package and points LIBRARY_INDEX at it; a local run falls back to a
# copy placed next to this script. (No machine-specific paths.)
INDEX = os.environ.get("LIBRARY_INDEX") or os.path.join(HERE, "index.json")
OUT = os.path.join(REPO, "data", "hot.json")
UA = {"User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)"}


def fetch_json(url, timeout=20):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", "replace"))


def fetch_text(url, timeout=20):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", "replace")


def chart_netease():
    """NetEase Cloud Music hot chart (playlist 3778678), public API."""
    data = fetch_json(
        "https://music.163.com/api/playlist/detail?id=3778678")
    tracks = data["result"]["tracks"][:50]
    return [(t["name"], t["artists"][0]["name"]) for t in tracks]


def chart_qq():
    """QQ Music hot chart (top list 26), public API."""
    data = fetch_json(
        "https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg"
        "?topid=26&format=json")
    songs = data["songlist"][:50]
    return [
        (s["data"]["songname"], s["data"]["singer"][0]["name"])
        for s in songs
    ]


def chart_kugou():
    """Kugou TOP500 public ranking page."""
    data = fetch_json(
        "https://www.kugou.com/yy/rank/home/1-8888.html?from=rank")
    songs = data["data"]["info"][:50]
    out = []
    for s in songs:
        filename = s.get("filename", "")
        if " - " in filename:
            artist, name = filename.split(" - ", 1)
        else:
            artist, name = "", filename
        out.append((name.strip(), artist.strip()))
    return out


def chart_soda():
    """Soda Music (汽水音乐): no stable public chart API is known.

    Best-effort placeholder: returns an empty chart so the merge
    proceeds with the other three platforms. Replace with a real
    endpoint when one is confirmed; the merge tolerates a missing
    platform by design.
    """
    return []


FETCHERS = {
    "网易云": chart_netease,
    "QQ音乐": chart_qq,
    "酷狗": chart_kugou,
    "汽水": chart_soda,
}


def normalize(text):
    text = text.lower()
    text = re.sub(r"[（(].*?[)）]", "", text)
    text = re.sub(r"[\s\-—·・'’\"“”《》]", "", text)
    return text


def main():
    charts = {}
    for name, fn in FETCHERS.items():
        try:
            rows = fn()
            if rows:
                charts[name] = rows
                print(f"{name}: {len(rows)} songs")
            else:
                print(f"{name}: no data (skipped)")
        except Exception as exc:  # noqa: BLE001 - report and continue
            print(f"{name}: FAILED {exc}")
    if len(charts) < 2:
        print("ERROR: fewer than two platforms answered; aborting")
        return 1

    # Merge: score = sum over platforms of (51 - rank), plus a bonus
    # per extra platform so multi-platform songs float to the top.
    merged = {}
    for platform, rows in charts.items():
        for rank, (title, artist) in enumerate(rows, start=1):
            key = normalize(title)
            entry = merged.setdefault(
                key, {"name": title, "artist": artist, "score": 0,
                      "platforms": set()})
            entry["score"] += 51 - rank
            entry["platforms"].add(platform)
    for entry in merged.values():
        entry["score"] += 25 * (len(entry["platforms"]) - 1)
    ranked = sorted(merged.values(), key=lambda e: -e["score"])

    with open(INDEX, encoding="utf-8") as fh:
        library = json.load(fh)
    by_title = {}
    for song in library:
        by_title.setdefault(normalize(song["n"]), []).append(song)

    out = []
    for entry in ranked:
        candidates = by_title.get(normalize(entry["name"]), [])
        if not candidates:
            continue
        # Prefer the candidate whose author matches the chart artist;
        # otherwise take the one with the most notes (fullest sheet).
        artist_key = normalize(entry["artist"])
        match = next(
            (c for c in candidates if normalize(c["a"]) == artist_key),
            None) or max(candidates, key=lambda c: c["c"])
        out.append({
            "name": match["n"],
            "meta": f"{len(entry['platforms'])} 家上榜 · {match['c']} 音",
            "bid": match["i"],
        })
        if len(out) >= 50:
            break

    payload = {"date": date.today().isoformat(), "songs": out}
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=1)
    print(f"wrote {OUT}: {len(out)} songs in library")
    return 0


if __name__ == "__main__":
    sys.exit(main())
