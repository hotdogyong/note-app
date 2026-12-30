#!/usr/bin/env python3
"""模擬器用不到的系統服務（一行印一個名稱），sim.yml 用 launchctl disable 登記後重開（會記住）。
GitHub 的 Mac 只有 7 GB 記憶體，剛開機的 iPad 模擬器會同時跑四百多個程式，
記憶體塞滿、整台停住好幾分鐘（2026-12-24 查到）。
用法：python3 ci/quiet.py <模擬器編號> [設定檔路徑寫到哪裡]（路徑用 \\0 隔開，給 xargs -0 用）
"""
import json
import os
import plistlib
import re
import subprocess
import sys

QUIET = re.compile(
    r"intelligence|photoanalysis|mediaanalysis|photolibraryd|assetsd|suggest|spotlight|searchd|corespeech|siri|assistant"
    r"|modelcatalog|modelmanager|generative|knowledge|proactive|health|news|stocks|weather|tipsd|podcast|gamed|gamecenter"
    r"|gamecontroller|homed|homeenergy|itunesstored|appstore|storekit|cloudd|\bbird|translation|maps|geod|navd|fitness|fitcore"
    r"|sleepd|wallet|passd|financ|exchangesync|calaccess|remindd|contactsd|accountsd|dmd|mobileasset|parsec|amsaccounts"
    r"|amsengagement|appleaccount|triald|feedback|diagnostic|analytics|journal|screentime|familycircle|family|findmy|icloud"
    r"|nearby|rapport|sharingd|audioaccessory|voicememo|videosubscription|askpermission|replicator|linkd|appintents"
    r"|textunderstanding|momentsd|coreduet|contextstore|biome|maild|routined|bookmark|peopled|avatarsd|carkitd|nanotimekit"
    r"|nanoprefsync|sociallayer|assetsubscription|assetcache|adprivacy|tvremoted|medialibraryd|fileindexer|usagetracking"
    r"|clipserviced|cmfsync|dataaccess|revisiond|identityservices|ids_simd|\bwcd|followup|businessservices|cdpd|mobiletimer"
    r"|syncdefaults|deviceaccess|devicecheck|liveactivit|countryd|axassets|imagent|messages|facetime|watchlist|companion"
    r"|seymour|studentd|classroom|airplay|remotemanagement|softwareupdate|commerce|promotedcontent|\bind$|\bakd$", re.I)

# 名字有對到、但畫面或我們的 App 要用的，不可以關
KEEP = re.compile(r"springboard|backboard|runningboard|pasteboard|trustd|securityd|containermanager|installd|installcoordination"
                  r"|fontservices|cfprefsd|FileProvider|FileCoordination|inputui|textinput|webkit|nsurlsession|profiled", re.I)


def call(*args):
    return json.loads(subprocess.check_output(["xcrun", "simctl", "list", *args, "-j"]))


def main():
    udid = sys.argv[1]
    devices = call("devices")["devices"]
    runtime = next(k for k, v in devices.items() if any(d["udid"] == udid for d in v))
    info = next(r for r in call("runtimes")["runtimes"] if r["identifier"] == runtime)
    root = info.get("runtimeRoot") or os.path.join(info["bundlePath"], "Contents/Resources/RuntimeRoot")
    labels = {}
    for folder in ("System/Library/LaunchDaemons", "System/Library/LaunchAgents"):
        path = os.path.join(root, folder)
        for name in os.listdir(path) if os.path.isdir(path) else []:
            if not name.endswith(".plist"):
                continue
            try:
                with open(os.path.join(path, name), "rb") as f:
                    labels[plistlib.load(f).get("Label") or name[:-6]] = os.path.join(path, name)
            except Exception as e:                       # 讀不懂的那一個跳過就好
                print(f"{name}: {e}", file=sys.stderr)
    chosen = sorted(l for l in labels if QUIET.search(l) and not KEEP.search(l))
    print(f"{runtime}：{len(labels)} 個服務，關 {len(chosen)} 個", file=sys.stderr)
    print("\n".join(chosen))
    if len(sys.argv) > 2:
        with open(sys.argv[2], "w") as f:
            f.write("".join(labels[l] + "\0" for l in chosen))


main()
