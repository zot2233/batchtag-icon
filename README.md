# 批量打标签 — macOS 访达批量标签工具

批量打标签是一个 macOS 菜单栏工具，用于对访达中选中的多个文件一次性添加或移除 Finder 标签（Finder Tags）。项目由 zot 开发，使用 Swift 编写，源码与 .app 一并发布。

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

- `BatchTagMenu.app/` — 另一会话上传的 `.app`；Swift、可执行文件和 Assets.car 与本机当前版本一致，但 Info.plist 的 bundle id 不同（`com.batchtag.helper` vs `com.zot.batchtag.helper`）
- `src/BatchTagMenu.swift` — 主程序：原生玻璃菜单 + 打标签引擎
- `software/BatchTagMenu-source.zip` — 软件本体：Swift 源码、Python 辅助脚本、AppleScript、精简 `.app`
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

`src/build_macos_icon_layers_v7.py` 保留为原始生成脚本，其中路径对应制作机；跨机器重建请使用上面的 `actool` 命令。仓库内 `.app` 的 Swift、可执行文件和 Assets.car 与本机当前安装版一致，但 Info.plist 的 bundle id 不同；v7 图标资源单独提供，供下一次重新打包使用。

## Author

zot（GitHub: zot2233）

## License

MIT — 见根目录 `LICENSE`。
