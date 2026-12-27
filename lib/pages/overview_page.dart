import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_settings.dart';
import '../services/process_service.dart';
import '../services/protection_service.dart';
import '../services/sandbox_service.dart';
import '../services/window_hotkey_controller.dart';
import '../services/window_service.dart';
import '../utils/format.dart';

const _accentColor = Color(0xFF4778F5);
const _cardBorder = Color(0xFFECEEF2);
const _green = Color(0xFF23865A);
const _red = Color(0xFFD93025);

class _BroadcastSummary {
  const _BroadcastSummary({
    this.enabled = false,
    this.windowCount = 0,
    this.windowedCount = 0,
    this.hiddenCount = 0,
  });

  final bool enabled;
  final int windowCount;
  final int windowedCount;
  final int hiddenCount;

  factory _BroadcastSummary.fromMap(Map<dynamic, dynamic> map) {
    return _BroadcastSummary(
      enabled: map['enabled'] == true,
      windowCount: (map['windowCount'] as num?)?.toInt() ?? 0,
      windowedCount: (map['windowedCount'] as num?)?.toInt() ?? 0,
      hiddenCount: (map['hiddenCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class OverviewPage extends StatefulWidget {
  const OverviewPage({
    super.key,
    required this.controller,
    required this.protection,
    required this.sandbox,
    required this.settings,
    required this.onNavigate,
  });

  final WindowHotkeyController controller;
  final ProtectionService protection;
  final SandboxService sandbox;
  final AppSettings settings;
  final ValueChanged<int> onNavigate;

  @override
  State<OverviewPage> createState() => _OverviewPageState();
}

class _OverviewPageState extends State<OverviewPage> {
  static const MethodChannel _broadcastChannel =
      MethodChannel('classroomx/broadcast');
  static const MethodChannel _protectionChannel =
      MethodChannel('classroomx/protection');

  final WindowService _windowService = WindowService();
  final ProcessService _processService = ProcessService();

  Timer? _timer;
  bool _refreshing = false;
  bool _elevationBusy = false;

  int _windowCount = 0;
  int _processCount = 0;
  int _processMemory = 0;
  _BroadcastSummary _broadcast = const _BroadcastSummary();
  bool? _elevated;

  @override
  void initState() {
    super.initState();
    widget.sandbox.refreshStatus();
    _refresh();
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) {
        _refresh();
        widget.sandbox.refreshStatus();
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing || !mounted) return;
    _refreshing = true;
    try {
      var windowCount = _windowCount;
      try {
        windowCount = _windowService.enumerateWindows().length;
      } catch (_) {}

      var processCount = _processCount;
      var processMemory = _processMemory;
      try {
        final processes = await _processService.listProcesses();
        processCount = processes.length;
        processMemory = processes.fold<int>(
          0,
          (sum, process) => sum + process.memoryBytes,
        );
      } catch (_) {}

      var broadcast = _broadcast;
      try {
        final raw =
            await _broadcastChannel.invokeMethod<dynamic>('getBroadcastStatus');
        if (raw is Map) {
          broadcast = _BroadcastSummary.fromMap(raw);
        }
      } catch (_) {}

      bool? elevated = _elevated;
      try {
        elevated = await _protectionChannel.invokeMethod<bool>('isElevated');
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _windowCount = windowCount;
        _processCount = processCount;
        _processMemory = processMemory;
        _broadcast = broadcast;
        _elevated = elevated;
      });
    } finally {
      _refreshing = false;
    }
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? _red : null,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _restartAsAdmin() async {
    if (_elevationBusy) return;
    setState(() => _elevationBusy = true);
    try {
      final ok =
          await _protectionChannel.invokeMethod<bool>('restartAsAdmin') ??
              false;
      if (!mounted) return;
      if (!ok) _showMessage('无法以管理员身份重启。', error: true);
    } on PlatformException catch (e) {
      final code = e.details is int ? e.details as int : null;
      if (code == 1223) {
        _showMessage('已取消管理员授权（UAC）。');
      } else {
        _showMessage(
          '无法以管理员身份重启${code == null ? '' : '（错误 $code）'}。',
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _elevationBusy = false);
    }
  }

  Future<void> _quickInstall() async {
    if (widget.sandbox.installing) return;
    final ok = await widget.sandbox.downloadAndInstall();
    if (!mounted) return;
    if (!ok) {
      _showMessage(
        widget.sandbox.errorMessage ?? '安装 Sandboxie-Plus 失败。',
        error: true,
      );
    } else {
      _showMessage(widget.sandbox.statusMessage ?? 'Sandboxie-Plus 安装完成。');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.protection,
        widget.sandbox,
        widget.settings,
      ]),
      builder: (context, _) {
        final protection = widget.protection;
        final captureCount = protection.targets
            .where((target) => target.captureProtected)
            .length;
        final sandbox = widget.sandbox;
        final status = sandbox.status;
        final boxName = widget.settings.sandboxBoxName;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '概览',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'ClassroomX 运行状态与各功能模块入口。',
              style: TextStyle(color: Colors.grey, fontSize: 14),
            ),
            const SizedBox(height: 18),
            _banner(),
            const SizedBox(height: 22),
            const Text(
              '功能模块',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final columns = width >= 1020 ? 3 : (width >= 660 ? 2 : 1);
                const spacing = 14.0;
                final cardWidth =
                    (width - spacing * (columns - 1)) / columns;
                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    SizedBox(
                      width: cardWidth,
                      child: _moduleCard(
                        title: '窗口管理',
                        icon: Icons.push_pin_rounded,
                        color: _accentColor,
                        value: '$_windowCount 个窗口',
                        detail: '查看当前桌面窗口，调整窗口透明度并一键恢复。',
                        actionLabel: '管理窗口',
                        onTap: () => widget.onNavigate(1),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: _moduleCard(
                        title: '防窥保护',
                        icon: Icons.shield_rounded,
                        color: _green,
                        value: '${protection.targetCount} 个目标',
                        detail:
                            '运行中 ${protection.activeCount} 个蓝色边框 · 防录屏 $captureCount 个',
                        actionLabel: '管理保护',
                        onTap: () => widget.onNavigate(2),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: _moduleCard(
                        title: '广播管理',
                        icon: Icons.desktop_windows_rounded,
                        color: const Color(0xFF7C5CFC),
                        value: _broadcast.enabled ? '已开启' : '未开启',
                        detail: _broadcast.enabled
                            ? '已处理 ${_broadcast.windowCount} 个窗口（隐藏 ${_broadcast.hiddenCount} · 窗口化 ${_broadcast.windowedCount}）'
                            : '自动处理广播、黑屏与全屏窗口，保持课堂窗口可见。',
                        actionLabel: '广播设置',
                        onTap: () => widget.onNavigate(3),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: _moduleCard(
                        title: '进程管理',
                        icon: Icons.memory_rounded,
                        color: const Color(0xFFE08A00),
                        value: '$_processCount 个进程',
                        detail:
                            '物理内存合计 ${formatBytes(_processMemory)} · 支持结束进程与一键沙盒运行。',
                        actionLabel: '管理进程',
                        onTap: () => widget.onNavigate(4),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: _moduleCard(
                        title: '沙盒环境',
                        icon: Icons.inventory_2_outlined,
                        color: const Color(0xFF2B9BBF),
                        value: status.installed
                            ? (status.version.isEmpty
                                ? '已安装'
                                : '已安装 v${status.version}')
                            : (sandbox.installing ? '正在安装…' : '未安装'),
                        detail: status.installed
                            ? '当前沙盒 $boxName${sandbox.provisioned ? ' 已启用' : ''} · 服务${status.serviceRunning ? '运行中' : '未运行'} · 驱动${status.driverRunning ? '已加载' : '未加载'}'
                            : '经由 gh-proxy.com 从 GitHub 自动下载 Sandboxie-Plus 并安装到本机；安装后自动按个人使用方式完成设置并创建沙盒。',
                        actionLabel: '沙盒设置',
                        onTap: () => widget.onNavigate(5),
                        footer: _sandboxFooter(sandbox, boxName),
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: _moduleCard(
                        title: '设置',
                        icon: Icons.settings_rounded,
                        color: const Color(0xFF778195),
                        value: '沙盒 $boxName',
                        detail: '修改沙盒名称、进程自动刷新、管理员权限与本地数据位置。',
                        actionLabel: '打开设置',
                        onTap: () => widget.onNavigate(5),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 16),
            const Text(
              '提示：点击卡片可进入对应页面；状态每 3 秒自动刷新。',
              style: TextStyle(color: Colors.grey, fontSize: 11),
            ),
          ],
        );
      },
    );
  }

  Widget _banner() {
    final elevated = _elevated;
    final statusText = elevated == true
        ? '已以管理员身份运行，全部功能可用。'
        : (elevated == false
            ? '当前以标准用户权限运行；防录屏注入、高权限进程与沙盒安装可能需要管理员权限。'
            : '正在检查运行权限…');

    final titleBlock = Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.computer_rounded,
            color: Colors.white,
            size: 24,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'ClassroomX · 本机',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                statusText,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.9),
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    final restartButton = FilledButton.icon(
      onPressed: _elevationBusy ? null : _restartAsAdmin,
      style: FilledButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: _accentColor,
        disabledBackgroundColor: Colors.white.withValues(alpha: 0.6),
      ),
      icon: _elevationBusy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.restart_alt, size: 18),
      label: const Text('以管理员身份重启'),
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF4778F5), Color(0xFF6E97FF)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (elevated != false) {
            return titleBlock;
          }
          if (constraints.maxWidth < 620) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                titleBlock,
                const SizedBox(height: 12),
                restartButton,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: titleBlock),
              const SizedBox(width: 12),
              restartButton,
            ],
          );
        },
      ),
    );
  }

  Widget? _sandboxFooter(SandboxService sandbox, String boxName) {
    if (sandbox.installing) {
      final progress = (sandbox.stage == SandboxInstallStage.downloading ||
              sandbox.stage == SandboxInstallStage.verifying) &&
              sandbox.totalBytes > 0
          ? sandbox.progress
          : null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 12),
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 6),
          Text(
            sandbox.statusMessage ?? '正在准备…',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF596273), fontSize: 11),
          ),
        ],
      );
    }
    if (!sandbox.installed) {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: FilledButton.icon(
          onPressed: _quickInstall,
          icon: const Icon(Icons.download_rounded, size: 17),
          label: const Text('从 GitHub 下载并安装'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            visualDensity: VisualDensity.compact,
          ),
        ),
      );
    }
    final footerItems = <Widget>[];
    if (sandbox.provisioning) {
      footerItems.add(
        Text(
          '正在自动完成个人使用初始化并创建、启用沙盒“$boxName”…',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0xFF2F5BD0), fontSize: 11),
        ),
      );
    } else if (sandbox.provisioningError != null) {
      footerItems.add(
        Text(
          '自动初始化沙盒失败：${sandbox.provisioningError}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: _red, fontSize: 11, height: 1.4),
        ),
      );
    } else if (sandbox.provisioningWarning != null) {
      footerItems.add(
        Text(
          '沙盒已启用，但写入个人使用设置失败：${sandbox.provisioningWarning}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0xFFE08A00), fontSize: 11, height: 1.4),
        ),
      );
    }
    if (sandbox.hasNewerRelease && sandbox.latestRelease != null) {
      footerItems.add(
        Text(
          '有新版本 v${sandbox.latestRelease!.version} 可用，可在沙盒设置中更新。',
          style: const TextStyle(color: Color(0xFFE08A00), fontSize: 11),
        ),
      );
    }
    if (footerItems.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < footerItems.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            footerItems[i],
          ],
        ],
      ),
    );
  }

  Widget _moduleCard({
    required String title,
    required IconData icon,
    required Color color,
    required String value,
    required String detail,
    required String actionLabel,
    required VoidCallback onTap,
    Widget? footer,
  }) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: _cardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, color: color, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                detail,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Color(0xFF596273),
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
              ?footer,
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    actionLabel,
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(Icons.arrow_forward_rounded, size: 15, color: color),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
