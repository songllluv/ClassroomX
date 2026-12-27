/// Snapshot of one running Windows process.
class ProcessInfo {
  const ProcessInfo({
    required this.pid,
    required this.name,
    required this.path,
    required this.memoryBytes,
    required this.isCurrent,
    required this.isProtected,
  });

  final int pid;
  final String name;
  final String path;
  final int memoryBytes;
  final bool isCurrent;
  final bool isProtected;

  bool get canTerminate => !isProtected && pid > 4;
  bool get canRunInSandbox => path.isNotEmpty;

  factory ProcessInfo.fromMap(Map<Object?, Object?> map) {
    return ProcessInfo(
      pid: (map['pid'] as num?)?.toInt() ?? 0,
      name: (map['name'] as String?) ?? '',
      path: (map['path'] as String?) ?? '',
      memoryBytes: (map['memoryBytes'] as num?)?.toInt() ?? 0,
      isCurrent: map['isCurrent'] == true,
      isProtected: map['isProtected'] == true,
    );
  }
}
