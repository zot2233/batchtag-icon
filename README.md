# 批量打标签（BatchTagMenu）

macOS 访达（Finder）批量文件标签工具。在 Finder 中选中多个文件，右键服务菜单一键打上颜色标签，无需打开额外窗口。原生 Swift 实现，菜单栏常驻，零依赖。

## 核心功能

- 在 Finder 右键菜单中批量给选中文件添加/修改 Finder 颜色标签（7 色 + 无颜色）
- 支持快速套用自定义标签组合，颜色定义与 Finder 系统标签同步
- Swift 原生菜单栏应用（LSUIElement），常驻后台，响应快
- 通过 macOS Services（NSServices）集成到 Finder 上下文菜单
- 自动缓存 Finder 标签颜色定义，离线可用

## 适用场景

需要按项目、状态、优先级对大量文件做颜色分类的 macOS 用户：文档归档、合同管理、素材整理、工程资料分类。

## 技术栈

- Swift 5 + AppKit + ApplicationServices + SQLite3
- AppleScript / Automator Workflow（Finder 服务注册）
- Python 3（标签颜色辅助脚本）
- 最低系统：macOS 13.0
- 版本：2.1 (build 21)

## 项目结构

- `src/BatchTagMenu.swift` — 主程序：菜单栏 App + Finder 服务 + 标签引擎
- `src/BatchTagMenu` — 编译后的可执行文件
- `src/tagcolor.py` / `src/dirtag.py` — 标签颜色读写辅助脚本
- `src/ui.applescript` / `src/ui.scpt` / `src/anchor.scpt` — Finder 交互脚本
- `src/run.sh` — 服务入口（常驻进程优先，冷启动兜底）
- `src/workflow-Info.plist` / `src/workflow-document.wflow` — Automator 服务定义
- `src/tag-colors.json` / `src/tag_colors.json` — 标签颜色缓存示例
- `BatchTagMenu.app/` — 可直接安装的 macOS 应用包
- `assets/` — V1.0 应用图标（1024×1024，Apple Icon Composer 官方导出）

## 安装与使用

1. 下载 `BatchTagMenu.app` 到「应用程序」目录
2. 首次运行：系统设置 → 隐私与安全性 → 辅助功能，授权该应用
3. 在 Finder 中选中文件 → 右键 → 快速操作 → 「批量打标签」
4. 颜色标签即时写入，Finder 中可见

## 编译

```bash
xcrun swiftc -O -o BatchTagMenu src/BatchTagMenu.swift
```

## 图标

应用图标由 Apple Icon Composer 官方导出：macOS 系统原生文件夹 + SF Symbols tag.fill 标签，Liquid Glass Generation 27，1024×1024 PNG。详见 `assets/`。

## 作者与许可

仓库所有者：zot2233（GitHub）。本项目为个人工具，供自由使用与修改。
