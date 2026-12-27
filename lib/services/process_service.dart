import 'package:flutter/services.dart';

import '../models/process_info.dart';

/// Error with a message that can be shown directly to the user.
class ProcessActionException implements Exception {
  const ProcessActionException(this.message, {this.code, this.details});

  final String message;
  final String? code;
  final Object? details;

  @override
  String toString() => message;
}

/// Talks to the native `classroomx/process` channel for process listing and
/// termination.
class ProcessService {
  static const MethodChannel _channel = MethodChannel('classroomx/process');

  Future<List<ProcessInfo>> listProcesses() async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listProcesses');
      final processes = <ProcessInfo>[];
      if (raw != null) {
        for (final item in raw) {
          if (item is Map) {
            processes.add(ProcessInfo.fromMap(item));
          }
        }
      }
      processes.sort((a, b) {
        final byMemory = b.memoryBytes.compareTo(a.memoryBytes);
        if (byMemory != 0) return byMemory;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return processes;
    } on MissingPluginException {
      throw const ProcessActionException('进程管理组件不可用（原生模块未加载）。');
    } on PlatformException catch (e) {
      throw ProcessActionException(
        '读取进程列表失败${e.message == null ? '' : '：${e.message}'}。',
        code: e.code,
        details: e.details,
      );
    }
  }

  Future<void> terminateProcess(int pid) async {
    try {
      await _channel.invokeMethod<bool>('terminateProcess', pid);
    } on MissingPluginException {
      throw const ProcessActionException('进程管理组件不可用（原生模块未加载）。');
    } on PlatformException catch (e) {
      throw ProcessActionException(
        _describeTerminateError(e),
        code: e.code,
        details: e.details,
      );
    }
  }

  String _describeTerminateError(PlatformException e) {
    if (e.code == 'PROTECTED_PROCESS') {
      return '该进程是系统或 ClassroomX 自身的关键进程，不能结束。';
    }
    final details = e.details;
    final code = details is int ? details : null;
    switch (code) {
      case 5:
        return '权限不足：请以管理员身份运行 ClassroomX 后再结束该进程。';
      case 87:
      case 1168:
        return '进程已经退出或不存在。';
      default:
        return '结束进程失败${code == null ? '' : '（错误 $code）'}。';
    }
  }
}
