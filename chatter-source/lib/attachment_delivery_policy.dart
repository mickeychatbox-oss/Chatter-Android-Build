/// State policy for durable Android attachment delivery.
///
/// A user pressing Send may retry failed work and recover stale in-flight
/// work. Background recovery retries queued work and stale in-flight work,
/// but leaves explicit failures under user control.
bool shouldRetryAndroidAttachmentOnSend(String? status) =>
    status == null || const {'queued', 'failed', 'sending'}.contains(status);

// A live sender owns the 'sending' state. Background recovery may only
// claim queued work; stale 'sending' work is reset during process startup.
bool shouldRetryAndroidAttachmentInBackground(String? status) =>
    status == 'queued';

Map<String, dynamic> incomingAttachmentPlaceholder(
  Map<String, dynamic> metadata,
  String messageId,
) {
  return <String, dynamic>{
    'id': metadata['attachment_id'] ?? messageId,
    'name': metadata['name'] as String? ?? 'Attachment',
    'size': (metadata['size'] as num?)?.toInt() ?? 0,
    'kind': metadata['media_kind'] as String? ?? 'file',
    'download_state': 'downloading',
    'cloud_metadata': Map<String, dynamic>.from(metadata),
  };
}
