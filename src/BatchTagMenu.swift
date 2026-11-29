// BatchTagMenu.swift — 访达「批量打标签」服务：原生玻璃菜单 + 打标签引擎
// 编译：xcrun swiftc -O -o BatchTagMenu BatchTagMenu.swift
import AppKit
import SQLite3
import ApplicationServices
import UserNotifications

let kTagAttr = "com.apple.metadata:_kMDItemUserTags"
let kLogPath = NSHomeDirectory() + "/Library/Logs/批量打标签.log"
let kSkipNames: Set<String> = [".DS_Store", ".localized"]
let kColorNames = ["无", "灰", "绿", "紫", "蓝", "黄", "红", "橙"]

struct TagDef { let name: String; let color: Int }   // color 0 = 无颜色

func colorName(_ c: Int) -> String { kColorNames[max(0, min(7, c))] }
func nsColor(_ c: Int) -> NSColor {
    switch c {
    case 1: return .systemGray
    case 2: return .systemGreen
    case 3: return .systemPurple
    case 4: return .systemBlue
    case 5: return .systemYellow
    case 6: return .systemRed
    case 7: return .systemOrange
    default: return .systemGray
    }
}

// 运行留痕：记下每次被谁带着什么参数启动，便于现场排错
// 日志锁：引擎后台线程与主线程都会追加日志，串行化避免行交错
let kLogLock = NSLock()
func trace(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let line = "[\(f.string(from: Date()))] \(s)\n"
    kLogLock.lock(); defer { kLogLock.unlock() }
    if let h = FileHandle(forWritingAtPath: kLogPath) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(to: URL(fileURLWithPath: kLogPath), atomically: true, encoding: .utf8)
    }
}

// MARK: - 标签定义

enum TagStore {
    static let system: [TagDef] = [("Red", 6), ("Orange", 7), ("Yellow", 5), ("Green", 2),
                                   ("Blue", 4), ("Purple", 3), ("Gray", 1)].map { TagDef(name: $0.0, color: $0.1) }
    static var systemNames: Set<String> { Set(system.map { $0.name }) }

    /// 访达自己的标签定义（iCloud 键值库里的 FinderTagDict），只读。读不到返回 nil。
    /// 颜色定义：优先读访达键值库，读不到就用上次成功时的缓存
    static let cachePath = NSHomeDirectory() + "/Library/Application Support/批量打标签/tag-colors.json"

    static func cached() -> [String: Int]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: cachePath)),
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Int], !d.isEmpty else { return nil }
        return d
    }

    static func writeCache(_ d: [String: Int]) {
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(atPath: (cachePath as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: cachePath), options: [.atomic]) // 审查修复(P3)：并发写不再留半个 JSON
    }

    /// 面板出现后再去刷颜色缓存，避免启动阶段抢磁盘
    static func refreshLater() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            if let fresh = finderDefinitions(), !fresh.isEmpty { writeCache(fresh) }
        }
    }

    /// 面板用：缓存命中就立刻返回，键值库放到后台刷新（下次启动即生效）
    static func definitions() -> [String: Int]? {
        if let d = cached() {
            trace("颜色来源=缓存 \(d.count) 条（后台刷新中）")
            return d
        }
        if let d = finderDefinitions(), !d.isEmpty {
            writeCache(d)
            trace("颜色来源=访达键值库 \(d.count) 条（首次，已建缓存）")
            return d
        }
        trace("颜色来源=读不到")
        return nil
    }

    static func finderDefinitions() -> [String: Int]? {
        let fm = FileManager.default
        let base = NSHomeDirectory() + "/Library/Daemon Containers"
        guard let containers = try? fm.contentsOfDirectory(atPath: base) else { return nil }
        for c in containers {
            let db = base + "/" + c + "/Data/com.apple.kvs/com.apple.KeyValueService-Production.sqlite"
            guard fm.fileExists(atPath: db) else { continue }
            let tmp = NSTemporaryDirectory() + "batchtag-kvs-" + UUID().uuidString + "/"
            try? fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(atPath: tmp) }
            for suffix in ["", "-wal", "-shm"] {
                let src = db + suffix
                if fm.fileExists(atPath: src) { try? fm.copyItem(atPath: src, toPath: tmp + "kvs.sqlite" + suffix) }
            }
            guard let blob = queryBlob(tmp + "kvs.sqlite"),
                  let plist = try? PropertyListSerialization.propertyList(from: blob, options: [], format: nil) as? [String: Any],
                  let tags = plist["FinderTags"] as? [[String: Any]] else { continue }
            var out: [String: Int] = [:]
            for t in tags {
                if let n = t["n"] as? String, let l = t["l"] as? Int { out[n] = l }
            }
            if !out.isEmpty { return out }
        }
        return nil
    }

    private static func queryBlob(_ path: String) -> Data? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "select ZPLISTDATAVALUE from ZSYDMANAGEDKEYVALUE where ZKEY='FinderTagDict' limit 1", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let p = sqlite3_column_blob(stmt, 0) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, 0)))
    }

    /// 自建标签：按访达收藏顺序在前，其余在后
    static func customTags(defs: [String: Int]?) -> [TagDef] {
        var out: [TagDef] = []
        var seen = Set<String>()
        func add(_ n: String) {
            guard !n.isEmpty, !systemNames.contains(n), !seen.contains(n) else { return }
            seen.insert(n)
            out.append(TagDef(name: n, color: defs?[n] ?? 0))
        }
        (UserDefaults(suiteName: "com.apple.finder")?.stringArray(forKey: "FavoriteTagNames") ?? []).forEach(add)
        ((defs ?? [:]).keys).sorted().forEach(add)
        return out
    }
}

// MARK: - 访达落点（仅在授予辅助功能后可用）

func axValue(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
    return v
}

func axPoint(_ el: AXUIElement, _ attr: String) -> CGPoint? {
    guard let v = axValue(el, attr), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}

func axSize(_ el: AXUIElement, _ attr: String) -> CGSize? {
    guard let v = axValue(el, attr), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var sz = CGSize.zero
    return AXValueGetValue(v as! AXValue, .cgSize, &sz) ? sz : nil
}

