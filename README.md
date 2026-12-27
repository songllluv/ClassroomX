# ClassroomX

面向学校机房与教室场景的 Windows 桌面工具，集中管理桌面窗口、防窥保护、广播窗口、运行进程，并可通过 Sandboxie-Plus 启动隔离进程。

ClassroomX 使用 Flutter 构建界面，并通过 Windows 原生 C++ 模块实现窗口、进程及系统集成能力。当前目标平台为 **Windows x64**。

## 功能

- **概览**：查看窗口保护、广播处理、进程管理及 Sandboxie-Plus 的状态。
- **窗口管理**：搜索和查看窗口标题、进程 PID、窗口句柄、位置与尺寸；调整窗口透明度并可恢复原状。
- **防窥保护**：为指定程序配置窗口捕获保护规则，并以蓝色边框标识受保护窗口。部分操作需要管理员权限。
- **广播管理**：按进程名单对顶层窗口进行窗口化处理，可配置窗口尺寸、置顶及指定窗口的显示状态。该功能是窗口级处理，不注入进程、不安装驱动、不 Hook、不破解，也不发送网络数据包；功能默认关闭，关闭或退出时会尝试还原由 ClassroomX 修改的窗口。
- **进程管理**：查看进程 PID 与内存占用、结束可结束的进程，并将有可执行文件路径的程序放入 Sandboxie-Plus 沙盒运行。系统关键进程和 ClassroomX 自身受到保护。
- **Sandboxie-Plus 集成**：可从官方 GitHub Releases 下载并启动安装；优先使用 gh-proxy.com 加速，失败时尝试直连，并在上游提供校验值时验证安装包。安装后自动完成个人使用初始化，并创建、启用配置的沙盒。
- **自适应侧栏**：窗口变窄时自动收起，设置也可保存侧栏状态、进程自动刷新和沙盒名称。

## 下载与安装

发布包面向 Windows x64，提供以下形式：

- `ClassroomX-1.0.0-windows-x64-setup.exe`：交互式安装程序。
- `ClassroomX-1.0.0-windows-x64.msi`：Windows Installer 安装包。
- `ClassroomX-1.0.0-windows-x64.zip`：免安装文件包；解压后运行 `classroomx.exe`。

正式发布时请从本仓库的 **Releases** 页面获取文件。当前本地生成的发布包位于 `build/release/`，该构建目录不会随源码提交。

安装程序会将应用安装到系统程序目录，因此安装或卸载时可能会显示 Windows 用户账户控制（UAC）提示。日常使用通常无需管理员权限；防窥保护、操作高权限进程以及安装或更新 Sandboxie-Plus 等操作会按需请求 UAC 授权。

## 从源码构建

### 环境要求

- Windows x64
- Flutter SDK（Dart 版本需满足 `pubspec.yaml` 中的约束）
- Visual Studio 2022，安装 **Desktop development with C++** 工作负载及 Windows SDK

### 命令

在仓库根目录运行：

```powershell
flutter pub get
flutter analyze
flutter build windows --release --obfuscate --split-debug-info=build\symbols
```

Windows Release 文件会生成在：

```text
build/windows/x64/runner/Release/
```

## 数据与权限

- 应用设置和防窥规则保存在 `%LOCALAPPDATA%\ClassroomX\`。
- Sandboxie-Plus 是独立的第三方项目；ClassroomX 调用其官方安装程序和工具。请遵守 Sandboxie-Plus 的许可条款，并根据实际用途确认其使用资格。
- ClassroomX 的窗口保护及沙盒功能不能替代完整的端点安全产品，也不保证对所有捕获方式或威胁提供绝对防护。
- 仓库目前尚未包含 `LICENSE` 文件；代码的复用与再分发条款仍需由项目维护者明确。

## 反馈

欢迎通过 GitHub Issues 报告问题或提出建议。提交问题时请说明 Windows 版本、复现步骤和应用中显示的错误信息；请勿附带密码、个人文件或其他敏感数据。
