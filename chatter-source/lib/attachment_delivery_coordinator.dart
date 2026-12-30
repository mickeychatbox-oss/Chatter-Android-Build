/// Process-wide guard for attachment delivery operations.
///
/// Foreground Send, manual retry, and background recovery must share this
/// guard. A message ID may have only one upload/envelope-delivery owner at a
/// time. The guard is intentionally in-memory: persisted "sending" items are
/// recovered as queued only after a process restart.
class AttachmentDeliveryCoordinator {
  AttachmentDeliveryCoordinator._();

  static final Set<String> _activeMessageIds = <String>{};

  static bool tryAcquire(String messageId) {
    if (messageId.isEmpty) return false;
    return _activeMessageIds.add(messageId);
  }

  static void release(String messageId) {
    _activeMessageIds.remove(messageId);
  }

  static bool isActive(String messageId) =>
      _activeMessageIds.contains(messageId);
}