func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    (axValue(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}


/// 读一行（AXRow）显示的名字：先试 AXTitle，再挖子元素的 AXValue
func axRowName(_ row: AXUIElement, _ depth: Int = 0) -> String? {
    if let t = axValue(row, kAXTitleAttribute) as? String, !t.isEmpty { return t }
    if let v = axValue(row, kAXValueAttribute) as? String, !v.isEmpty { return v }
    if depth >= 2 { return nil }
    for c in axChildren(row) {
        if let n = axRowName(c, depth + 1) { return n }
    }
    return nil
}

/// 深度优先找第一个「选中行宽度≥280」的 outline，命中就返回，避免全树遍历
func axFirstWideSelection(_ el: AXUIElement, _ depth: Int = 0) -> (AXUIElement, AXUIElement)? {
    if let r = axValue(el, kAXRoleAttribute) as? String, r == "AXOutline",
       let rows = axValue(el, kAXSelectedRowsAttribute) as? [AXUIElement], let row = rows.first,
       let sz = axSize(row, kAXSizeAttribute), sz.width >= 280 {
        return (el, row)
    }
    if depth >= 6 { return nil }
    for k in axChildren(el) {
        if let hit = axFirstWideSelection(k, depth + 1) { return hit }
    }
    return nil
}

func axCollectOutlines(_ el: AXUIElement, _ depth: Int = 0, _ out: inout [AXUIElement]) {
    if let r = axValue(el, kAXRoleAttribute) as? String, r == "AXOutline" { out.append(el) }
    if depth >= 6 { return }
    for k in axChildren(el) { axCollectOutlines(k, depth + 1, &out) }
}

/// 访达"选中那一行"的左上角（AppKit 坐标，y 为顶边）。没授权取不到返回 nil
/// 规则：
/// 1) 按窗口前后顺序找，用第一个「有宽选中行」的窗口，避免误取后台窗口或边栏；
/// 2) 窗口里有两个 outline——左边栏（约 220pt）和文件列表（约 700pt），只认宽的；
/// 3) 行若在窗口可见区之外（滚出去了），先 AXScrollToVisible 把它滚进来，保证那一行真的看得见。
func finderRowAnchor() -> CGPoint? {
    guard AXIsProcessTrusted() else { return nil }
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    let tAX = CFAbsoluteTimeGetCurrent()
    guard let wins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
    let tWin = CFAbsoluteTimeGetCurrent()
    let screenH = NSScreen.screens.first?.frame.maxY ?? 0

    for (wi, win) in wins.enumerated() {
        guard let (outline, row) = axFirstWideSelection(win) else { continue }
        let tSel = CFAbsoluteTimeGetCurrent()

        var rowPoint = axPoint(row, kAXPositionAttribute)
        var rowSize = axSize(row, kAXSizeAttribute)
        guard let rp = rowPoint, let rs = rowSize else { continue }

        // 可见性：窗口边界放容差；只要落在可见行集合里也算可见，避免白等
        var boundsOK = true
        if let wp = axPoint(win, kAXPositionAttribute), let ws = axSize(win, kAXSizeAttribute) {
            boundsOK = rp.y >= wp.y + 6 && rp.y + rs.height <= wp.y + ws.height + 6
        }
        var visible = boundsOK
        if !visible, !prefetching, let hint = anchorHintPath {
            // 首选：让访达自己滚到这一项，保证那一行真的在视野里
            let pr = Process()
            pr.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            let escHint = hint.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            // 审查修复(P1 2026-11-29)：包 2 秒超时，Finder 卡壳不再把主线程拖到 Apple 事件默认 120 秒
            pr.arguments = ["-e", "with timeout of 2 seconds\ntell application \"Finder\" to reveal (POSIX file \"\(escHint)\" as alias)\nend timeout"]
            try? pr.run(); pr.waitUntilExit()
            usleep(120_000)
            trace("行不在视野，已让访达 reveal 该项")
            rowPoint = axPoint(row, kAXPositionAttribute)
            rowSize = axSize(row, kAXSizeAttribute)
            if let rp3 = rowPoint { trace("reveal 后行位置 AX=(\(Int(rp3.x)),\(Int(rp3.y)))") }
            visible = true
        }
        if !visible {
            let act = AXUIElementPerformAction(row, "AXScrollToVisible" as CFString)
            trace("选中行不在可见区，滚动到可见 结果=\(act.rawValue)")
            if act == .success { usleep(35_000) }
            rowPoint = axPoint(row, kAXPositionAttribute)
            rowSize = axSize(row, kAXSizeAttribute)
            guard let rp2 = rowPoint else { continue }
            trace("滚动后行位置 AX=(\(Int(rp2.x)),\(Int(rp2.y)))")
        }

        guard let pt = rowPoint else { continue }
        let anchor = CGPoint(x: pt.x, y: screenH - pt.y)
        trace("命中窗口[\(wi)] 宽=\(Int(rs.width)) 可见=\(visible ? "是" : "已滚动") 锚点=(\(Int(anchor.x)),\(Int(anchor.y))) 分解:取窗口=\(Int((tWin-tAX)*1000))ms 找选中行=\(Int((tSel-tWin)*1000))ms 读行位置=\(Int((CFAbsoluteTimeGetCurrent()-tSel)*1000))ms")
        return anchor
    }
    return nil
}

// MARK: - 引擎

enum Engine {
    struct Result { var ok = 0, skip = 0, fail = 0; var failures: [(String, String)] = [] }

    static let cLock = NSLock()
    private static var _cancel = false
    static var cancel: Bool {
        get { cLock.lock(); defer { cLock.unlock() }; return _cancel }
        set { cLock.lock(); _cancel = newValue; cLock.unlock() }
    }
    static let maxPaths = 120_000

    static func readTags(_ path: String) throws -> [String] {
        let size = getxattr(path, kTagAttr, nil, 0, 0, 0)
        if size <= 0 {
            if size < 0 { let e = errno; if e != ENOATTR && e != EPERM { throw NSError(domain: NSPOSIXErrorDomain, code: Int(e)) } }
            return []
        }
        var buf = [UInt8](repeating: 0, count: size)
        let n = getxattr(path, kTagAttr, &buf, size, 0, 0)
        // 读失败必须抛错计 fail，不能当「无标签」返回空——否则 apply 会拿空列表覆盖掉旧标签
        if n < 0 {
            let e = errno
            if e == ENOATTR { return [] }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(e))
        }
        if n == 0 { return [] }
        guard let list = try? PropertyListSerialization.propertyList(from: Data(buf[0..<n]), options: [], format: nil) as? [String] else { return [] }
        return list
    }

    static func writeTags(_ path: String, _ tags: [String]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0)
        let r = data.withUnsafeBytes { raw -> Int32 in setxattr(path, kTagAttr, raw.baseAddress, data.count, 0, 0) }
        if r != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    /// 目标：源文件夹本身；deep 时含所有子文件夹本身；两种模式都含各自范围内的文件
    /// 审查修复(P1 2026-11-29)：触顶不再静默——lastHitCap 置位，完成弹窗明示「可能还有未处理项」
    static var lastHitCap = false
    static func targets(root: String, deep: Bool) -> [String] {
        var out = [root]
        lastHitCap = false
        var errs = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        // 根目录本身是包（如 .app）时与子级包同口径：只打根，不深入内部
        let rootPkg = (try? URL(fileURLWithPath: root).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        // errorHandler 返回 true＝跳过这一条继续，别让一次读失败把整棵子树提前截断
        if !rootPkg, let en = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in errs += 1; return true }) {
            for case let u as URL in en {
                if cancel || out.count >= maxPaths { if !cancel { lastHitCap = true; trace("已达上限 \(maxPaths)，剩余目标未收录") }; break }
                guard let rv = try? u.resourceValues(forKeys: keys), rv.isSymbolicLink != true else { continue }
                if rv.isDirectory == true {
                    if deep { out.append(u.path) }
                    if !deep || rv.isPackage == true { en.skipDescendants() }
                } else if !kSkipNames.contains(u.lastPathComponent) {
                    out.append(u.path)
                }
            }
        }
        if errs > 0 { trace("枚举有 \(errs) 条读失败，已跳过（root=\(root)）") }
        return out
    }

    /// 只数不扫：与 targets 同规则（跳过符号链接、包、隐藏名），受同一上限约束
    static func countTargets(root: String, deep: Bool, progress: ((Int) -> Void)? = nil) -> Int {
        var n = 1
        var tick = 0
        var errs = 0
        lastHitCap = false
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        // 与 targets 同口径：根目录是包时只数根
        let rootPkg = (try? URL(fileURLWithPath: root).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        if !rootPkg, let en = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in errs += 1; return true }) {
            for case let u as URL in en {
                if n >= maxPaths || cancel { if !cancel { lastHitCap = true }; break }
                guard let rv = try? u.resourceValues(forKeys: keys), rv.isSymbolicLink != true else { continue }
                if rv.isDirectory == true {
                    if deep { n += 1 }
                    if !deep || rv.isPackage == true { en.skipDescendants() }
                } else if !kSkipNames.contains(u.lastPathComponent) {
                    n += 1
                }
                tick += 1
                if tick % 1000 == 0 { progress?(n) }
            }
        }
        if errs > 0 { trace("统计时 \(errs) 条读失败，已跳过（root=\(root)）") }
        return n
    }

    static func count(deep: Bool, folders: [String], progress: ((Int) -> Void)? = nil) -> Int {
        var total = 0
        for root in folders {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            let part = total
            total += countTargets(root: root, deep: deep) { n in progress?(part + n) }
        }
        progress?(total)
        return total
    }

    /// 新标签放第 0 位；同名旧标签（不论旧颜色）替换掉；已是目标状态则跳过
    static func apply(tag: String, color: Int, deep: Bool, folders: [String], progress: ((Int, String) -> Void)? = nil) -> Result {
        var res = Result()
        var cnt = 0
        let desired = color > 0 ? tag + "\n" + String(color) : tag
        for root in folders {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                res.fail += 1; res.failures.append((root, "不是文件夹")); continue
            }
            for path in targets(root: root, deep: deep) {
                if cancel { return res }
                do {
                    let tags = try readTags(path)
                    let others = tags.filter { $0.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) != tag }
                    if tags.count == others.count + 1, tags.first == desired {
                        res.skip += 1   // 跳过也计入进度（与 clear/remove 同口径），否则进度条到不了 100%
                    } else {
                        try writeTags(path, [desired] + others)
                        res.ok += 1
                    }
                } catch {
                    res.fail += 1; res.failures.append((path, "\(error)"))
                }
                cnt += 1
                if cnt % 100 == 0 { progress?(cnt, path) }
            }
        }
        if !res.failures.isEmpty { log(tag: tag, res.failures) }
        return res
    }

    /// 清掉旧式访达颜色标签（FinderInfo 字节 9 的第 1~3 位），返回是否真的改动过
    @discardableResult
    static func clearLegacyLabel(_ path: String) throws -> Bool {
        let fi = "com.apple.FinderInfo"
        let size = getxattr(path, fi, nil, 0, 0, 0)
        guard size >= 10 else { return false }
        var buf = [UInt8](repeating: 0, count: size)
        let n = getxattr(path, fi, &buf, size, 0, 0)
        guard n >= 10, (buf[9] & 0x0E) != 0 else { return false }
        buf[9] &= ~0x0E
        if buf.allSatisfy({ $0 == 0 }) {
            if removexattr(path, fi, 0) != 0 && errno != ENOATTR {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } else {
            let r = buf.withUnsafeBytes { setxattr(path, fi, $0.baseAddress, n, 0, 0) }
            if r != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        return true
    }

    /// 一键去标签：把选定范围内所有对象的标签清空（新式标签 + 旧式颜色标签都清，本来没有的跳过）
    static func clear(deep: Bool, folders: [String], progress: ((Int, String) -> Void)? = nil) -> Result {
        var res = Result()
        var cnt = 0
        for root in folders {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                res.fail += 1; res.failures.append((root, "不是文件夹")); continue
            }
            for path in targets(root: root, deep: deep) {
                if cancel { return res }
                do {
                    var changed = false
                    if try !readTags(path).isEmpty {
                        if removexattr(path, kTagAttr, 0) != 0 {
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                        changed = true
                    }
                    if try clearLegacyLabel(path) { changed = true }
                    if changed { res.ok += 1 } else { res.skip += 1 }
                } catch {
                    res.fail += 1; res.failures.append((path, "\(error)"))
                }
                cnt += 1
                if cnt % 100 == 0 { progress?(cnt, path) }
            }
        }
        if !res.failures.isEmpty { log(tag: "清除标签", res.failures) }
        return res
    }

    /// 收集选定范围内的现有标签名（忽略颜色），供「移除指定标签」弹窗选择
    static func collectTagNames(deep: Bool, folders: [String], progress: ((Int) -> Void)? = nil) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        var cnt = 0
        for root in folders {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else { continue }
            for path in targets(root: root, deep: deep) {
                if cancel { break }
                cnt += 1
                if cnt % 200 == 0 { progress?(cnt) }
                guard let tags = try? readTags(path) else { continue }
                for t in tags {
                    let n = String(t.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                    if !n.isEmpty, seen.insert(n).inserted { names.append(n) }
                }
            }
        }
        return names.sorted()
    }

    /// 只移除指定标签（按名字匹配，忽略颜色），其余标签保留；本来没有的跳过
    static func removeTag(name: String, deep: Bool, folders: [String], progress: ((Int, String) -> Void)? = nil) -> Result {
        var res = Result()
        var cnt = 0
        for root in folders {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                res.fail += 1; res.failures.append((root, "不是文件夹")); continue
            }
            for path in targets(root: root, deep: deep) {
                if cancel { return res }
                do {
                    let tags = try readTags(path)
                    let kept = tags.filter {
                        String($0.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "") != name
                    }
                    if kept.count == tags.count {
                        res.skip += 1
                    } else {
                        if kept.isEmpty {
                            if removexattr(path, kTagAttr, 0) != 0 && errno != ENOATTR {
                                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                            }
                        } else {
                            try writeTags(path, kept)
                        }
                        res.ok += 1
                    }
                } catch {
                    res.fail += 1; res.failures.append((path, "\(error)"))
                }
                cnt += 1
                if cnt % 100 == 0 { progress?(cnt, path) }
            }
        }
        if !res.failures.isEmpty { log(tag: "移除标签「\(name)」", res.failures) }
        return res
    }

    static func log(tag: String, _ failures: [(String, String)]) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var text = "\n[\(f.string(from: Date()))] 标签「\(tag)」失败 \(failures.count) 个\n"
        for (p, m) in failures { text += "  \(p) | \(m)\n" }
        let data = text.data(using: .utf8) ?? Data()
        kLogLock.lock(); defer { kLogLock.unlock() }
        if let h = FileHandle(forWritingAtPath: kLogPath) {
            h.seekToEndOfFile(); h.write(data); h.closeFile()
        } else {
            try? data.write(to: URL(fileURLWithPath: kLogPath))
        }
    }
}

