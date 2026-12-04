#!/usr/bin/env python3
"""Publish a Vitals build to the AltStore source.

Run by the publish-altstore job after a successful build of build/alt-runner:

1. Creates a GitHub Release `vitals-build-<run>` holding the IPA.
2. Deletes all but the newest KEEP of those releases (and their tags).
3. Rewrites source.json in the `altstore` branch checkout so AltStore sees
   the new build as an update.

Usage: altstore_source.py <ipa> <meta.json> <site dir>
Env: GH_TOKEN, REPO (owner/name), SHA, RUN_NUMBER.
"""

import json
import time
import os
import re
import subprocess
import sys
from datetime import datetime, timezone

KEEP = 5
TAG_PREFIX = "vitals-build-"
ASSET_NAME = "Vitals.ipa"


def gh(*args, capture=True):
    result = subprocess.run(["gh", *args], check=True, text=True, capture_output=capture)
    return result.stdout if capture else ""


def main():
    ipa, meta_path, site = sys.argv[1:4]
    repo, sha, run = os.environ["REPO"], os.environ["SHA"], os.environ["RUN_NUMBER"]
    meta = json.load(open(meta_path))
    version, build = meta["version"], meta["build"]

    # 1. The release for this build, notes from the commit message.
    message = gh("api", f"repos/{repo}/commits/{sha}", "--jq", ".commit.message").strip()
    message = re.sub(r"\n+(Co-Authored-By|Claude-Session):.*", "", message, flags=re.S).strip()
    named = os.path.join(os.path.dirname(ipa), ASSET_NAME)
    os.replace(ipa, named)
    tag = f"{TAG_PREFIX}{run}"
    gh(
        "release", "create", tag, named,
        "--repo", repo,
        "--target", sha,
        "--title", f"Vitals {version} (build {build})",
        "--notes", message or f"Build {build}",
        "--prerelease",
        capture=False,
    )

    # 2. Keep the newest few builds.
    releases = json.loads(gh("api", f"repos/{repo}/releases?per_page=100"))
    # The list can lag behind a release created a moment ago, which left the
    # source without the new build (build 29). Fetch it by tag, waiting for
    # its asset, and put it in the list ourselves.
    for _ in range(10):
        new = json.loads(gh("api", f"repos/{repo}/releases/tags/{tag}"))
        if any(a["name"] == ASSET_NAME for a in new.get("assets", [])):
            break
        time.sleep(3)
    else:
        sys.exit(f"Release {tag} has no {ASSET_NAME} asset; source.json left unchanged")
    releases = [r for r in releases if r["tag_name"] != tag] + [new]
    builds = [r for r in releases if r["tag_name"].startswith(TAG_PREFIX)]
    builds.sort(key=lambda r: int(r["tag_name"][len(TAG_PREFIX):]), reverse=True)
    for old in builds[KEEP:]:
        gh("release", "delete", old["tag_name"], "--repo", repo, "--yes", "--cleanup-tag", capture=False)
    builds = builds[:KEEP]

    # 3. source.json, newest version first.
    versions = []
    for r in builds:
        asset = next((a for a in r["assets"] if a["name"] == ASSET_NAME), None)
        match = re.match(r"Vitals (\S+) \(build (\d+)\)", r["name"] or "")
        if not asset or not match:
            continue
        notes = (r["body"] or "").strip()
        versions.append({
            "version": match.group(1),
            "buildVersion": match.group(2),
            "date": r["published_at"] or r["created_at"],
            "localizedDescription": notes[:1500],
            "downloadURL": asset["browser_download_url"],
            "size": asset["size"],
            "minOSVersion": meta.get("minOSVersion", "18.0"),
        })

    raw = f"https://raw.githubusercontent.com/{repo}/altstore"
    source = {
        "name": "Vitals",
        "identifier": f"io.github.{repo.split('/')[0].lower()}.vitals",
        "subtitle": "Builds of Vitals from GitHub",
        "description": "Every successful build of Vitals, the NEET PG study app built on Amgi.",
        "iconURL": f"{raw}/icon.png",
        "sourceURL": f"{raw}/source.json",
        "tintColor": "#B3121B",
        "apps": [{
            "name": "Vitals",
            "bundleIdentifier": meta["bundleIdentifier"],
            "developerName": repo.split("/")[0],
            "subtitle": "Flashcards and NEET PG study plan",
            "localizedDescription": "Anki-compatible flashcards with a study plan, calendar and QBank tracking.",
            "iconURL": f"{raw}/icon.png",
            "tintColor": "#B3121B",
            "category": "education",
            "versions": versions,
            "appPermissions": {
                "entitlements": meta.get("entitlements", []),
                "privacy": meta.get("privacy", {}),
            },
        }],
        "news": [],
    }
    with open(os.path.join(site, "source.json"), "w") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"Published {tag}; source lists {len(versions)} build(s), updated {datetime.now(timezone.utc).isoformat()}")


if __name__ == "__main__":
    main()
