import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/protection_target.dart';
import '../models/window_info.dart';
import '../services/protection_service.dart';
import '../services/window_service.dart';
import '../widgets/window_picker_dialog.dart';

const accentColor = Color(0xFF4778F5);
const backgroundColor = Color(0xFFF5F7FB);
const sidebarColor = Color(0xFFFFFFFF);

class ProtectionPage extends StatefulWidget {
  const ProtectionPage({super.key, required this.protection});
  final ProtectionService protection;

  @override
  State<ProtectionPage> createState() => _ProtectionPageState();
}

class _ProtectionPageState extends State<ProtectionPage> {
  static const _channel = MethodChannel('classroomx/protection');
  final _windowService = WindowService();
  String? _error;
  bool _busy = false;

  Timer? _ruleTimer;
  bool _refreshingRuleStatus = false;
  Map<String, _RuleMonitorStatus> _ruleStatus = {};
  bool _elevationDialogOpen = false;
  bool _elevationPrompted = false;
  bool _showNotice = true;

  @override
  void initState() {
    super.initState();
    _loadSavedRules();
    _ruleTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshRuleStatus(),
    );
  }

  /// Load EXE rules persisted by the native module (for example from a
  /// previous run) into the protection list, then refresh their status.
  Future<void> _loadSavedRules() async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'getExecutableRuleStatus',
      );
      if (!mounted || raw == null) return;

      for (final item in raw) {
        if (item is! Map) continue;
        final path = item['path'];
        if (path is String && path.isNotEmpty) {
          widget.protection.addExecutable(path);
        }
      }
    } catch (_) {
      // The native module may be unavailable; the page still works and the
      // status timer below will retry.
    }

    await _refreshRuleStatus();
  }

  @override
  void dispose() {
    _ruleTimer?.cancel();
    super.dispose();
  }

  /// Poll the native EXE rule monitor and update rule status tiles. When a
  /// rule failed because the target process runs elevated, offer to restart
  /// as administrator once.
  Future<void> _refreshRuleStatus() async {
    if (_refreshingRuleStatus || !mounted) return;
    _refreshingRuleStatus = true;

    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'getExecutableRuleStatus',
      );
      if (!mounted || raw == null) return;

      final parsed = <String, _RuleMonitorStatus>{};

      for (final item in raw) {
        if (item is! Map) continue;
        final path = item['path'];
        final windowCount = item['windowCount'];
        final processCount = item['processCount'];
        final errorCode = item['errorCode'];
        if (path is! String ||
            windowCount is! int ||
            processCount is! int ||
            errorCode is! int) {
          continue;
        }
        parsed[path] = _RuleMonitorStatus(
          windowCount: windowCount,
          processCount: processCount,
          errorCode: errorCode,
        );
      }

      if (!mounted) return;
      setState(() => _ruleStatus = parsed);

      final denied = parsed.values.any((status) => status.errorCode == 5);
      if (denied && !_elevationPrompted && !_elevationDialogOpen) {
        _elevationPrompted = true;
        await _offerElevationIfNeeded(
          PlatformException(
            code: 'EXE_RULE_ACCESS_DENIED',
            message: 'EXE rule injection was denied.',
            details: 5,
          ),
        );
      }
    } catch (_) {
      // The native module may be unavailable; keep the last known status.
    } finally {
      _refreshingRuleStatus = false;
    }
  }

  Future<void> _selectWindow() async {
    final selected = await showDialog<WindowInfo>(
      context: context,
      builder: (context) => WindowPickerDialog(
        protection: widget.protection,
        windowService: _windowService,
        channel: _channel,
      ),
    );
    if (selected != null) await _addWindow(selected);
  }

  Future<void> _addWindow(WindowInfo w) async {
    setState(() { _busy = true; _error = null; });
    final id = 'hwnd:${w.processId}:${w.handle}';

    try {
      final added = widget.protection.addWindow(
        handle: w.handle,
        processId: w.processId,
        title: w.title,
      );
      if (!added) {
        setState(() => _error = '该窗口已经在目标列表中。');
        return;
      }

      String? overlayError;
      String? captureError;

      try {
        final ok = await _channel.invokeMethod<bool>('addOverlay', w.handle) ?? false;
        widget.protection.updateStatus(id, ok ? ProtectionStatus.active : ProtectionStatus.failed);
        if (!ok) overlayError = '黄色边框创建失败';
      } catch (e) {
        widget.protection.updateStatus(id, ProtectionStatus.failed);
        overlayError = '黄色边框创建失败：$e';
      }

      // Inject the native DLL into the target process and apply
      // WDA_EXCLUDEFROMCAPTURE.
      try {
        final ok = await _channel.invokeMethod<bool>(
              'applyDisplayAffinity',
              [w.processId, w.handle],
            ) ??
            false;
        if (ok) {
          widget.protection.setCaptureProtected(id, true);
        } else {
          captureError = '未知错误';
        }
      } catch (e) {
        if (e is PlatformException && await _offerElevationIfNeeded(e)) {
          if (overlayError != null && mounted) {
            final current = _error;
            setState(() => _error = current == null
                ? '目标已加入列表，但$overlayError。'
                : '目标已加入列表，但$overlayError；$current');
          }
          return;
        }
        captureError = _describeCaptureError(e);
      }

      final failures = <String>[
        ?overlayError,
        if (captureError != null) '防录屏启用失败：$captureError',
      ];

      if (failures.isNotEmpty) {
        setState(() => _error = '目标已加入列表，但${failures.join('；')}。');
      }
    } catch (e) {
      widget.protection.updateStatus(id, ProtectionStatus.failed);
      setState(() => _error = '添加目标失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Turn the Win32 error code returned by the native channel into a readable
  /// message.
  String _describeCaptureError(Object error) {
    if (error is PlatformException) {
      final code = error.details is int ? error.details as int : 0;
      switch (code) {
        case 5:
          return '拒绝访问，目标进程权限高于当前权限（错误 5）';
        case 50:
          return '不支持该目标进程，当前仅支持 64 位进程（错误 50）';
        case 87:
          return '参数无效，或系统不支持 WDA_EXCLUDEFROMCAPTURE（需要 Windows 10 2004 及以上，错误 87）';
        case 1168:
          return '找不到目标进程，它可能已经退出（错误 1168）';
        case 1400:
          return '窗口句柄无效，窗口可能已经关闭（错误 1400）';
        case 1460:
          return '操作超时，目标进程没有响应（错误 1460）';
        default:
          if (error.message != null && error.message!.isNotEmpty) {
            return '${error.message}（错误码 $code）';
          }
          return '未知错误（错误码 $code）';
      }
    }

    return error.toString();
  }

  /// Offer to relaunch ClassroomX as administrator when injection is denied
  /// because the target process runs at a higher integrity level. The actual
  /// privilege escalation is performed by Windows through the UAC consent
  /// prompt, which the user must approve by clicking "Yes".
  ///
  /// Returns true when this flow already handled the error.
  Future<bool> _offerElevationIfNeeded(PlatformException error) async {
    final code = error.details is int ? error.details as int : 0;

    // Only access denied (ERROR_ACCESS_DENIED) can be fixed by elevation.
    if (code != 5 || !mounted) return false;

    bool elevated = false;
    try {
      elevated = await _channel.invokeMethod<bool>('isElevated') ?? false;
    } catch (_) {
      // If the native side cannot report the token state, still offer the
      // prompt; Windows will simply skip UAC when already elevated.
    }

    if (elevated || !mounted || _elevationDialogOpen) return false;

    _elevationDialogOpen = true;

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: const Icon(Icons.admin_panel_settings_outlined),
          title: const Text('需要管理员权限'),
          content: const SizedBox(
            width: 440,
            child: Text(
              '目标进程以更高权限运行，ClassroomX 无法注入并启用防录屏（包括 EXE 规则的自动保护）。\n\n'
              '点击“以管理员身份重启”后，Windows 会弹出“用户账户控制”提示，请点击“是”允许。'
              '重启后手动添加的窗口目标会被清空，已保存的 EXE 规则会自动恢复并继续生效。',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(dialogContext, true),
              icon: const Icon(Icons.shield_outlined, size: 18),
              label: const Text('以管理员身份重启'),
            ),
          ],
        ),
      );

      if (confirmed != true) {
        if (mounted) {
          setState(() => _error = '防录屏未启用：目标进程权限更高，需要以管理员身份运行 ClassroomX。');
        }
        return true;
      }

      if (!mounted) return true;

      try {
        await _channel.invokeMethod<bool>('restartAsAdmin');
        // The native side closes this window after launching the elevated copy.
        return true;
      } on PlatformException catch (e) {
        final errorCode = e.details is int ? e.details as int : 0;
        final message = switch (errorCode) {
          1223 => '已取消管理员授权，未重启 ClassroomX。',
          5 => '无法获取管理员权限，Windows 授权被拒绝。',
          _ => '以管理员身份重启失败（错误码 $errorCode）。',
        };
        if (mounted) setState(() => _error = message);
        return true;
      } catch (e) {
        if (mounted) setState(() => _error = '以管理员身份重启失败：$e');
        return true;
      }
    } finally {
      _elevationDialogOpen = false;
    }
  }

  Future<void> _toggleCapture(ProtectionTarget target) async {
    final handle = target.handle;
    final processId = target.processId;
    if (handle == null || processId == null) return;

    final enable = !target.captureProtected;
    setState(() { _busy = true; _error = null; });

    try {
      if (enable) {
        final ok = await _channel.invokeMethod<bool>(
              'applyDisplayAffinity',
              [processId, handle],
            ) ??
            false;
        if (!ok) {
          throw PlatformException(code: 'FAILED', message: '未知错误');
        }
        widget.protection.setCaptureProtected(target.id, true);
      } else {
        await _channel.invokeMethod<void>(
          'restoreDisplayAffinity',
          [processId, handle],
        );
        widget.protection.setCaptureProtected(target.id, false);
      }
    } catch (e) {
      if (e is PlatformException && await _offerElevationIfNeeded(e)) {
        return;
      }
      if (mounted) {
        setState(() => _error = '${enable ? '启用' : '关闭'}防录屏失败：${_describeCaptureError(e)}');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addExecutable() async {
    final input = TextEditingController();
    final path = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('添加 EXE 规则'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: input,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '可执行文件完整路径',
                  hintText: r'C:\Program Files\Example\app.exe',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '规则会永久保存，下次启动时自动恢复并保护匹配的进程窗口。',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      final selected = await _channel.invokeMethod<String>(
                        'browseExecutable',
                        input.text.trim(),
                      );
                      if (selected != null && selected.isNotEmpty) {
                        input.text = selected;
                        input.selection = TextSelection.collapsed(
                          offset: selected.length,
                        );
                      }
                    },
                    icon: const Icon(Icons.folder_open_outlined, size: 17),
                    label: const Text('浏览…'),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, input.text), child: const Text('添加')),
        ],
      ),
    );
    input.dispose();
    if (path == null || path.trim().isEmpty) return;
    if (!path.trim().toLowerCase().endsWith('.exe')) {
      setState(() => _error = '路径必须指向 .exe 文件。');
      return;
    }

    final displayPath = path.trim().replaceAll('/', r'\');
    final ruleKey = displayPath.toLowerCase();
    final added = widget.protection.addExecutable(displayPath);
    if (!added) {
      setState(() => _error = '这条 EXE 规则已经存在。');
      return;
    }

    try {
      final registered = await _channel.invokeMethod<bool>(
            'addExecutableRule',
            displayPath,
          ) ??
          false;
      if (!registered) {
        widget.protection.removeTarget('exe:$ruleKey');
        if (mounted) setState(() => _error = '注册 EXE 规则失败。');
        return;
      }
      _elevationPrompted = false;
      if (mounted) setState(() => _error = null);
      await _refreshRuleStatus();
    } catch (e) {
      widget.protection.removeTarget('exe:$ruleKey');
      if (mounted) setState(() => _error = '注册 EXE 规则失败：$e');
    }
  }

  /// Must match ProcessMonitor::NormalizePath on the native side.
  String _ruleKey(String path) =>
      path.trim().replaceAll('/', r'\').toLowerCase();

  Future<void> _revealExecutable(String path) async {
    try {
      final revealed =
          await _channel.invokeMethod<bool>('revealExecutable', path) ?? false;

      if (!revealed && mounted) {
        setState(() => _error = '无法打开所在目录：文件或目录不存在。');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '打开所在目录失败：$e');
    }
  }

  Future<void> _removeExecutable(ProtectionTarget target) async {
    final path = target.executablePath;
    if (path != null) {
      try {
        await _channel.invokeMethod<void>('removeExecutableRule', path);
      } catch (e) {
        if (mounted) setState(() => _error = '移除 EXE 规则失败：$e');
        return;
      }
    }

    widget.protection.removeTarget(target.id);
    if (mounted) {
      final next = Map<String, _RuleMonitorStatus>.of(_ruleStatus);
      if (path != null) next.remove(_ruleKey(path));
      setState(() => _ruleStatus = next);
    }
    await _refreshRuleStatus();
  }

  Future<void> _remove(ProtectionTarget target) async {
    final failures = <String>[];

    try {
      if (target.type == ProtectionTargetType.windowHandle && target.handle != null) {
        // Restore the display affinity before removing the window from the list.
        if (target.captureProtected && target.processId != null) {
          try {
            await _channel.invokeMethod<void>(
              'restoreDisplayAffinity',
              [target.processId, target.handle],
            );
          } catch (e) {
            failures.add('防录屏关闭失败：${_describeCaptureError(e)}');
          }
        }

        try {
          await _channel.invokeMethod<bool>('removeOverlay', target.handle);
        } catch (e) {
          failures.add('边框移除失败：$e');
        }
      }

      widget.protection.removeTarget(target.id);

      if (failures.isNotEmpty) {
        setState(() => _error = failures.join('；'));
      }
    } catch (e) {
      setState(() => _error = '移除目标失败：$e');
    }
  }

  String _status(ProtectionStatus s) {
    switch (s) {
      case ProtectionStatus.waiting: return '等待处理';
      case ProtectionStatus.active: return '边框已显示';
      case ProtectionStatus.unavailable: return '目标不可用';
      case ProtectionStatus.failed: return '操作失败';
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.protection,
      builder: (context, _) {
        final all = widget.protection.targets;
        final windows = all.where((t) => t.type == ProtectionTargetType.windowHandle).toList();
        final executables = all.where((t) => t.type == ProtectionTargetType.executable).toList();
        final captureCount = all.where((t) => t.captureProtected).length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('防窥保护', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('管理窗口保护目标，为已选窗口显示黄色边框并可通过 WDA_EXCLUDEFROMCAPTURE 防止截屏录屏。', style: TextStyle(color: Colors.grey, fontSize: 14)),
            const SizedBox(height: 18),
            if (_showNotice) ...[
              _Notice(onClose: () => setState(() => _showNotice = false)),
              const SizedBox(height: 22),
            ] else
              const SizedBox(height: 22),
            Row(children: [
              _metric('目标总数', widget.protection.targetCount.toString(), Icons.shield_outlined, accentColor),
              const SizedBox(width: 12),
              _metric('边框运行中', widget.protection.activeCount.toString(), Icons.border_outer, const Color(0xFFE0A000)),
              const SizedBox(width: 12),
              _metric('防录屏运行中', captureCount.toString(), Icons.screenshot_monitor, const Color(0xFF23865A)),
            ]),
            const SizedBox(height: 24),
            Row(children: [
              const Expanded(child: Text('窗口目标', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
              OutlinedButton.icon(onPressed: _busy ? null : _selectWindow, icon: const Icon(Icons.add, size: 18), label: const Text('添加窗口')),
            ]),
            const SizedBox(height: 10),
            if (windows.isEmpty)
              _empty(Icons.desktop_windows_outlined, '没有窗口目标', '从桌面窗口列表中选择一个窗口，ClassroomX 会为它绘制黄色边框。')
            else
              ...windows.map(_windowTile),
            const SizedBox(height: 24),
            Row(children: [
              const Expanded(child: Text('EXE 规则', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
              OutlinedButton.icon(onPressed: _addExecutable, icon: const Icon(Icons.add, size: 18), label: const Text('添加 EXE')),
            ]),
            const SizedBox(height: 10),
            if (executables.isEmpty)
              _empty(Icons.folder_open_outlined, '没有 EXE 规则', '登记指定程序的完整路径，规则会永久保存；运行中的匹配进程及其新窗口会自动启用边框与防录屏。')
            else
              ...executables.map(_exeTile),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ],
            if (_busy) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
          ],
        );
      },
    );
  }

  Widget _metric(String label, String value, IconData icon, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFECEEF2))),
        child: Row(children: [
          Container(width: 42, height: 42, decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)), child: Icon(icon, color: color)),
          const SizedBox(width: 12),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(color: Colors.grey, fontSize: 12)),
            const SizedBox(height: 4),
            Text(value, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
          ]),
        ]),
      ),
    );
  }

  Widget _windowTile(ProtectionTarget t) {
    final handle = t.handle == null ? '?' : t.handle!.toRadixString(16).toUpperCase();
    final color = t.status == ProtectionStatus.active ? const Color(0xFF23865A) : (t.status == ProtectionStatus.failed ? Colors.red : Colors.orange);
    return Card(
      color: Colors.white, elevation: 0, margin: const EdgeInsets.only(bottom: 9),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11), side: const BorderSide(color: Color(0xFFECEEF2))),
      child: ListTile(
        leading: Container(width: 38, height: 38, decoration: BoxDecoration(color: const Color(0xFFFFF4CC), borderRadius: BorderRadius.circular(9)), child: const Icon(Icons.desktop_windows, color: Color(0xFFE0A000))),
        title: Text(t.windowTitle ?? '未知窗口', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        subtitle: Text(
          'PID ${t.processId?.toString() ?? '?'} · HWND 0x$handle · ${_status(t.status)} · 防录屏${t.captureProtected ? '已开启' : '未开启'}',
          style: TextStyle(color: t.captureProtected ? const Color(0xFF23865A) : color, fontSize: 11),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: t.captureProtected ? '关闭防录屏 (WDA_EXCLUDEFROMCAPTURE)' : '启用防录屏 (WDA_EXCLUDEFROMCAPTURE)',
              onPressed: _busy ? null : () => _toggleCapture(t),
              icon: Icon(
                t.captureProtected ? Icons.screenshot_monitor : Icons.screen_lock_landscape_outlined,
                color: t.captureProtected ? const Color(0xFF23865A) : Colors.grey,
              ),
            ),
            IconButton(tooltip: '移除目标', onPressed: _busy ? null : () => _remove(t), icon: const Icon(Icons.delete_outline)),
          ],
        ),
      ),
    );
  }

  Widget _exeTile(ProtectionTarget t) {
    final path = t.executablePath ?? '';
    final status = _ruleStatus[_ruleKey(path)];
    final errorCode = status?.errorCode ?? 0;

    String subtitle;
    Color subtitleColor = const Color(0xFF596273);

    if (errorCode != 0) {
      subtitleColor = Colors.red;
      if (errorCode == 5) {
        subtitle = '自动匹配中 · 注入失败（错误 5），目标进程需要管理员权限';
      } else if (errorCode == 50) {
        subtitle = '自动匹配中 · 注入失败（错误 50），不支持 32 位进程';
      } else {
        subtitle = '自动匹配中 · 注入失败（错误 $errorCode）';
      }
    } else if (status == null) {
      subtitle = '自动匹配中 · 等待状态…';
    } else {
      subtitle =
          '自动匹配中 · 已保护 ${status.windowCount} 个窗口（${status.processCount} 个进程）';
      if (status.windowCount > 0) {
        subtitleColor = const Color(0xFF23865A);
      }
    }

    return Card(
      color: Colors.white, elevation: 0, margin: const EdgeInsets.only(bottom: 9),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11), side: const BorderSide(color: Color(0xFFECEEF2))),
      child: ListTile(
        leading: const Icon(Icons.insert_drive_file_outlined, color: accentColor),
        title: SelectableText(path, style: const TextStyle(fontSize: 12)),
        subtitle: Text(subtitle, style: TextStyle(color: subtitleColor, fontSize: 11)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: '查看所在目录',
              onPressed: _busy ? null : () => _revealExecutable(path),
              icon: const Icon(Icons.folder_open_outlined),
            ),
            IconButton(
              tooltip: '删除规则',
              onPressed: _busy ? null : () => _removeExecutable(t),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _empty(IconData icon, String title, String detail) {
    return Container(
      width: double.infinity, padding: const EdgeInsets.symmetric(vertical: 25, horizontal: 18),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(11), border: Border.all(color: const Color(0xFFECEEF2))),
      child: Column(children: [
        Icon(icon, size: 30, color: Colors.grey),
        const SizedBox(height: 9),
        Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 5),
        Text(detail, textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey, fontSize: 12)),
      ]),
    );
  }
}