// MARK: - 菜单视图

/// 一行彩色圆点，上方一行小字显示悬停的标签名
final class TagRowView: NSView {
    let tags: [TagDef]
    let pick: (TagDef) -> Void
    var hover = -1
    private let step: CGFloat = 26, r: CGFloat = 7, padX: CGFloat = 13, topH: CGFloat = 22
    private let placeholder: String

    init(tags: [TagDef], placeholder: String, width: CGFloat, pick: @escaping (TagDef) -> Void) {
        self.tags = tags; self.pick = pick; self.placeholder = placeholder
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: topH + 30))
    }
    required init?(coder: NSCoder) { fatalError() }

    private func centre(_ i: Int) -> NSPoint { NSPoint(x: padX + step * (CGFloat(i) + 0.5), y: 15) }
    private func index(at p: NSPoint) -> Int {
        for i in tags.indices where hypot(p.x - centre(i).x, p.y - centre(i).y) <= 11 { return i }
        return -1
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for ta in trackingAreas { removeTrackingArea(ta) }   // 先删旧再加，避免重复累积
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self))
    }
    override func resetCursorRects() { for i in tags.indices { addCursorRect(NSRect(x: centre(i).x - 11, y: 4, width: 22, height: 22), cursor: .pointingHand) } }
    override func mouseMoved(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        if i != hover { hover = i; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { hover = -1; needsDisplay = true }
    override func mouseDown(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        trace("圆点行收到点击 i=\(i) 局部=\(convert(event.locationInWindow, from: nil)) 标签数=\(tags.count)")
        if i >= 0 { pick(tags[i]) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = hover >= 0 ? tags[hover].name : placeholder
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: hover >= 0 ? NSColor.labelColor : NSColor.secondaryLabelColor]
        (text as NSString).draw(at: NSPoint(x: padX - 1, y: bounds.height - 15), withAttributes: attrs)
        for i in tags.indices {
            let c = centre(i)
            let rr = i == hover ? r + 1.5 : r
            let path = NSBezierPath(ovalIn: NSRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
            if tags[i].color > 0 { nsColor(tags[i].color).setFill(); path.fill() }
            else { NSColor.labelColor.setStroke(); path.lineWidth = 1.5; path.stroke() }
        }
    }
}

/// 范围开关：点一下切换，记住上次选择，不关闭菜单
final class ScopeView: NSView {
    private let seg: NSSegmentedControl
    init(width: CGFloat) {
        seg = NSSegmentedControl(labels: ["仅这一层", "含子文件夹"], trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 32))
        seg.frame = NSRect(x: 10, y: 5, width: width - 20, height: 22)
        seg.selectedSegment = UserDefaults.standard.bool(forKey: "scopeDeep") ? 1 : 0
        seg.target = self
        seg.action = #selector(changed)
        addSubview(seg)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { UserDefaults.standard.set(seg.selectedSegment == 1, forKey: "scopeDeep") }
}

// MARK: - 玻璃面板零件

/// 自上而下排布的容器（玻璃内容视图）
final class ContentView: NSView {
    override var isFlipped: Bool { true }
}

/// 无标题栏、可成为 key 的浮层面板（与系统菜单同级窗口层）
final class PickerWindow: NSPanel, NSWindowDelegate {
    var onResign: (() -> Void)?
    var shownAt = Date()
    var everKeyed = false
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    func windowDidBecomeKey(_ notification: Notification) { everKeyed = true }
    func windowDidResignKey(_ notification: Notification) {
        // 弹出来 300ms 内就被夺焦点（访达菜单还没收、或系统重复投递）不算用户取消，否则会「闪一下就没了」
        if Date().timeIntervalSince(shownAt) < 0.3 {
            trace("面板立即失焦，忽略（<\(Int(Date().timeIntervalSince(shownAt)*1000))ms）")
            return
        }
        // 从没拿到过焦点就「失焦」不成立——多半是别的进程抢走前台，用户根本没机会操作。
        // 这种情况不关窗，交给点外面关闭的兜底逻辑；拿到过焦点才算用户点了别处。
        if !everKeyed {
            trace("面板从未获得焦点，忽略这次失焦（窗口保留）")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.isVisible, !self.everKeyed else { return }
                NSApp.activate(ignoringOtherApps: true)
                self.makeKeyAndOrderFront(nil)
                self.makeKey()
                trace("二次补焦点 结果=\(self.isKeyWindow)")
            }
            return
        }
        trace("面板失焦")
        onResign?()
    }
}

/// 一行可点的动作行（如「自定标签…」「清除全部标签」）
final class ActionRowView: NSView {
    let title: String
    let icon: String
    var action: () -> Void
    private var hover = false
    init(title: String, icon: String = "tag", width: CGFloat, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 26))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for ta in trackingAreas { removeTrackingArea(ta) }   // 先删旧再加，避免重复累积
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self))
    }
    override func resetCursorRects() {
        addCursorRect(NSRect(x: 6, y: 2, width: bounds.width - 12, height: bounds.height - 4), cursor: .pointingHand)
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
    override func mouseDown(with event: NSEvent) { action() }
    override func draw(_ dirtyRect: NSRect) {
        if hover {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: NSRect(x: 8, y: 2, width: bounds.width - 16, height: bounds.height - 4), xRadius: 5, yRadius: 5).fill()
        }
        let img = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        img?.draw(in: NSRect(x: 13, y: 7, width: 12, height: 12))
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]
        (title as NSString).draw(at: NSPoint(x: 31, y: 6), withAttributes: attrs)
    }
}

