# 批量打标签 — macOS 访达批量标签工具

批量打标签是一个 macOS 菜单栏工具，用于对访达中选中的多个文件一次性添加或移除 Finder 标签（Finder Tags）。项目由 zot 开发，使用 Swift 编写，源码与 .app 一并发布。

## 当前版本

- 版本 **2.3**（CFBundleVersion 23），2026-11-29
- v2.3 三件事：无选中提示玻璃化（NSGlassEffectView 圆角 26）／文件夹层换底（Tahoe IconServices 渲染稿，弃遗留 icns）／代码审查修复 7 项
- `src/BatchTagMenu.swift` 约 1600 行；仓库内 `.app` 与本机安装版同源，arm64 ad-hoc 签名

### 2.3 改动明细

**无选中提示玻璃化**：ToastWindow 底材 NSVisualEffectView(.popover)+圆角12 → **NSGlassEffectView(.regular)+圆角 26**（与选择框同官方件、macOS 26+ Liquid Glass）。留痕探针：`无选中提示触发`/`toast已显示 frame=…`（~/Library/Logs/批量打标签.log）；SELFTEST 自检延迟 3s（BATCHTAG_SELFTEST=1 时触发一次）。

**文件夹层换底**：源图从 CoreTypes GenericFolderIcon.icns（遗留平面稿，含纸堆层线）换为 **IconServices 现场渲染的现代 Tahoe 形状**（NSWorkspace.icon(forFile:) 1024 直渲，AppKit 烘焙投影清理：核心膨胀 2px 外归零、保留贴边 AA）。旧稿留档 `src/sys_folder_original_1024.png`，新稿 `src/sys_folder_tahoe_1024.png`。Tahoe 底竖纹指标 0.0。

**标签白纸条试验（已移除）**：曾按 Finder 实拍烘入白纸条（前兜上沿探出），收口时移除——最终稿为无纸 Tahoe 形状；实现保留在 git 历史。

**代码审查修复（12 项发现修 7 项）**：P0 socket 收包阻塞主线程（后台队列+2s 收包超时+SO_NOSIGPIPE）；P1 osascript 包 2 秒超时×2；P1 枚举触顶 120,000 明示；P3 toast 定时器误关/缓存原子写/SIGPIPE/脚本死参。

**已知未修（随下版）**：双启动 TOCTOU、透明像素预乘、osascript 主线程等待重构、授权被拒独立提示、主线程 usleep 重构。

**验证**：尺寸阶梯 16–1024 × 三外观；颜色 Counter 实测（浅 0x0A84FF/深 0x5EC8FF/mono 123,124,128/白纸条试验另计）；竖纹 0.267→0.0（Tahoe 底）；ad-hoc 验签 OK；本机 27.2 常驻实测含真实菜单栏点击触发 toast。

## What it does

- 从 macOS 菜单栏调用，对当前访达选中的文件批量打标签
- 支持 8 种 Finder 标签颜色（无、灰、绿、紫、蓝、黄、红、橙）
- 保留或覆盖已有标签，由配置文件决定
- 原生玻璃质感菜单，Swift 原生实现
- 运行留痕写入 `~/Library/Logs/批量打标签.log`，便于排错

## Requirements

- macOS（Apple Silicon arm64，当前 .app 为 arm64 adhoc 签名）
- 辅助功能权限（菜单栏与访达交互）
- 文件访问权限（读写目标文件的 Finder 标签元数据）

## Install / Build

1. 从 `software/BatchTagMenu-source.zip` 下载源码与 .app
2. 直接用编译好的 `BatchTagMenu.app`，或从源码编译：

```bash
xcrun swiftc -O -o BatchTagMenu BatchTagMenu.swift
```

3. 首次运行需在「系统设置 → 隐私与安全性」授予辅助功能与文件访问权限

## Runtime paths

程序使用以下本机路径（首次运行自动创建）：

- 配置：`~/Library/Application Support/批量打标签/tag-colors.json`
- 面板 socket：`~/Library/Application Support/批量打标签/panel.sock`
- 日志：`~/Library/Logs/批量打标签.log`

## Tech stack

Swift 5 / AppKit / SQLite3 / ApplicationServices / AppleScript（辅助 UI 脚本）

## Repository contents

- `BatchTagMenu.app/` — 与本机安装版同源的 `.app`：Bundle ID `com.zot.batchtag.helper`，arm64 ad-hoc 签名，已去除本机备份文件
- `src/BatchTagMenu.swift` — 主程序：原生玻璃菜单 + 打标签引擎
- `software/BatchTagMenu-source.zip` — 软件本体：Swift 源码、Python 辅助脚本、AppleScript、精简 `.app`、`VERSION-2.1.txt`
- `src/AppIcon.icon/` — 最新 macOS 27 文件夹造型图标的 Icon Composer 源文件
- `build/Assets.car`、`build/AppIcon.icns` — 最新图标编译产物
- `preview/icon-1024.png` — 最新图标 1024×1024 预览
- `assets/批量打标签_V1.0_macOS-1024@1x.png` — 旧版 V1.0 图标预览

## macOS 27 icon source (v7)

- 文件夹：系统 `GenericFolderIcon` 轮廓，前后片合并为单层，避免 Liquid Glass 在接缝产生白线
- 标签：单一 slate-blue 价格标签，宽约为文件夹宽的 `0.4219`，中心 `(0.4958, 0.5959)`，长轴约 `135°`
- 配色：iPhone 深色「文件」图标的深蓝；浅色外观沿用同一深蓝
- 管线：Icon Composer `.icon` → `actool` → `Assets.car` + `AppIcon.icns`

```bash
cd src
mkdir -p carout
xcrun actool AppIcon.icon --compile carout --app-icon AppIcon \
  --platform macosx --target-device mac --minimum-deployment-target 27.0 \
  --output-partial-info-plist carout/partial.plist
```

`src/build_macos_icon_layers_v7.py` 保留为原始生成脚本，其中路径对应制作机；跨机器重建请使用上面的 `actool` 命令。

## Author

zot（GitHub: zot2233）

## License

MIT — 见根目录 `LICENSE`。
