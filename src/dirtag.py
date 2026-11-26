#!/usr/bin/python3
# -*- coding: utf-8 -*-
"""给文件夹、子文件夹和里面的文件批量打 Finder 标签（单进程，写失败会记录明细）"""
import os
import sys
import plistlib
import datetime
import ctypes
import ctypes.util

ATTR = "com.apple.metadata:_kMDItemUserTags"
LOGPATH = os.path.expanduser("~/Library/Logs/批量打标签.log")
SKIP_NAMES = (".DS_Store", ".localized")

_libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
_libc.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                           ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
_libc.getxattr.restype = ctypes.c_ssize_t
_libc.setxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p,
                           ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
_libc.setxattr.restype = ctypes.c_int


def read_xattr(path):
    """读扩展属性，返回 bytes 或 None；真错误抛 OSError"""
    size = 4096
    while True:
        buf = ctypes.create_string_buffer(size)
        n = _libc.getxattr(path.encode("utf-8"), ATTR.encode("utf-8"),
                           buf, ctypes.c_size_t(size), 0, 0)
        if n < 0:
            e = ctypes.get_errno()
            if e == 93 or e == 1:  # ENOATTR(93) / EPERM
                return None
            raise OSError(e, os.strerror(e))
        if n > size:
            size = n
            continue
        return buf.raw[:n]


def write_xattr(path, data):
    n = _libc.setxattr(path.encode("utf-8"), ATTR.encode("utf-8"),
                       data, ctypes.c_size_t(len(data)), 0, 0)
    if n != 0:
        e = ctypes.get_errno()
        raise OSError(e, os.strerror(e))


def parse_args(argv):
    tag, color, mode, folders = None, None, "deep", []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--tag" and i + 1 < len(argv):
            tag = argv[i + 1]
            i += 2
        elif a == "--color" and i + 1 < len(argv):
            color = argv[i + 1] or None
            i += 2
        elif a == "--mode" and i + 1 < len(argv):
            mode = argv[i + 1]
            i += 2
        else:
            folders.append(a)
            i += 1
    return tag, color, mode, folders


def read_tags(path):
    """读现有标签列表；读不了按空处理（写的时候若真无权限会报出来）"""
    try:
        raw = read_xattr(path)
    except OSError as e:
        if e.errno == 1:  # EPERM
            return []
        raise
    if not raw:
        return []
    try:
        tags = plistlib.loads(raw)
    except Exception:
        return []
    if not isinstance(tags, list):
        return []
    return [t for t in tags if isinstance(t, str)]


def apply_tag(path, tag, color):
    """标签放第 0 位；同名旧标签（含无颜色/旧颜色）替换掉；返回 ok / skip"""
    desired = tag + "\n" + color if color else tag
    tags = read_tags(path)
    others = [t for t in tags if t.split("\n", 1)[0] != tag]
    if tags and tags[0] == desired and len(tags) == len(others) + 1:
        return "skip"
    write_xattr(path, plistlib.dumps([desired] + others, fmt=plistlib.FMT_BINARY))
    return "ok"


def iter_targets(root, mode):
    """根目录本身先打；flat 只加本层文件；deep 再加所有子文件夹与其内文件"""
    yield root
    if mode == "flat":
        try:
            entries = list(os.scandir(root))
        except OSError:
            return
        for e in entries:
            try:
                if e.is_symlink() or not e.is_file(follow_symlinks=False):
                    continue
            except OSError:
                continue
            if e.name in SKIP_NAMES:
                continue
            yield e.path
        return
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        for d in list(dirnames):
            p = os.path.join(dirpath, d)
            if os.path.islink(p):
                dirnames.remove(d)
                continue
            yield p                      # 子文件夹本身
        for name in filenames:
            if name in SKIP_NAMES:
                continue
            p = os.path.join(dirpath, name)
            if os.path.islink(p):
                continue
            yield p


def main():
    tag, color, mode, folders = parse_args(sys.argv[1:])
    if not tag or not folders:
        print("ERR 参数不足")
        return 2

    ok = skip = fail = 0
    failures = []
    for root in folders:
        if not os.path.isdir(root):
            fail += 1
            failures.append((root, "ENOTDIR", "不是文件夹"))
            continue
        for path in iter_targets(root, mode):
            try:
                if apply_tag(path, tag, color) == "skip":
                    skip += 1
                else:
                    ok += 1
            except OSError as e:
                fail += 1
                failures.append((path, errno_name(e), str(e)))
            except Exception as e:
                fail += 1
                failures.append((path, "ERR", str(e)))

    if failures:
        try:
            os.makedirs(os.path.dirname(LOGPATH), exist_ok=True)
            with open(LOGPATH, "a", encoding="utf-8") as f:
                stamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
                f.write("\n[%s] 标签「%s」失败 %d 个\n" % (stamp, tag, len(failures)))
                for p, code, msg in failures:
                    f.write("  %s | %s | %s\n" % (p, code, msg))
        except Exception:
            pass

    print("OK %d SKIP %d FAIL %d" % (ok, skip, fail))
    if failures:
        print("LOG %s" % LOGPATH)
    return 0


def errno_name(e):
    import errno as en
    for n in dir(en):
        if n.startswith("E") and getattr(en, n) == e.errno:
            return n
    return "E%d" % (e.errno or -1)


if __name__ == "__main__":
    sys.exit(main())