// MARK: - 进度窗（磁盘/外置卷慢时不再让界面卡死）

final class CancelTarget: NSObject {
    static let shared = CancelTarget()
    @objc func stop() {
        Engine.cancel = true
    }
}

final class ProgressBox {
    let w: NSWindow
    let label: NSTextField
    let bar: NSProgressIndicator      // 确定进度条（.bar 样式），从创建起就是确定态
    let spin: NSProgressIndicator     // 统计阶段的转圈（.spinning 样式），两者互斥显示
    private let prog = Progress(totalUnitCount: 1)
    private var total = 0

    init(title: String) {
        w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 132),
                     styleMask: [.titled], backing: .buffered, defer: false)
        w.title = title
        w.level = .floating
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = true
        label = NSTextField(labelWithString: "正在统计文件…（点“停止”可中断）")
        label.frame = NSRect(x: 18, y: 86, width: 320, height: 20)
        label.lineBreakMode = .byTruncatingMiddle
        label.font = NSFont.systemFont(ofSize: 12)

        // 官方控件一：统计阶段用 .spinning（自身就是不确定态，不存在模式切换问题）
        spin = NSProgressIndicator(frame: NSRect(x: 344, y: 84, width: 20, height: 20))
        spin.style = .spinning
        spin.controlSize = .small
        spin.isIndeterminate = true
        spin.startAnimation(nil)

        // 官方控件二：处理阶段用 .bar，创建时即确定态，量程按总数设置
        bar = NSProgressIndicator(frame: NSRect(x: 18, y: 62, width: 364, height: 14))
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.doubleValue = 0
        bar.isHidden = true

        let btn = NSButton(title: "停止", target: CancelTarget.shared, action: #selector(CancelTarget.stop))
        btn.frame = NSRect(x: 150, y: 16, width: 100, height: 28)
        btn.bezelStyle = .rounded
        w.contentView?.addSubview(label)
        w.contentView?.addSubview(spin)
        w.contentView?.addSubview(bar)
        w.contentView?.addSubview(btn)
        if let s = NSScreen.main {
            let v = s.visibleFrame
            w.setFrameOrigin(NSPoint(x: v.midX - 200, y: v.midY - 66))
        }
    }

    /// 统计阶段（总数还不知道）：转圈 + 实时报已数到多少个
    func counting(_ n: Int) {
        label.stringValue = "正在统计文件… 已数 \(n) 个（点“停止”可中断）"
    }

    /// 统计结束：转圈收起，换成按总数走的确定进度条
    func setTotal(_ t: Int) {
        total = t
        prog.totalUnitCount = Int64(max(t, 1))
        prog.completedUnitCount = 0
        spin.stopAnimation(nil)
        spin.isHidden = true
        bar.maxValue = Double(max(t, 1))
        bar.minValue = 0
        bar.doubleValue = 0
        bar.isHidden = false
        label.stringValue = "共 \(t) 个，处理中…"
        bar.needsDisplay = true
        trace("进度条切确定 total=\(t)")
    }

    func update(_ n: Int, name: String) {
        prog.completedUnitCount = Int64(min(n, Int(prog.totalUnitCount)))
        bar.doubleValue = Double(n)
        bar.needsDisplay = true
        let base = (name as NSString).lastPathComponent
        label.stringValue = total > 0 ? "\(n)/\(total)（\(Int(prog.fractionCompleted * 100))%）　\(base)" : "已处理 \(n) 项：\(base)"
    }
}

// MARK: - 流程控制

final class Controller: NSObject {
    /// 同一时刻只允许一个面板／后台任务，挡住访达重复投递的事件
    static var active: Controller?
    let folders: [String]
    var picked: TagDef?
    var wantCustom = false
    var wantClear = false
    var wantRemove = false
    /// 菜单栏直达清除：不弹面板，固定含子文件夹，走与面板任务同一套护栏/进度/回执
    var directClear = false
    private var window: PickerWindow?
    private var outsideMon: Any?
    private var escMon: Any?
    private var closing = false
    private var t0: CFAbsoluteTime = 0

    /// 外部传入的落点（AppKit 坐标，左上原点换算好之后的顶边）
    var anchorOverride: CGPoint?

    init(folders: [String]) { self.folders = folders }

    func buildForTest() -> NSWindow { makePanel() }

    /// 探针：本进程能否通过 AX 读取访达选中行的屏幕坐标
    func probeAX() {
        trace("探针 AXTrusted=\(AXIsProcessTrusted())")
        let pr = Process(); pr.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        pr.arguments = ["-e", """
tell application "System Events" to tell process "Finder"
  set oc to outline 1 of scroll area 1 of splitter group 1 of window 1
  set rr to item 1 of (value of attribute "AXSelectedRows" of oc)
  return {position of rr, size of rr}
end tell
"""]
        let pipe = Pipe(); pr.standardOutput = pipe; pr.standardError = pipe
        do {
            try pr.run(); pr.waitUntilExit()
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            trace("探针 AX查询=\(String(data: d, encoding: .utf8) ?? "") status=\(pr.terminationStatus)")
        } catch { trace("探针 AX查询异常 \(error)") }
    }

    private func chosen(_ t: TagDef) {
        guard !closing else { return }
        picked = t
        closePanel()
    }

    private func cancelPanel() {
        guard !closing, picked == nil else { return }
        closePanel()
    }

    private func closePanel() {
        if closing { return }
        closing = true
        if let m = outsideMon { NSEvent.removeMonitor(m); outsideMon = nil }
        if let m = escMon { NSEvent.removeMonitor(m); escMon = nil }
        window?.orderOut(nil)
        NSApp.stopModal()
    }

