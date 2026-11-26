#!/usr/bin/python3
# -*- coding: utf-8 -*-
"""查自建 Finder 标签的实际颜色号（1灰 2绿 3紫 4蓝 5黄 6红 7橙；空=未知）

来源优先级：1) 已打该标签的真实条目（读扩展属性投票）2) 本地缓存 tag_colors.json
"""
import os
import sys
import json
import plistlib
import subprocess
from collections import Counter

ATTR = "com.apple.metadata:_kMDItemUserTags"
CACHE = os.path.expanduser("~/Library/Application Support/批量打标签/tag_colors.json")
VALID = {"1", "2", "3", "4", "5", "6", "7"}


def sample_paths(tag, limit=8, timeout=6):
    if "'" in tag:
        return []
    q = "kMDItemUserTags == '%s'" % tag
    try:
        r = subprocess.run(["mdfind", q], capture_output=True, text=True, timeout=timeout)
    except Exception:
        return []
    return [p for p in r.stdout.splitlines() if p][:limit]


def read_tags(path):
    try:
        r = subprocess.run(["xattr", "-px", ATTR, path],
                           capture_output=True, text=True, timeout=5)
    except Exception:
        return []
    if r.returncode != 0:
        return []
    try:
        value = plistlib.loads(bytes.fromhex(r.stdout.strip()))
    except Exception:
        return []
    return value if isinstance(value, list) else []


def vote_from_files(tag):
    votes = Counter()
    hits = 0
    for path in sample_paths(tag):
        if not os.path.exists(path):
            continue
        hits += 1
        for t in read_tags(path):
            if not isinstance(t, str):
                continue
            parts = t.split("\n")
            if parts[0] == tag and len(parts) > 1 and parts[1] in VALID:
                votes[parts[1]] += 1
    if not votes:
        return ""
    return votes.most_common(1)[0][0]


def load_cache():
    try:
        with open(CACHE, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_cache(data):
    try:
        os.makedirs(os.path.dirname(CACHE), exist_ok=True)
        with open(CACHE, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=1)
    except Exception:
        pass


def main():
    tag = ""
    argv = sys.argv[1:]
    i = 0
    while i < len(argv):
        if argv[i] == "--tag" and i + 1 < len(argv):
            tag = argv[i + 1]
            i += 2
        else:
            i += 1
    if not tag:
        print("")
        return 2

    color = vote_from_files(tag)
    cache = load_cache()
    if color:
        cache[tag] = color
        save_cache(cache)
    else:
        color = cache.get(tag, "")
        if color not in VALID:
            color = ""
    print(color)
    return 0


if __name__ == "__main__":
    sys.exit(main())