class _RuleMonitorStatus {
  const _RuleMonitorStatus({
    required this.windowCount,
    required this.processCount,
    required this.errorCode,
  });

  final int windowCount;
  final int processCount;
  final int errorCode;
}

class _Notice extends StatelessWidget {
  const _Notice({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      decoration: BoxDecoration(color: const Color(0xFFFFF8E3), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFFFE6A3))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.info_outline, color: Color(0xFFB78100), size: 19),
          ),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              '说明：黄色边框只是视觉标识；“防录屏”使用 WDA_EXCLUDEFROMCAPTURE（需要 Windows 10 2004 及以上，仅支持 64 位目标进程），窗口在屏幕上正常显示，但不会出现在截屏或录屏中，而不是整块变黑。由于系统版本与目标程序差异，防录屏不保证在所有程序上生效。开启后，ClassroomX 会将原生 DLL 注入目标进程并调用 SetWindowDisplayAffinity；手动窗口目标与 EXE 规则匹配到的窗口都会自动启用。注入因权限不足失败时，会提示以管理员身份重启，Windows 弹出用户账户控制 (UAC) 后需点击“是”允许。退出程序时会自动恢复手动目标；EXE 规则会永久保存并在下次启动时自动恢复，移除规则或目标窗口关闭后自动清理。',
              style: TextStyle(color: Color(0xFF795B12), fontSize: 12),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: '关闭提示',
            onPressed: onClose,
            icon: const Icon(Icons.close, size: 18),
            color: const Color(0xFFB78100),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
