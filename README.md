# SugarBalloon

SugarBalloon 是一款 macOS 菜单栏工具，用于监控系统资源和管理后台应用的内存占用。你可以查看 CPU 使用率、内存压力、磁盘和网络速率，也可以按名称、PID 或用户查找进程。清理面板支持手动退出选中的后台应用，或在内存压力持续升高时按规则退出获准的应用。可选的 Chrome 扩展还能卸载选中的后台标签页，再次切回时会重新加载。

SugarBalloon is a macOS menu bar app for monitoring system resources and managing memory used by background apps. View CPU usage, memory pressure, disk and network throughput, or find a process by name, PID, or user. You can quit selected background apps manually or set rules to quit approved apps when memory pressure stays high. An optional Chrome extension lets you unload selected background tabs and reload them when you return.

## 开发 / Development

需要 macOS 14 或更高版本，以及包含 Swift 6.0 或更高版本的 Xcode 或 Xcode Command Line Tools。在项目根目录运行以下命令。

Use macOS 14 or later with Xcode or Xcode Command Line Tools providing Swift 6.0 or later. Run the commands from the repository root.

```sh
# 构建并启动菜单栏应用 / Build and launch the menu bar app
./script/build_and_run.sh

# 运行测试 / Run tests
swift test
```

## 构建 / Build

以下命令将 Release 版应用打包到 `dist/SugarBalloon.app`。如需同时支持 Apple Silicon 和 Intel，可在命令前加上 `SUGARBALLOON_UNIVERSAL=1`。

This command packages the release build as `dist/SugarBalloon.app`. For a universal build that supports both Apple Silicon and Intel, prefix the command with `SUGARBALLOON_UNIVERSAL=1`.

```sh
SUGARBALLOON_BUILD_CONFIGURATION=release ./script/build_and_run.sh --build-only
```