    /// 自绘玻璃面板：与系统菜单同层的圆角玻璃底板 + 圆点行 + 范围开关 + 自定标签
    private func makePanel() -> PickerWindow {
        let defs = TagStore.definitions()
        trace("颜色读取完成 +\(Int((CFAbsoluteTimeGetCurrent()-t0)*1000))ms")
        let custom = TagStore.customTags(defs: defs)
        let cols = max(custom.count, 1)
        let width = max(CGFloat(cols) * 26 + 26, 150)
        let pad: CGFloat = 8
        let sepH: CGFloat = 1

        var rows: [NSView] = []
        var heights: [CGFloat] = []
        rows.append(TagRowView(tags: custom,
                               placeholder: defs == nil ? "自建标签（读不到访达颜色）" : "",
                               width: width) { [weak self] t in self?.chosen(t) })
        heights.append(44)
        rows.append(ScopeView(width: width))
        heights.append(32)
        rows.append(ActionRowView(title: "自定标签…", width: width) { [weak self] in
            self?.wantCustom = true
            self?.closePanel()
        })
        heights.append(26)
        rows.append(ActionRowView(title: "移除指定标签…", icon: "tag.slash", width: width) { [weak self] in
            self?.wantRemove = true
            self?.closePanel()
        })
        heights.append(26)
        rows.append(ActionRowView(title: "清除全部标签", icon: "tag.slash", width: width) { [weak self] in
            self?.wantClear = true
            self?.closePanel()
        })
        heights.append(26)

        let total = pad * 2 + heights.reduce(0, +) + CGFloat(rows.count - 1) * sepH

        // 官方 Liquid Glass（macOS 26+ 的 NSGlassEffectView；macOS 27 起可交互）
        let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: width, height: total))
        glass.style = .regular
        glass.cornerRadius = 14
        glass.effectIsInteractive = true
        let content = ContentView(frame: NSRect(x: 0, y: 0, width: width, height: total))
        glass.contentView = content

        var y = pad
        for (i, v) in rows.enumerated() {
            v.frame = NSRect(x: 0, y: y, width: width, height: heights[i])
            content.addSubview(v)
            y += heights[i]
            if i < rows.count - 1 {
                let sep = NSView(frame: NSRect(x: 14, y: y, width: width - 28, height: sepH))
                sep.wantsLayer = true
                sep.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
                content.addSubview(sep)
                y += sepH
            }
        }

        let p = PickerWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: total),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.becomesKeyOnlyIfNeeded = false
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isReleasedWhenClosed = false
        p.contentView = glass
        trace("面板构建完成 +\(Int((CFAbsoluteTimeGetCurrent()-t0)*1000))ms")
        return p
    }

    /// 与系统右键菜单同规矩：左上角落在落点上；有辅助功能时落点=访达选中行，否则=鼠标指针
    private func place(_ w: NSWindow) {
        let tp = CFAbsoluteTimeGetCurrent()
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != "com.apple.finder",
           let f = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            f.activate(options: [.activateAllWindows])
            usleep(25_000)
            trace("访达不在前面，先提一下 +25ms")
        }
        let m = NSEvent.mouseLocation
        var anchor = m
        var src = "指针"
        if let o = anchorOverride { anchor = o; src = "指定落点" }
        else if let c = cachedAnchor, let ct = cachedAt, Date().timeIntervalSince(ct) < 4 {
            anchor = c; src = "预取行"
            cachedAnchor = nil; cachedAt = nil          // 用过即失效，避免下次错位
        }
        else if let row = finderRowAnchor() { anchor = row; src = "访达选中行" }
        trace("锚点=\(src) (\(Int(anchor.x)),\(Int(anchor.y))) 取点耗时=\(Int((CFAbsoluteTimeGetCurrent()-tp)*1000))ms")
        let scr = NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.x, y: anchor.y - 1)) } ?? NSScreen.main
        let vis = scr?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let ww = w.frame.width, hh = w.frame.height
        var x = anchor.x
        var top = anchor.y
        if x + ww > vis.maxX { x = anchor.x - ww }
        if x < vis.minX { x = vis.minX }
        if top - hh < vis.minY { top = anchor.y + hh }
        if top > vis.maxY { top = vis.maxY }
        if top - hh < vis.minY { top = vis.minY + hh }
        w.setFrame(NSRect(x: x, y: top - hh, width: ww, height: hh), display: true)
    }

    private func present() {
        let panel = makePanel()
        window = panel
        place(panel)
        closing = false
        panel.onResign = { [weak self] in self?.cancelPanel() }
        panel.delegate = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.shownAt = Date()
        panel.makeKeyAndOrderFront(nil)
        panel.makeKey()
        if !panel.isKeyWindow {
            // 偶尔被访达抢焦点，补一次（只补一次，别拖慢）
            usleep(12_000)
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            panel.makeKey()
            trace("补抢焦点 结果=\(panel.isKeyWindow)")
        }
        trace("面板 key=\(panel.isKeyWindow) appActive=\(NSApp.isActive) frame=\(panel.frame) 用时=\(Int((CFAbsoluteTimeGetCurrent()-appStart)*1000))ms")
        TagStore.refreshLater()
        // 兜底：面板没拿到焦点时，点外面也要关；拿到焦点时由失焦负责关，这里不理会
        outsideMon = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self, let p = self.window else { return }
            if p.isKeyWindow { return }
            let pt = e.locationInWindow
            if !p.frame.contains(pt) {
                trace("兜底取消：点外面 \(pt)")
                self.cancelPanel()
            }
        }
        escMon = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.cancelPanel(); return nil }
            return e
        }
        NSApp.runModal(for: panel)
    }

    private func askCustom() -> TagDef? {
        let a = NSAlert()
        a.messageText = "自定标签"
        a.informativeText = "输入标签名称，并选择颜色。"
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: "打标签")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 56))
        let field = NSTextField(frame: NSRect(x: 0, y: 30, width: 240, height: 22))
        field.placeholderString = "标签名称"
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 24), pullsDown: false)
        pop.addItems(withTitles: kColorNames)
        pop.selectItem(at: 0)
        pop.target = self
        box.addSubview(field); box.addSubview(pop)
        a.accessoryView = box
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertSecondButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return TagDef(name: name, color: pop.indexOfSelectedItem)
    }

    /// 从所选文件夹现有标签里挑一个来移除（只删这一种，其余保留）
    private func askRemoveTag() -> String? {
        // 收集标签是扫盘重活：挪到后台 + 模态进度窗（带停止钮），避免主线程在外置卷上卡死
        Engine.cancel = false
        var names: [String] = []
        let pbox = ProgressBox(title: "正在收集标签…")
        pbox.label.stringValue = "正在收集标签…（点“停止”可中断）"
        pbox.w.makeKeyAndOrderFront(nil)
        let deep = UserDefaults.standard.bool(forKey: "scopeDeep")
        DispatchQueue.global(qos: .userInitiated).async {
            names = Engine.collectTagNames(deep: deep, folders: self.folders) { n in
                DispatchQueue.main.async { pbox.label.stringValue = "正在收集标签… 已扫 \(n) 个（点“停止”可中断）" }
            }
            DispatchQueue.main.async {
                pbox.w.close()
                NSApp.stopModal()
            }
        }
        NSApp.runModal(for: pbox.w)
        let stopped = Engine.cancel
        Engine.cancel = false
        if stopped { return nil }
        guard !names.isEmpty else {
            let a = NSAlert()
            a.messageText = "没有可移除的标签"
            a.informativeText = "所选文件夹及其范围内没有找到任何标签。"
            a.runModal()
            return nil
        }
        let a = NSAlert()
        a.messageText = "移除指定标签"
        a.informativeText = "选一个标签，从所选文件夹中移除；其余标签保留。"
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: "移除")
        let pop = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 24), pullsDown: false)
        pop.addItems(withTitles: names)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        box.addSubview(pop)
        a.accessoryView = box
        guard a.runModal() == .alertSecondButtonReturn else { return nil }
        return pop.titleOfSelectedItem
    }

    private func report(tag: TagDef, res: Engine.Result) {
        let colourText = tag.color > 0 ? "颜色：\(colorName(tag.color))" : "未设颜色"
        if res.fail > 0 {
            let a = NSAlert()
            a.messageText = "完成，但有 \(res.fail) 个没成功"
            a.informativeText = "打上 \(res.ok) 个（文件夹也含在内），已存在跳过 \(res.skip) 个。\(Engine.lastHitCap ? "\n⚠️ 已达处理上限 \(Engine.maxPaths)，可能还有未处理项。" : "")\n\(colourText)\n\n失败明细已记在：\n\(kLogPath)"
            a.runModal()
        } else {
            let esc = { (s: String) -> String in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
            let script = "display notification \"打上 \(res.ok) 个（文件夹也含在内），已存在跳过 \(res.skip) 个\" with title \"标签「\(esc(tag.name))」已应用\" subtitle \"\(colourText)\""
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", script]
            try? p.run()
        }
    }

    func run() {
        // 护栏：同一时刻只允许一个任务，挡住菜单栏等入口在任务进行中重复启动
        if Controller.active != nil { trace("已有面板或任务在跑，忽略本次启动"); return }
        Controller.active = self
        t0 = CFAbsoluteTimeGetCurrent()
        trace("启动 argv=\(CommandLine.arguments.dropFirst()) home=\(NSHomeDirectory())")
        UserDefaults.standard.register(defaults: ["scopeDeep": true])
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment
        if let scope = env["BATCHTAG_SCOPE"] { UserDefaults.standard.set(scope == "deep", forKey: "scopeDeep") }
        if let pickName = env["BATCHTAG_PICK"], !pickName.isEmpty {
            // 测试用：不弹菜单，直接按名字选标签
            let all = TagStore.customTags(defs: TagStore.definitions())
            picked = all.first { $0.name == pickName }
        } else if env["BATCHTAG_CLEAR"] == "1" || directClear {
            // 测试用／菜单栏直达：不弹菜单，直接走清除
            wantClear = true
        } else {
            // 访达点「服务」时鼠标键还没松，等按键松开、访达菜单收起后再弹，避免被同一个 mouse-up 关掉
            if NSEvent.pressedMouseButtons != 0 {
                var spin = 0
                while NSEvent.pressedMouseButtons != 0 && spin < 20 { usleep(10_000); spin += 1 }
                usleep(40_000)
            }
            trace("弹面板 at \(NSEvent.mouseLocation)")
            present()
            trace("面板已关闭，选择=\(picked?.name ?? "无") 清除=\(wantClear)")
        }
        let deep = directClear ? true : UserDefaults.standard.bool(forKey: "scopeDeep")
        var choice = picked
        if wantCustom { choice = askCustom() }
        let doClear = wantClear
        let removeName = wantRemove ? askRemoveTag() : nil
        guard doClear || choice != nil || removeName != nil else { Controller.active = nil; return }
        lastEventHadChoice = true
        // 重活一律挪到后台：外置卷（exFAT／SMB）上 getxattr 会长时间阻塞，放主线程会整机卡死
        Engine.cancel = false
        let box = ProgressBox(title: doClear ? "正在清除标签…" : (removeName != nil ? "正在移除标签…" : "正在打标签…"))
        box.w.makeKeyAndOrderFront(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            // 第一步：统计路径数（同一套跳过规则），这一步最慢的是目录遍历，进度条此时转圈
            let total = Engine.count(deep: deep, folders: self.folders) { n in
                DispatchQueue.main.async { box.counting(n) }
            }
            trace("统计完成 total=\(total) 取消=\(Engine.cancel)")
            DispatchQueue.main.async { box.setTotal(total) }
            let prog: (Int, String) -> Void = { n, p in
                DispatchQueue.main.async { box.update(n, name: p) }
            }
            let tag: TagDef? = doClear ? nil : choice
            let res: Engine.Result
            if let n = removeName {
                res = Engine.removeTag(name: n, deep: deep, folders: self.folders, progress: prog)
            } else if let t = tag {
                res = Engine.apply(tag: t.name, color: t.color, deep: deep, folders: self.folders, progress: prog)
            } else {
                res = Engine.clear(deep: deep, folders: self.folders, progress: prog)
            }
            DispatchQueue.main.async {
                box.w.close()
                Controller.active = nil
                let stopped = Engine.cancel
                Engine.cancel = false   // 任务结束即复位：残留 true 会静默短路下一次「移除指定标签」与菜单栏清除
                if stopped {
                    let a = NSAlert()
                    a.messageText = "已停止"
                    a.informativeText = "处理到一半被停止：已改 \(res.ok) 个、跳过 \(res.skip) 个、失败 \(res.fail) 个。\(Engine.lastHitCap ? "\n⚠️ 已达处理上限 \(Engine.maxPaths)，可能还有未处理项。" : "")"
                    a.runModal()
                    return
                }
                self.finish(doClear: doClear, tag: tag, removeName: removeName, res: res)
            }
        }
    }

    private func finish(doClear: Bool, tag: TagDef?, removeName: String?, res: Engine.Result) {
        if doClear {
            trace("清除完成 ok=\(res.ok) skip=\(res.skip) fail=\(res.fail)")
            if res.fail > 0 {
                let a = NSAlert()
                a.messageText = "清除完成，但有 \(res.fail) 个没成功"
                a.informativeText = "清掉 \(res.ok) 个，本来没有标签 \(res.skip) 个。\(Engine.lastHitCap ? "\n⚠️ 已达处理上限 \(Engine.maxPaths)，可能还有未处理项。" : "")\n失败明细已记在：\n\(kLogPath)"
                a.runModal()
            } else {
                let script = "display notification \"清掉 \(res.ok) 个，本来没有标签 \(res.skip) 个\" with title \"标签已清除\""
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", script]
                try? p.run()
            }
            return
        }
        if let n = removeName {
            trace("移除完成 tag=\(n) ok=\(res.ok) skip=\(res.skip) fail=\(res.fail)")
            if res.fail > 0 {
                let a = NSAlert()
                a.messageText = "移除完成，但有 \(res.fail) 个没成功"
                a.informativeText = "标签「\(n)」已移除 \(res.ok) 个，本来没有 \(res.skip) 个。\n失败明细已记在：\n\(kLogPath)"
                a.runModal()
            } else {
                let esc = { (s: String) -> String in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
                let script = "display notification \"移除 \(res.ok) 个，本来没有 \(res.skip) 个\" with title \"标签「\(esc(n))」已移除\""
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", script]
                try? p.run()
            }
            return
        }
        if let tag = tag { report(tag: tag, res: res) }
    }
}

// MARK: - 常驻通道（Unix socket：服务脚本发请求，App 复用同一个进程出面板）

let kSockPath: String = NSHomeDirectory() + "/Library/Application Support/批量打标签/panel.sock"
var serverSource: DispatchSourceRead? = nil
var lastActivity = Date()
let appStart = CFAbsoluteTimeGetCurrent()
var anchorHintPath: String? = nil
var cachedAnchor: CGPoint? = nil
var cachedAt: Date? = nil
var prefetching = false

func unixAddr(_ path: String) -> sockaddr_un {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &a.sun_path) { raw in
        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
        for i in 0..<min(bytes.count, 103) { base[i] = bytes[i] }
        base[min(bytes.count, 103)] = 0
    }
    return a
}

