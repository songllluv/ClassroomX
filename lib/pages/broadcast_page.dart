import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const _accent = Color(0xFF4778F5);
const _danger = Color(0xFFC62828);
const _dangerDark = Color(0xFF7F1D1D);

/// 广播管理：JiYuTrainer 的安全子集（仅窗口级处理，不注入、不装驱动、不破解、不发包）。
class BroadcastPage extends StatefulWidget {
  const BroadcastPage({super.key});

  @override
  State<BroadcastPage> createState() => _BroadcastPageState();
}

class _BroadcastPageState extends State<BroadcastPage> {
  static const _channel = MethodChannel('classroomx/broadcast');
  static const _protectionChannel = MethodChannel('classroomx/protection');
  static const List<String> _defaultProcesses = [
    'StudentMain.exe',
    'MasterHelper.exe',
  ];
  static const int _minPercent = 30;
  static const int _maxPercent = 100;

  final TextEditingController _processInput = TextEditingController();
  Timer? _pollTimer;

  _BroadcastStatus? _status;
  bool _busy = false;
  bool _refreshing = false;
  String? _error;
  double? _draggingWidth;
  double? _draggingHeight;
  bool _elevationDialogOpen = false;
  bool _elevationPrompted = false;

  @override
  void initState() {
    super.initState();
    _refreshStatus();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshStatus(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _processInput.dispose();
    super.dispose();
  }

  _BroadcastStatus? _parseStatus(dynamic raw) {
    if (raw is! Map) return null;
    return _BroadcastStatus.fromMap(raw);
  }

  Future<void> _refreshStatus() async {
    if (_refreshing || !mounted) return;
    _refreshing = true;
    try {
      final raw = await _channel.invokeMethod<dynamic>('getBroadcastStatus');
      if (!mounted) return;
      final parsed = _parseStatus(raw);
      if (parsed == null) return;
      setState(() => _status = parsed);
      _maybeOfferElevation(parsed.lastErrorCode);
    } catch (_) {
      // 原生通道可能尚未就绪，下一次轮询会重试。
    } finally {
      _refreshing = false;
    }
  }

  Future<_BroadcastStatus?> _invokeStatus(
    String method, [
    dynamic arguments,
  ]) async {
    final raw = await _channel.invokeMethod<dynamic>(method, arguments);
    return _parseStatus(raw);
  }

  void _maybeOfferElevation(int errorCode) {
    if (errorCode != 5 ||
        _elevationPrompted ||
        _elevationDialogOpen ||
        !mounted) {
      return;
    }
    _elevationPrompted = true;
    unawaited(_offerElevationIfNeeded());
  }

  /// 目标进程权限更高（错误 5）时，提示并复用 protection 通道的
  /// isElevated / restartAsAdmin 以管理员身份重启。UAC 由 Windows 弹出。
  Future<bool> _offerElevationIfNeeded() async {
    bool elevated = false;
    try {
      elevated =
          await _protectionChannel.invokeMethod<bool>('isElevated') ?? false;
    } catch (_) {
      // 无法读取令牌状态时仍然给出提示；已提权时 Windows 会跳过 UAC。
    }

    if (elevated || !mounted || _elevationDialogOpen) return false;

    _elevationDialogOpen = true;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: const Icon(
            Icons.admin_panel_settings_outlined,
            color: _danger,
            size: 32,
          ),
          title: const Text('需要管理员权限'),
          content: const SizedBox(
            width: 470,
            child: Text(
              '目标进程（例如 StudentMain.exe）以更高权限运行，ClassroomX 无法调整它的窗口，因此广播窗口没有被窗口化/隐藏。\n\n'
              '点击“以管理员身份重启”后，Windows 会弹出“用户账户控制 (UAC)”提示，请点击“是”允许。\n\n'
              '注意：重启后“自动窗口化广播窗口”会保持关闭（每次启动默认关闭），需要回到本页重新阅读确认后再开启。',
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
          setState(() {
            _error = '广播窗口处理未生效：目标进程权限更高，需要以管理员身份运行 ClassroomX。';
          });
        }
        return true;
      }

      if (!mounted) return true;

      try {
        await _protectionChannel.invokeMethod<bool>('restartAsAdmin');
        // 原生侧启动管理员副本后会关闭当前窗口，并在退出时还原已接管的窗口。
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

  Future<bool?> _showEnableConfirm() {
    var accepted = false;
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              icon: const Icon(
                Icons.warning_amber_rounded,
                color: _danger,
                size: 36,
              ),
              title: const Text('开启“自动窗口化广播窗口”？'),
              content: SizedBox(
                width: 580,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _dialogSection(
                        '会做什么',
                        '仅对目标进程名单内进程的可见顶层窗口：标题含“广播 / 演示 / 提示”且窗口较大，或铺满主屏幕的窗口 → 备份原样式和位置后，去掉置顶并改成带标题栏、可缩放的窗口（默认居中 72% × 78%）；标题为 BlackScreen Window 的窗口 → 隐藏。',
                      ),
                      _dialogSection(
                        '不会做什么',
                        '不注入 DLL、不安装驱动、不 Hook 系统 API、不破解或绕过密码、不结束进程、不截获或发送网络数据包、不修改系统文件；只使用标准 Windows 窗口 API。',
                      ),
                      _dialogSection(
                        '持续行为与风险',
                        '自动处理约每 0.4 秒复查一次：如果广播程序把窗口重新全屏或置顶，ClassroomX 会再次改回窗口状态，期间你手动调整的位置也可能被拉回。全屏独占、自绘或驱动级广播、非主屏窗口上可能无效。每次启动默认关闭；关闭开关、点击“立即还原全部窗口”或退出 ClassroomX 时会还原仍存在的窗口。',
                      ),
                      _dialogSection(
                        '许可与后果',
                        '请仅在教师或机房管理员明确许可、且符合学校纪律与软件许可协议的前提下使用。擅自绕过课堂广播可能违反校规、课程要求或软件许可，由此产生的一切后果由使用者自行承担。目标进程以管理员身份运行时，需要同意 ClassroomX 以管理员身份重启（UAC）。',
                      ),
                      const SizedBox(height: 6),
                      Material(
                        color: const Color(0xFFFFF1F0),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: const BorderSide(color: Color(0xFFF5C2C0)),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: CheckboxListTile(
                          value: accepted,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 0,
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (value) =>
                              setDialogState(() => accepted = value ?? false),
                          title: const Text(
                            '我已阅读并理解以上警告，已获得教师/机房管理员许可，并自愿承担使用后果。',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: _dangerDark,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: _danger,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: accepted
                      ? () => Navigator.pop(dialogContext, true)
                      : null,
                  child: const Text('我已了解并开启'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _toggleAuto(bool value) async {
    if (_busy) return;
    if (value) {
      final accepted = await _showEnableConfirm();
      if (accepted != true || !mounted) return;
    }
    await _applyAuto(value);
  }

  Future<void> _applyAuto(bool enabled) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final parsed = await _invokeStatus('setBroadcastAuto', enabled);
      if (!mounted) return;
      if (parsed != null) {
        setState(() => _status = parsed);
      }
      _elevationPrompted = false;
      _maybeOfferElevation(parsed?.lastErrorCode ?? 0);
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = '${enabled ? '开启' : '关闭'}自动处理失败：${e.message ?? e.code}');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = '${enabled ? '开启' : '关闭'}自动处理失败：$e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<_BroadcastStatus?> _setOptions(
    Map<String, dynamic> changes, {
    String failureLabel = '保存选项失败',
  }) async {
    if (_busy) return null;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final parsed = await _invokeStatus('setBroadcastOptions', changes);
      if (!mounted) return parsed;
      if (parsed != null) {
        setState(() => _status = parsed);
        _maybeOfferElevation(parsed.lastErrorCode);
      }
      return parsed;
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = '$failureLabel：${e.message ?? e.code}');
        final details = e.details;
        if (details is int && details == 5) {
          _elevationPrompted = false;
          _maybeOfferElevation(details);
        }
      }
      return null;
    } catch (e) {
      if (mounted) setState(() => _error = '$failureLabel：$e');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreAll() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _draggingWidth = null;
      _draggingHeight = null;
    });
    try {
      final parsed = await _invokeStatus('restoreBroadcastWindows');
      if (!mounted) return;
      if (parsed != null) {
        setState(() => _status = parsed);
      }
      _elevationPrompted = false;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已还原全部由 ClassroomX 接管的窗口，自动处理已关闭。'),
        ),
      );
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = '还原窗口失败：${e.message ?? e.code}');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '还原窗口失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setHideBlackScreen(bool value) async {
    await _setOptions({'hideBlackScreen': value});
  }

  Future<void> _setKeepTopmost(bool value) async {
    await _setOptions({'keepTopmost': value});
  }

  void _onWidthChanged(double value) {
    setState(() => _draggingWidth = value);
  }

  Future<void> _onWidthChangeEnd(double value) async {
    await _setOptions(
      {'widthPercent': value.round()},
      failureLabel: '调整窗口宽度失败',
    );
    if (mounted) setState(() => _draggingWidth = null);
  }

  void _onHeightChanged(double value) {
    setState(() => _draggingHeight = value);
  }

  Future<void> _onHeightChangeEnd(double value) async {
    await _setOptions(
      {'heightPercent': value.round()},
      failureLabel: '调整窗口高度失败',
    );
    if (mounted) setState(() => _draggingHeight = null);
  }

  Future<void> _addProcess() async {
    final status = _status;
    if (status == null || _busy) return;

    var name = _processInput.text.trim();
    final backslash = name.lastIndexOf('\\');
    final slash = name.lastIndexOf('/');
    final cut = backslash > slash ? backslash : slash;
    if (cut >= 0) name = name.substring(cut + 1).trim();

    if (name.isEmpty) {
      setState(() => _error = '请输入要添加的进程文件名，例如 StudentMain.exe。');
      return;
    }

    final valid = RegExp(
      r'^[^<>:"|?*\x00-\x1F\\/]{1,124}\.exe$',
      caseSensitive: false,
    ).hasMatch(name);
    if (!valid) {
      setState(() => _error = '目标进程必须是合法的 .exe 文件名（不含路径和通配符），例如 StudentMain.exe。');
      return;
    }

    final exists = status.targetProcesses.any(
      (item) => item.toLowerCase() == name.toLowerCase(),
    );
    if (exists) {
      setState(() => _error = '$name 已在目标进程名单中。');
      return;
    }

    if (status.targetProcesses.length >= 32) {
      setState(() => _error = '目标进程名单最多 32 项。');
      return;
    }

    final parsed = await _setOptions(
      {
        'targetProcesses': [...status.targetProcesses, name],
      },
      failureLabel: '添加目标进程失败',
    );
    if (parsed != null && mounted) {
      _processInput.clear();
      setState(() => _error = null);
    }
  }

  Future<void> _removeProcess(String name) async {
    final status = _status;
    if (status == null || _busy) return;

    final remaining = status.targetProcesses
        .where((item) => item.toLowerCase() != name.toLowerCase())
        .toList();
    if (remaining.isEmpty) {
      setState(() {
        _error = '至少保留一个目标进程；如需停止处理，请关闭“自动窗口化广播窗口”。';
      });
      return;
    }

    await _setOptions(
      {'targetProcesses': remaining},
      failureLabel: '移除目标进程失败',
    );
  }

  Future<void> _resetProcesses() async {
    if (_busy) return;
    await _setOptions(
      {'targetProcesses': _defaultProcesses},
      failureLabel: '恢复默认进程名单失败',
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '广播管理',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        const Text(
          '窗口级广播窗口处理（JiYuTrainer 安全子集）：不注入、不装驱动、不 Hook、不破解、不发包，只调整名单内进程的顶层窗口。',
          style: TextStyle(color: Colors.grey, fontSize: 14),
        ),
        const SizedBox(height: 18),
        const _WarningBanner(),
        const SizedBox(height: 16),
        if (_error != null) ...[
          _errorBox(),
          const SizedBox(height: 14),
        ],
        if (status == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Column(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text(
                    '正在读取广播处理状态…',
                    style: TextStyle(color: Colors.grey, fontSize: 12.5),
                  ),
                ],
              ),
            ),
          )
        else
          ..._buildContent(status),
      ],
    );
  }

  List<Widget> _buildContent(_BroadcastStatus status) {
    final widthValue =
        _draggingWidth ?? status.widthPercent.toDouble();
    final heightValue =
        _draggingHeight ?? status.heightPercent.toDouble();

    return [
      Row(
        children: [
          _metric(
            '自动处理',
            status.enabled ? '运行中' : '已关闭',
            Icons.auto_mode_rounded,
            status.enabled ? _danger : const Color(0xFF6B7280),
          ),
          const SizedBox(width: 12),
          _metric(
            '已接管窗口',
            status.windowCount.toString(),
            Icons.desktop_windows_rounded,
            _accent,
          ),
          const SizedBox(width: 12),
          _metric(
            '已窗口化 / 已隐藏',
            '${status.windowedCount} / ${status.hiddenCount}',
            Icons.crop_free_rounded,
            const Color(0xFF23865A),
          ),
          const SizedBox(width: 12),
          _metric(
            '最近错误',
            status.lastErrorCode == 0 ? '无' : '错误 ${status.lastErrorCode}',
            status.lastErrorCode == 0
                ? Icons.verified_outlined
                : Icons.error_outline_rounded,
            status.lastErrorCode == 0 ? const Color(0xFF23865A) : _danger,
          ),
        ],
      ),
      const SizedBox(height: 18),
      _controlCard(status, widthValue, heightValue),
      if (_busy)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: LinearProgressIndicator(minHeight: 2.5),
        ),
      const SizedBox(height: 22),
      Row(
        children: [
          const Expanded(
            child: Text(
              '已接管的窗口',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
          ),
          if (status.enabled)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF1F0),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFF5C2C0)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.warning_amber_rounded, size: 14, color: _danger),
                  SizedBox(width: 4),
                  Text(
                    '自动处理运行中',
                    style: TextStyle(
                      color: _danger,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      const SizedBox(height: 4),
      const Text(
        '下列窗口正被 ClassroomX 修改；关闭自动处理、更改名单或选项、退出程序时会自动还原。',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
      const SizedBox(height: 10),
      if (status.windows.isEmpty)
        _emptyState()
      else
        ...status.windows.map(_windowTile),
    ];
  }

  Widget _controlCard(
    _BroadcastStatus status,
    double widthValue,
    double heightValue,
  ) {
    final canRestore =
        !_busy && (status.enabled || status.windowCount > 0);

    return Card(
      color: Colors.white,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFFECEEF2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            secondary: Icon(
              Icons.auto_mode_rounded,
              color: status.enabled ? _danger : Colors.grey,
              size: 26,
            ),
            title: const Text(
              '自动窗口化广播窗口',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            subtitle: Text(
              status.enabled
                  ? '运行中：约每 0.4 秒复查一次并持续保持窗口状态；关闭开关或退出程序时会自动还原。'
                  : '已关闭（每次启动默认关闭）。开启前必须阅读并勾选确认警告。',
              style: const TextStyle(fontSize: 12),
            ),
            value: status.enabled,
            onChanged: _busy ? null : _toggleAuto,
          ),
          const Divider(height: 1),
          SwitchListTile(
            secondary: const Icon(
              Icons.visibility_off_outlined,
              color: _danger,
              size: 22,
            ),
            title: const Text(
              '隐藏“黑屏安静”窗口（BlackScreen Window）',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
            ),
            subtitle: const Text(
              '隐藏标题为 BlackScreen Window 的目标进程窗口；关闭该选项、关闭自动处理或退出程序时恢复显示。',
              style: TextStyle(fontSize: 11.5),
            ),
            value: status.hideBlackScreen,
            onChanged: _busy ? null : _setHideBlackScreen,
          ),
          SwitchListTile(
            secondary: const Icon(
              Icons.vertical_align_top_rounded,
              color: Color(0xFF596273),
              size: 22,
            ),
            title: const Text(
              '保持窗口置顶',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
            ),
            subtitle: const Text(
              '默认关闭：去掉广播窗口的置顶属性；开启后反而强制窗口始终位于其它普通窗口之上。',
              style: TextStyle(fontSize: 11.5),
            ),
            value: status.keepTopmost,
            onChanged: _busy ? null : _setKeepTopmost,
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '窗口尺寸（占所在显示器工作区的百分比，居中显示）',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 4),
                _sliderRow(
                  label: '宽度',
                  percent: widthValue,
                  onChanged: _busy ? null : _onWidthChanged,
                  onChangeEnd: _busy ? null : _onWidthChangeEnd,
                ),
                _sliderRow(
                  label: '高度',
                  percent: heightValue,
                  onChanged: _busy ? null : _onHeightChanged,
                  onChangeEnd: _busy ? null : _onHeightChangeEnd,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '目标进程名单',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 3),
                const Text(
                  '按可执行文件名匹配（不区分大小写，只填文件名、不含路径）。默认仅处理 StudentMain.exe 与 MasterHelper.exe。',
                  style: TextStyle(color: Colors.grey, fontSize: 11.5),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final name in status.targetProcesses)
                      InputChip(
                        label: Text(
                          name,
                          style: const TextStyle(fontSize: 12),
                        ),
                        onDeleted: _busy
                            ? null
                            : () => _removeProcess(name),
                        deleteButtonTooltipMessage: '移除 $name',
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _processInput,
                        enabled: !_busy,
                        onSubmitted: (_) => _addProcess(),
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: '添加目标进程（.exe）',
                          hintText: '例如 StudentMain.exe',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _addProcess,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('添加'),
                    ),
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: _busy ? null : _resetProcesses,
                      child: const Text('恢复默认'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '“立即还原全部窗口”会关闭自动处理，并把已接管的窗口恢复到接管前的样式、位置与可见性（已被关闭的窗口除外）。',
                    style: TextStyle(color: Colors.grey, fontSize: 11.5),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFB91C1C),
                    side: const BorderSide(color: Color(0xFFF2B8B5)),
                  ),
                  onPressed: canRestore ? _restoreAll : null,
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  label: const Text('立即还原全部窗口'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value, IconData icon, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFECEEF2)),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(color: Colors.grey, fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      value,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sliderRow({
    required String label,
    required double percent,
    required ValueChanged<double>? onChanged,
    required ValueChanged<double>? onChangeEnd,
  }) {
    final value = percent
        .clamp(_minPercent.toDouble(), _maxPercent.toDouble())
        .toDouble();
    return Row(
      children: [
        SizedBox(
          width: 40,
          child: Text(label, style: const TextStyle(fontSize: 12.5)),
        ),
        Expanded(
          child: Slider(
            min: _minPercent.toDouble(),
            max: _maxPercent.toDouble(),
            divisions: _maxPercent - _minPercent,
            value: value,
            label: '${value.round()}%',
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
        SizedBox(
          width: 46,
          child: Text(
            '${value.round()}%',
            textAlign: TextAlign.end,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _windowTile(_BroadcastWindowStatus w) {
    final (IconData icon, Color color, Color background) = switch (w.kind) {
      'blackscreen' => (
          Icons.visibility_off_outlined,
          const Color(0xFF7C3AED),
          const Color(0xFFF3E8FF),
        ),
      'fullscreen' => (
          Icons.fullscreen_rounded,
          const Color(0xFFB45309),
          const Color(0xFFFFF4CC),
        ),
      _ => (
          Icons.cast_rounded,
          _accent,
          const Color(0xFFE8F0FF),
        ),
    };

    final failed = w.errorCode != 0;
    final String statusLine;
    if (failed) {
      if (w.errorCode == 5) {
        statusLine = '处理失败：拒绝访问（错误 5），目标进程可能以更高权限运行，需要管理员身份。';
      } else {
        statusLine = '处理失败（错误 ${w.errorCode}），将在下一轮自动重试。';
      }
    } else if (w.action == 'hidden') {
      statusLine = '已隐藏；关闭该选项、关闭自动处理或退出时恢复显示。';
    } else {
      statusLine = '已窗口化并持续保持尺寸与样式。';
    }

    final handleHex = w.handle.toRadixString(16).toUpperCase();

    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 9),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(11),
        side: const BorderSide(color: Color(0xFFECEEF2)),
      ),
      child: ListTile(
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, color: color, size: 21),
        ),
        title: Text(
          w.title.isEmpty ? '（无标题窗口）' : w.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Text(
              '${w.processName} · PID ${w.processId} · HWND 0x$handleHex',
              style: const TextStyle(
                color: Color(0xFF596273),
                fontSize: 11,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              statusLine,
              style: TextStyle(
                color: failed ? Colors.red.shade700 : const Color(0xFF23865A),
                fontSize: 11.5,
                fontWeight: failed ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            _kindLabel(w.kind),
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  String _kindLabel(String kind) {
    return switch (kind) {
      'blackscreen' => '黑屏安静窗口',
      'fullscreen' => '全屏窗口',
      _ => '广播窗口',
    };
  }

  Widget _emptyState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 25, horizontal: 18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFECEEF2)),
      ),
      child: const Column(
        children: [
          Icon(Icons.desktop_windows_outlined, size: 30, color: Colors.grey),
          SizedBox(height: 9),
          Text('当前没有被接管的窗口', style: TextStyle(fontWeight: FontWeight.w600)),
          SizedBox(height: 5),
          Text(
            '开启自动处理后，名单内进程的广播 / 全屏 / 黑屏安静窗口会显示在这里；名单内进程没有这类窗口时此处保持为空。',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _errorBox() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF1F0),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: const Color(0xFFF5C2C0)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.error_outline_rounded, color: _danger, size: 18),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(
                color: Color(0xFFB42318),
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

int _asInt(dynamic value, int fallback) => value is int ? value : fallback;

String _asString(dynamic value) => value is String ? value : '';

class _BroadcastStatus {
  const _BroadcastStatus({
    required this.enabled,
    required this.hideBlackScreen,
    required this.keepTopmost,
    required this.widthPercent,
    required this.heightPercent,
    required this.targetProcesses,
    required this.windowCount,
    required this.windowedCount,
    required this.hiddenCount,
    required this.lastErrorCode,
    required this.windows,
  });

  factory _BroadcastStatus.fromMap(Map<dynamic, dynamic> map) {
    final windows = <_BroadcastWindowStatus>[];
    final rawWindows = map['windows'];
    if (rawWindows is List) {
      for (final item in rawWindows) {
        if (item is Map) {
          windows.add(_BroadcastWindowStatus.fromMap(item));
        }
      }
    }

    final processes = <String>[];
    final rawProcesses = map['targetProcesses'];
    if (rawProcesses is List) {
      for (final item in rawProcesses) {
        if (item is String && item.isNotEmpty) {
          processes.add(item);
        }
      }
    }

    return _BroadcastStatus(
      enabled: map['enabled'] == true,
      hideBlackScreen: map['hideBlackScreen'] != false,
      keepTopmost: map['keepTopmost'] == true,
      widthPercent: _asInt(map['widthPercent'], 72),
      heightPercent: _asInt(map['heightPercent'], 78),
      targetProcesses: processes,
      windowCount: _asInt(map['windowCount'], 0),
      windowedCount: _asInt(map['windowedCount'], 0),
      hiddenCount: _asInt(map['hiddenCount'], 0),
      lastErrorCode: _asInt(map['lastErrorCode'], 0),
      windows: windows,
    );
  }

  final bool enabled;
  final bool hideBlackScreen;
  final bool keepTopmost;
  final int widthPercent;
  final int heightPercent;
  final List<String> targetProcesses;
  final int windowCount;
  final int windowedCount;
  final int hiddenCount;
  final int lastErrorCode;
  final List<_BroadcastWindowStatus> windows;
}

class _BroadcastWindowStatus {
  const _BroadcastWindowStatus({
    required this.handle,
    required this.processId,
    required this.processName,
    required this.title,
    required this.kind,
    required this.action,
    required this.managed,
    required this.errorCode,
  });

  factory _BroadcastWindowStatus.fromMap(Map<dynamic, dynamic> map) {
    return _BroadcastWindowStatus(
      handle: _asInt(map['handle'], 0),
      processId: _asInt(map['processId'], 0),
      processName: _asString(map['processName']),
      title: _asString(map['title']),
      kind: _asString(map['kind']),
      action: _asString(map['action']),
      managed: map['managed'] == true,
      errorCode: _asInt(map['errorCode'], 0),
    );
  }

  final int handle;
  final int processId;
  final String processName;
  final String title;
  final String kind;
  final String action;
  final bool managed;
  final int errorCode;
}

Widget _dialogSection(String title, String body) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 13,
            color: _dangerDark,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          body,
          style: const TextStyle(fontSize: 12.5, height: 1.5),
        ),
      ],
    ),
  );
}

/// 常驻顶部醒目警告横幅（不可关闭）。
class _WarningBanner extends StatelessWidget {
  const _WarningBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE57373), width: 1.6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.warning_amber_rounded,
              color: _danger,
              size: 34,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.report_problem_rounded, color: _danger, size: 18),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '警告：使用“广播管理”前必须阅读',
                        style: TextStyle(
                          color: _danger,
                          fontSize: 15.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const _BannerLine(
                  '仅做安全子集：',
                  '只对目标进程（默认 StudentMain.exe、MasterHelper.exe）的可见顶层窗口做窗口化、取消置顶或隐藏“BlackScreen Window”。不注入 DLL、不安装驱动、不 Hook API、不破解密码、不结束进程、不截获或发送网络数据包、不修改系统文件。',
                ),
                const _BannerLine(
                  '持续干预：',
                  '开启后约每 0.4 秒复查一次；广播程序若把窗口重新全屏或置顶，ClassroomX 会再次改回窗口状态，期间手动调整的位置也可能被拉回。全屏独占、自绘/驱动级广播、非主屏窗口可能无效。每次启动默认关闭；关闭开关、点击“立即还原全部窗口”或退出程序时会还原仍存在的窗口。',
                ),
                const _BannerLine(
                  '许可与后果：',
                  '请仅在教师或机房管理员明确许可、且符合学校纪律与软件许可协议的前提下使用。擅自绕过课堂广播可能违反校规、课程要求或软件许可，后果由使用者自行承担。目标进程以管理员身份运行时，需要同意 ClassroomX 以管理员身份重启（UAC）。',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BannerLine extends StatelessWidget {
  const _BannerLine(this.label, this.body);

  final String label;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text.rich(
        TextSpan(
          style: const TextStyle(
            color: _dangerDark,
            fontSize: 12.5,
            height: 1.5,
          ),
          children: [
            TextSpan(
              text: label,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            TextSpan(text: body),
          ],
        ),
      ),
    );
  }
}
