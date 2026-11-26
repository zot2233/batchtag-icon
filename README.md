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

- `assets/批量打标签_V1.0_macOS-1024@1x.png` — V1.0 应用图标，1024×1024，由 Apple Icon Composer 官方导出
- `software/BatchTagMenu-source.zip` — 软件本体：Swift 源码、Python 辅助脚本、AppleScript、精简 .app
- `BatchTagMenu.swift` — 主程序：原生玻璃菜单 + 打标签引擎

## Icon specs (V1.0)

- 文件夹：macOS 系统原件 `GenericFolderIcon.icns`（空文件夹）
- 标签：SF Symbols `tag.fill`，系统蓝，位置与比例按参考图对齐
- 平台：iOS/macOS（Shared）+ watchOS，Display P3 if untagged
- 效果：Liquid Glass Generation 27，官方 squircle
- 验收：左右留白 131/131 px；文件夹与标签交界无白线；底部无横线

## Author

zot（GitHub: zot2233）

## License

MIT — 见根目录 `LICENSE`。