// 访达／系统会重复投递同一个服务事件（尤其 App 刚启动、菜单刚收起时）。这里做两档去重：
// ① 已有面板或后台任务在跑 → 直接忽略；② 同一批路径 2.5 秒内再来一次 → 忽略。
var lastEventSig = ""
var lastEventAt = Date.distantPast
var lastEventHadChoice = false
func shouldIgnoreEvent(_ sig: String) -> (Bool, String) {
    if Controller.active != nil { return (true, "已有面板或任务在跑") }
    let now = Date()
    // 实测访达会隔 3 秒左右补投一次同一事件；只在上一次「没被用户选中」时才判重复，
    // 用户真选了标签之后再点同一个文件夹，不会被这条规则挡住。
    if sig == lastEventSig, !lastEventHadChoice, now.timeIntervalSince(lastEventAt) < 5.0 {
        return (true, "同批路径 5 秒内重复投递")
    }
    lastEventSig = sig
    lastEventAt = now
    lastEventHadChoice = false
    return (false, "")
}

func sendToServer(_ paths: [String]) -> Bool {
    guard kSockPath.utf8.count <= 103 else { trace("socket 路径超 103 字节，无法连接：\(kSockPath)"); return false }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return false }
    defer { close(fd) }
    var addr = unixAddr(kSockPath)
    let r = withUnsafePointer(to: &addr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if r != 0 { return false }
    // 审查修复(P3 2026-11-29)：服务端读完大报文即 close，客户端继续写会吃 SIGPIPE 直接杀进程
    var nosig: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
    // 循环写完整报文：单次 write 在大报文（路径多/长）时可能只写一部分
    let bytes = Array((paths.joined(separator: "\n") + "\n").utf8)
    var sent = 0
    while sent < bytes.count {
        let n = bytes[sent...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
        if n <= 0 { return false }
        sent += n
    }
    return true
}

func startServer(_ handler: @escaping ([String]) -> Void) {
    guard kSockPath.utf8.count <= 103 else { trace("常驻监听失败：socket 路径超 103 字节 \(kSockPath)"); return }
    unlink(kSockPath)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return }
    var addr = unixAddr(kSockPath)
    let r = withUnsafePointer(to: &addr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if r != 0 { close(fd); trace("常驻监听失败 errno=\(errno)"); return }
    listen(fd, 8)
    let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    src.setEventHandler {
        let c = accept(fd, nil, nil)
        if c < 0 { return }
        // 审查修复(P0 2026-11-29)：读报文挪后台队列＋收包 2 秒超时＋SO_NOSIGPIPE，
        // 客户端不发数据/慢滴漏/提前断开都不再冻死主线程
        var nosig: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        DispatchQueue.global(qos: .utility).async {
            // 循环读到对端关闭：单次 read 在大报文时会截断；1MB 上限防异常客户端撑爆内存
            var data = Data()
            var buf = [UInt8](repeating: 0, count: 8192)
            while data.count <= 1_048_576 {
                let n = read(c, &buf, buf.count)
                if n <= 0 { break }
                data.append(contentsOf: buf[0..<n])
            }
            close(c)
            if data.isEmpty { return }
            let paths = String(decoding: data, as: UTF8.self)
                .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            DispatchQueue.main.async {
                // 与 pasteboard/CLI 入口同口径：只收真实存在的目录
                let dirs = paths.filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
                if !dirs.isEmpty {
                    trace("收到常驻请求 路径=\(dirs.count) 个（原始 \(paths.count) 条）")
                    let sig = dirs.sorted().joined(separator: "|")
                    let (skip, why) = shouldIgnoreEvent(sig)
                    if skip { trace("重复请求，已忽略：\(why)"); return }
                    handler(dirs)
                }
            }
        }
    }
    src.resume()
    serverSource = src
    trace("常驻服务就绪")
}

// MARK: - 入口

var args = Array(CommandLine.arguments.dropFirst())
// 测试专用：--cancel-ms N 起后台定时器，N 毫秒后置 Engine.cancel=true，
// 复用 GUI 的同一取消通道，便于命令行实测判据4「中途停止」。缺省不启用，行为不变。
var cancelAfterMs: Int? = nil
if let ci = args.firstIndex(of: "--cancel-ms"), ci + 1 < args.count {
    cancelAfterMs = Int(args[ci + 1])
    args.remove(at: ci + 1)
    args.remove(at: ci)
}
if let ms = cancelAfterMs, ms >= 0 {
    Engine.cancel = false
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(ms)) {
        Engine.cancel = true
    }
}
if args.first == "--send" {
    // 服务脚本用：把路径发给已经在跑的常驻进程，成功就退出
    let paths = Array(args.dropFirst()).filter { !$0.hasPrefix("--") }
    exit(paths.isEmpty ? 2 : (sendToServer(paths) ? 0 : 3))
}
if args.first == "--ask-ax" {
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    let ok = AXIsProcessTrustedWithOptions(opts)
    print(ok ? "AX 已授权" : "AX 未授权（已弹出系统授权提示）")
    exit(ok ? 0 : 1)
}
if args.first == "--ax-status" {
    print(AXIsProcessTrusted() ? "AX 已授权" : "AX 未授权")
    exit(0)
}
if args.first == "--probe" {
    Controller(folders: [NSHomeDirectory()]).probeAX()
    exit(0)
}
if args.first == "--list" {
    let defs = TagStore.definitions()
    print("访达定义表: \(defs == nil ? "读不到" : "已读到")")
    for t in TagStore.customTags(defs: defs) { print("自建  \(t.name)\t颜色号 \(t.color)（\(colorName(t.color))）") }
    for t in TagStore.system { print("系统  \(t.name)\t颜色号 \(t.color)（\(colorName(t.color))）") }
    exit(0)
}
if args.first == "--count", args.count >= 3 {
    let deep = args[1] == "deep"
    let t = Engine.count(deep: deep, folders: Array(args.dropFirst(2)))
    print("COUNT \(t)\(Engine.cancel ? " 已停止" : "")")
    exit(Engine.cancel ? 2 : 0)
}
if args.first == "--apply", args.count >= 5 {
    let tag = args[1]
    let color = Int(args[2]) ?? 0
    let deep = args[3] == "deep"
    let res = Engine.apply(tag: tag, color: color, deep: deep, folders: Array(args.dropFirst(4)))
    print("OK \(res.ok) SKIP \(res.skip) FAIL \(res.fail)\(Engine.cancel ? " 已停止" : "")")
    exit(Engine.cancel ? 2 : (res.fail > 0 ? 1 : 0))
}
if args.first == "--clear", args.count >= 3 {
    let deep = args[1] == "deep"
    let res = Engine.clear(deep: deep, folders: Array(args.dropFirst(2)))
    print("CLEAR ok \(res.ok) SKIP \(res.skip) FAIL \(res.fail)\(Engine.cancel ? " 已停止" : "")")
    exit(Engine.cancel ? 2 : (res.fail > 0 ? 1 : 0))
}
if args.first == "--remove", args.count >= 4 {
    let name = args[1]
    let deep = args[2] == "deep"
    let res = Engine.removeTag(name: name, deep: deep, folders: Array(args.dropFirst(3)))
    print("REMOVE ok \(res.ok) SKIP \(res.skip) FAIL \(res.fail)\(Engine.cancel ? " 已停止" : "")")
    exit(Engine.cancel ? 2 : (res.fail > 0 ? 1 : 0))
}
if args.first == "--dry" {
    // 自检用：只构造面板不弹出
    UserDefaults.standard.register(defaults: ["scopeDeep": true])
    let c = Controller(folders: [NSHomeDirectory()])
    let w = c.buildForTest()
    print("PANEL \(Int(w.frame.width))x\(Int(w.frame.height))")
    exit(0)
}
var anchorArg: CGPoint? = nil
if let i = args.firstIndex(of: "--anchor"), i + 1 < args.count {
    let parts = args[i + 1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    if parts.count == 2 {
        let screenH = NSScreen.screens.first?.frame.maxY ?? 0
        anchorArg = CGPoint(x: parts[0], y: screenH - parts[1])
    }
}
let folders = args.enumerated().filter { idx, a in
    if a == "--anchor" { return false }
    if idx > 0 && args[idx - 1] == "--anchor" { return false }
    var d: ObjCBool = false
    return FileManager.default.fileExists(atPath: a, isDirectory: &d) && d.boolValue
}.map { $0.element }
let launchedForService = folders.isEmpty
// 已有常驻进程？交给它，本进程立刻退出
if !folders.isEmpty, sendToServer(folders) { exit(0) }

final class ServiceHandler: NSObject, NSApplicationDelegate {
    // 名字必须与 Info.plist 里 NSMessage=batchTag 对应
    @objc func batchTag(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        var dirs: [String] = []
        for u in urls {
            var d: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &d), d.boolValue { dirs.append(u.path) }
        }
        trace("服务事件到达 目录=\(dirs.count) 个 用时=\(Int((CFAbsoluteTimeGetCurrent()-appStart)*1000))ms")
        guard !dirs.isEmpty else { error?.pointee = "没有可用的文件夹" as NSString; return }
        let sig = dirs.sorted().joined(separator: "|")
        let (skip, why) = shouldIgnoreEvent(sig)
        if skip { trace("重复事件，已忽略：\(why) sig=\(sig)"); return }
        lastActivity = Date()
        anchorHintPath = dirs.first
        DispatchQueue.main.async { Controller(folders: dirs).run() }
    }
}


