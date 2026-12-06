import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/protection_target.dart';
import '../models/window_info.dart';
import '../services/protection_service.dart';
import '../services/window_service.dart';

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

  Future<void> _selectWindow() async {
    late List<WindowInfo> windows;
    try {
      windows = _windowService.enumerateWindows();
    } catch (e) {
      setState(() => _error = '获取窗口列表失败：' + e.toString());
      return;
    }
    if (!mounted) return;

    final candidates = windows.where((w) {
      return widget.protection.findTarget('hwnd:' + w.processId.toString() + ':' + w.handle.toString()) == null;
    }).toList();

    final selected = await showDialog<WindowInfo>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择目标窗口'),
        content: SizedBox(
          width: 520,
          height: 420,
          child: candidates.isEmpty
              ? const Center(child: Text('没有可添加的窗口'))
              : ListView.separated(
                  itemCount: candidates.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final w = candidates[index];
                    return ListTile(
                      leading: const Icon(Icons.desktop_windows_outlined),
                      title: Text(w.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('PID ' + w.processId.toString() + ' · ' + w.handleText),
                      onTap: () => Navigator.pop(context, w),
                    );
                  },
                ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消'))],
      ),
    );
    if (selected != null) await _addWindow(selected);
  }

  Future<void> _addWindow(WindowInfo w) async {
    setState(() { _busy = true; _error = null; });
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

      final ok = await _channel.invokeMethod<bool>('addOverlay', w.handle) ?? false;
      final id = 'hwnd:' + w.processId.toString() + ':' + w.handle.toString();
      widget.protection.updateStatus(id, ok ? ProtectionStatus.active : ProtectionStatus.failed);
      if (!ok) setState(() => _error = '目标已加入列表，但黄色边框创建失败。');
    } catch (e) {
      final id = 'hwnd:' + w.processId.toString() + ':' + w.handle.toString();
      widget.protection.updateStatus(id, ProtectionStatus.failed);
      setState(() => _error = '添加目标失败：' + e.toString());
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
          width: 460,
          child: TextField(
            controller: input,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '可执行文件完整路径',
              hintText: r'C:\Program Files\Example\app.exe',
              border: OutlineInputBorder(),
            ),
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
    final ok = widget.protection.addExecutable(path);
    setState(() => _error = ok ? null : '这条 EXE 规则已经存在。');
  }

  Future<void> _remove(ProtectionTarget target) async {
    try {
      if (target.type == ProtectionTargetType.windowHandle && target.handle != null) {
        await _channel.invokeMethod<bool>('removeOverlay', target.handle);
      }
      widget.protection.removeTarget(target.id);
    } catch (e) {
      setState(() => _error = '移除目标失败：' + e.toString());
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

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('防窥保护', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('管理窗口保护目标，并为已选窗口显示黄色边框标识。', style: TextStyle(color: Colors.grey, fontSize: 14)),
            const SizedBox(height: 22),
            Row(children: [
              _metric('目标总数', widget.protection.targetCount.toString(), Icons.shield_outlined, accentColor),
              const SizedBox(width: 12),
              _metric('边框运行中', widget.protection.activeCount.toString(), Icons.border_outer_rounded, const Color(0xFFE0A000)),
            ]),
            const SizedBox(height: 24),
            Row(children: [
              const Expanded(child: Text('窗口目标', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
              OutlinedButton.icon(onPressed: _busy ? null : _selectWindow, icon: const Icon(Icons.add, size: 18), label: const Text('添加窗口')),
            ]),
            const SizedBox(height: 10),
            if (windows.isEmpty)
              _empty(Icons.desktop_access_disabled_outlined, '没有窗口目标', '从桌面窗口列表中选择一个窗口，ClassroomX 会为它绘制黄色边框。')
            else
              ...windows.map(_windowTile),
            const SizedBox(height: 24),
            Row(children: [
              const Expanded(child: Text('EXE 规则', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
              OutlinedButton.icon(onPressed: _addExecutable, icon: const Icon(Icons.add, size: 18), label: const Text('添加 EXE')),
            ]),
            const SizedBox(height: 10),
            if (executables.isEmpty)
              _empty(Icons.rule_folder_outlined, '没有 EXE 规则', '登记指定程序的完整路径，后续可接入进程监视与自动匹配。')
            else
              ...executables.map(_exeTile),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ],
            if (_busy) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
            const SizedBox(height: 18),
            const _Notice(),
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
        subtitle: Text('PID ' + (t.processId?.toString() ?? '?') + ' · HWND 0x' + handle + ' · ' + _status(t.status), style: TextStyle(color: color, fontSize: 11)),
        trailing: IconButton(tooltip: '移除目标', onPressed: () => _remove(t), icon: const Icon(Icons.delete_outline)),
      ),
    );
  }

  Widget _exeTile(ProtectionTarget t) {
    return Card(
      color: Colors.white, elevation: 0, margin: const EdgeInsets.only(bottom: 9),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11), side: const BorderSide(color: Color(0xFFECEEF2))),
      child: ListTile(
        leading: const Icon(Icons.insert_drive_file_outlined, color: accentColor),
        title: SelectableText(t.executablePath ?? '', style: const TextStyle(fontSize: 12)),
        subtitle: const Text('规则已登记 · 自动匹配尚未接入'),
        trailing: IconButton(tooltip: '删除规则', onPressed: () => widget.protection.removeTarget(t.id), icon: const Icon(Icons.delete_outline)),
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

class _Notice extends StatelessWidget {
  const _Notice();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFFFFF8E3), borderRadius: BorderRadius.circular(10), border: Border.all(color: const Color(0xFFFFE6A3))),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: Color(0xFFB78100), size: 19),
          SizedBox(width: 10),
          Expanded(child: Text(
            '黄色边框只是视觉标识，不等于阻止截图或录屏。EXE 规则目前只登记路径，自动检测进程并对新窗口应用规则还没有实现。',
            style: TextStyle(color: Color(0xFF795B12), fontSize: 12),
          )),
        ],
      ),
    );
  }
}
