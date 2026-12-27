/// Error with a message that can be shown directly to the user.
class SandboxException implements Exception {
  const SandboxException(this.message);

  final String message;

  @override
  String toString() => message;
}