/// 菜单栏下方浮层提示：不依赖通知权限，自带 App 图标
final class ToastWindow {
    private static var panel: NSPanel?

    static func show(title: String, body: String) {
        dismiss()
        let w: CGFloat = 330, h: CGFloat = 78
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // 玻璃提示（规格批准 2026-11-29）：官方 NSGlassEffectView（与选择框同件），天气组件同款圆角 26
        let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        glass.style = .regular
        glass.cornerRadius = 26
        let content = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        glass.contentView = content

        let icon = NSImageView(frame: NSRect(x: 14, y: (h - 34) / 2, width: 34, height: 34))
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        content.addSubview(icon)

        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13, weight: .semibold)
        t.lineBreakMode = .byTruncatingTail
        t.frame = NSRect(x: 58, y: h - 42, width: w - 72, height: 18)
        content.addSubview(t)

        let b = NSTextField(labelWithString: body)
        b.font = .systemFont(ofSize: 11)
        b.textColor = .secondaryLabelColor
        b.lineBreakMode = .byTruncatingTail
        b.frame = NSRect(x: 58, y: h - 62, width: w - 72, height: 16)
        content.addSubview(b)

        p.contentView = glass

        if let btn = MenuBarEntry.shared.item?.button, let win = btn.window {
            let r = win.convertToScreen(btn.convert(btn.bounds, to: nil))
            p.setFrameOrigin(NSPoint(x: r.midX - w / 2, y: r.minY - h - 6))
        } else if let sc = NSScreen.main {
            p.setFrameOrigin(NSPoint(x: sc.frame.midX - w / 2, y: sc.frame.maxY - h - 40))
        }
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 1
        }
        panel = p
        trace("toast已显示 frame=\(p.frame) glass圆角26")
        // 审查修复(P3 2026-11-29)：连弹两次时旧定时器不得提前关掉新 toast
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { if panel === p { dismiss() } }
    }

    static func dismiss() {
        guard let p = panel else { return }
        panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }
}

final class MenuBarEntry: NSObject {
    var item: NSStatusItem?
    static let shared = MenuBarEntry()

    /// 逐档加载 @1x/@2x/@3x，交给系统按当前屏幕挑选，18pt 下不发虚
    static func loadMenuBarTag() -> NSImage? {
        let img = NSImage(size: NSSize(width: 18, height: 18))
        var loaded = false
        for name in ["MenuBarTag", "MenuBarTag@2x", "MenuBarTag@3x"] {
            guard let u = Bundle.main.url(forResource: name, withExtension: "png"),
                  let d = try? Data(contentsOf: u),
                  let rep = NSBitmapImageRep(data: d) else { continue }
            rep.size = NSSize(width: 18, height: 18)
            img.addRepresentation(rep)
            loaded = true
        }
        return loaded ? img : nil
    }

    func install() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = it.button {
            var img: NSImage? = nil
            // 菜单栏图标：单独一枚标签（与 App 图标同形同色），多倍图逐档加载，避免缩放糊
            if let custom = MenuBarEntry.loadMenuBarTag() {
                img = custom
                img?.isTemplate = false      // 保留亮蓝，不跟随系统单色化
            } else {
                let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
                img = NSImage(systemSymbolName: "tag.fill", accessibilityDescription: "批量打标签")?
                    .withSymbolConfiguration(cfg)
                img?.isTemplate = true
            }
            img?.size = NSSize(width: 18, height: 18)
            b.image = img
            b.target = self
            b.action = #selector(onClick(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // 同时挂一份菜单：万一动作没触发，点一下也必定弹出菜单，不会「点了没反应」
            let m = NSMenu()
            m.addItem(withTitle: "给当前选中打标签…", action: #selector(tagCurrentSelection), keyEquivalent: "")
            m.addItem(withTitle: "清除当前选中全部标签", action: #selector(clearCurrentSelection), keyEquivalent: "")
            m.addItem(.separator())
            m.addItem(withTitle: "退出常驻", action: #selector(quitApp), keyEquivalent: "")
            for i in m.items where i.action != nil { i.target = self }
            self.menu = m
        }
        item = it
        if ProcessInfo.processInfo.environment["BATCHTAG_SELFTEST"] == "1" {
            // 2026-11-29：自检延迟 1s→3s，留出外部连拍捕获 toast 的窗口
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { Self.notifyNoSelection() }
        }
        trace("菜单栏图标已挂上")
    }

    var menu: NSMenu?

    @objc private func onClick(_ sender: NSStatusBarButton) {
        trace("菜单栏被点击 type=\(NSApp.currentEvent?.type.rawValue ?? 0)")
        if NSApp.currentEvent?.type == .rightMouseUp {
            if let m = menu { item?.menu = m; item?.button?.performClick(nil); item?.menu = nil }
            return
        }
        tagCurrentSelection()
    }

    private func showMenu(_ sender: NSStatusBarButton) {
        let m = NSMenu()
        m.addItem(withTitle: "给当前选中打标签…", action: #selector(tagCurrentSelection), keyEquivalent: "")
        m.addItem(withTitle: "清除当前选中全部标签", action: #selector(clearCurrentSelection), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "退出常驻", action: #selector(quitApp), keyEquivalent: "q")
        for i in m.items where i.action != nil { i.target = self }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    /// 无选中时用玻璃 toast 给出明确提示，而不是只响一声
    private static func notifyNoSelection() {
        trace("无选中提示触发")
        ToastWindow.show(title: "尚未选择文件夹",
                         body: "请先在访达里选中文件夹，再点菜单栏图标")
        NSSound.beep()
    }

    @objc func tagCurrentSelection() {
        let paths = MenuBarEntry.finderSelection()
        guard !paths.isEmpty else { Self.notifyNoSelection(); return }
        guard Controller.active == nil else { NSSound.beep(); return }
        lastActivity = Date()
        anchorHintPath = paths.first
        Controller(folders: paths).run()
    }

    @objc func clearCurrentSelection() {
        let paths = MenuBarEntry.finderSelection()
        guard !paths.isEmpty else { Self.notifyNoSelection(); return }
        guard Controller.active == nil else { NSSound.beep(); return }
        lastActivity = Date()
        // 走与面板任务同一套流程：护栏、进度窗、停止钮、完成回执、cancel 复位一样不少
        let c = Controller(folders: paths)
        c.directClear = true
        c.run()
    }

    @objc func quitApp() {
        trace("菜单栏退出常驻")
        unlink(kSockPath)
        exit(0)
    }

    static func finderSelection() -> [String] {
        // 首选：纯 AX 读「窗口当前目录 + 选中行名字」，不需要自动化授权
        if AXIsProcessTrusted(),
           let fapp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            let axApp = AXUIElementCreateApplication(fapp.processIdentifier)
            if let wins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement] {
                for win in wins {
                    guard let doc = axValue(win, "AXDocument") as? String, let u = URL(string: doc) else { continue }
                    guard let (outline, _) = axFirstWideSelection(win) else { continue }
                    guard let rows = axValue(outline, kAXSelectedRowsAttribute) as? [AXUIElement], !rows.isEmpty else { continue }
                    var out: [String] = []
                    for r in rows {
                        guard let n = axRowName(r) else { continue }
                        let p = (u.path as NSString).appendingPathComponent(n)
                        var d: ObjCBool = false
                        if FileManager.default.fileExists(atPath: p, isDirectory: &d), d.boolValue { out.append(p) }
                    }
                    if !out.isEmpty { trace("菜单栏选中 路径=\(out.count) 个（AX）"); return out }
                }
            }
        }
        let src = """
        with timeout of 2 seconds
        tell application "Finder"
            set out to ""
            repeat with f in (selection as alias list)
                set out to out & (POSIX path of f) & linefeed
            end repeat
            return out
        end tell
        end timeout
        """
        let pr = Process()
        pr.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        pr.arguments = ["-e", src]
        let pipe = Pipe(); pr.standardOutput = pipe; pr.standardError = FileHandle.nullDevice
        try? pr.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); pr.waitUntilExit()
        let res = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
        trace("菜单栏选中 路径=\(res.count) 个（AppleScript）")
        return res
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// 单实例：socket 还在监听说明已有常驻，直接退出。
// 必须放在挂菜单栏/注册服务之前：否则重复启动会瞬间双图标、服务端口被短命进程抢注
func residentAlive() -> Bool {
    guard kSockPath.utf8.count <= 103 else { return false }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if fd < 0 { return false }
    defer { close(fd) }
    var addr = unixAddr(kSockPath)
    let ok = withUnsafePointer(to: &addr) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    return ok == 0
}
if residentAlive() { trace("已有常驻实例，本进程退出"); exit(0) }
MenuBarEntry.shared.install()
let serviceHandler = ServiceHandler()
app.delegate = serviceHandler
// 首次跑起来时弹一次「辅助功能」引导，用户点一下就能重新勾选
_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
// 打开服务端口（Info.plist 的 NSPortName=BatchTagMenu），系统才能把服务事件送进来
do {
    typealias RegFn = @convention(c) (AnyObject, NSString) -> Void
    if let h = dlopen("/System/Library/Frameworks/AppKit.framework/AppKit", RTLD_NOW),
       let sym = dlsym(h, "NSRegisterServicesProvider") {
        unsafeBitCast(sym, to: RegFn.self)(serviceHandler, "BatchTagMenu" as NSString)
        trace("服务端口已注册")
    } else {
        trace("服务端口注册失败 找不到 NSRegisterServicesProvider")
    }
}
lastActivity = Date()
startServer { paths in
    lastActivity = Date()
    anchorHintPath = paths.first
    Controller(folders: paths).run()
}
// 365 天无请求才自退：菜单栏入口依赖常驻进程，idle 自退会让图标消失，故实际保持常驻；
// 如需「15 分钟无请求回收内存」把阈值改为 900（run.sh 会在下次调用时自动冷启动）
let watchdog = DispatchSource.makeTimerSource(queue: .main)
watchdog.schedule(deadline: .now() + 30, repeating: 30)
watchdog.setEventHandler {
    if Date().timeIntervalSince(lastActivity) > 31536000 {
        trace("常驻退出")
        unlink(kSockPath)
        exit(0)
    }
}
watchdog.resume()

if !launchedForService {
    anchorHintPath = folders.first
    let controller = Controller(folders: folders)
    controller.anchorOverride = anchorArg
    controller.run()
}
NSApp.run()
