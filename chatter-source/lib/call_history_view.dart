import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Shared call-history surface for the home Calls tab and conversation timelines.
class CallHistoryView extends StatelessWidget {
  const CallHistoryView({
    super.key,
    required this.client,
    required this.userId,
    required this.contactNames,
    this.peerId,
    this.compact = false,
    this.missedOnly = false,
  });

  final SupabaseClient? client;
  final String? userId;
  final Map<String, String> contactNames;
  final String? peerId;
  final bool compact;
  final bool missedOnly;

  String _duration(Map<String, dynamic> row, Map<String, dynamic> room) {
    final joined = DateTime.tryParse(row['connected_at']?.toString() ?? '');
    if (joined == null) return '';
    final end = DateTime.tryParse(row['left_at']?.toString() ?? '') ??
        DateTime.tryParse(room['ended_at']?.toString() ?? '') ??
        (room['status'] == 'active' ? DateTime.now() : joined);
    final seconds = end.difference(joined).inSeconds.clamp(0, 864000);
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;
    return hours > 0
        ? '${hours}:${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}'
        : '${minutes}:${secs.toString().padLeft(2, '0')}';
  }

  String _status(Map<String, dynamic> row, Map<String, dynamic> room, String id) {
    final joined = row['joined_at'] != null;
    final connected = row['connected_at'] != null;
    final outgoing = room['created_by'] == id;
    if (room['ended_reason'] == 'declined') return 'Declined';
    if (room['ended_reason'] == 'no_answer') return outgoing ? 'No answer' : 'Missed call';
    if (room['status'] == 'ringing') return outgoing ? 'Calling' : 'Incoming';
    if (!joined) return outgoing ? 'No answer' : 'Missed call';
    if (row['left_at'] != null) return 'Completed';
    if (room['status'] == 'active') return connected ? 'Ongoing' : 'Connecting';
    return 'Completed';
  }

  @override
  Widget build(BuildContext context) {
    final db = client;
    final id = userId;
    if (db == null || id == null) {
      return const Center(child: Text('Sign in to view call history.'));
    }
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: db.from('call_participants')
          .select('joined_at,connected_at,left_at,user_id,call_rooms!inner(id,media_type,status,created_at,ended_at,ended_reason,created_by,direct_peer_id,group_id)')
          .eq('user_id', id)
          .order('joined_at', ascending: false, nullsFirst: false)
          .limit(100)
          .then((rows) => rows.map((row) => Map<String, dynamic>.from(row)).where((row) {
            if (peerId == null) return true;
            final room = Map<String, dynamic>.from(row['call_rooms'] as Map);
            return room['direct_peer_id'] == peerId || room['created_by'] == peerId;
          }).toList()),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return const Center(child: Text('Call history could not be loaded. Check your connection and try again.'));
        }
        final rows = List<Map<String, dynamic>>.from(snapshot.data ?? const <Map<String, dynamic>>[]);
        rows.sort((a, b) {
          final ar = Map<String, dynamic>.from(a['call_rooms'] as Map);
          final br = Map<String, dynamic>.from(b['call_rooms'] as Map);
          return (br['created_at']?.toString() ?? '').compareTo(ar['created_at']?.toString() ?? '');
        });
        final filtered = missedOnly
            ? rows.where((row) {
                final room = Map<String, dynamic>.from(row['call_rooms'] as Map);
                return _status(row, room, id) == 'Missed call';
              }).toList()
            : rows;
        final visible = compact ? filtered.take(5).toList() : filtered;
        if (visible.isEmpty) {
          return compact
              ? const SizedBox.shrink()
              : const Center(child: Text('No calls yet. Your incoming and outgoing calls will appear here.'));
        }
        final list = ListView.separated(
          shrinkWrap: compact,
          physics: compact ? const NeverScrollableScrollPhysics() : null,
          padding: compact ? const EdgeInsets.symmetric(horizontal: 12, vertical: 4) : const EdgeInsets.all(12),
          itemCount: visible.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final row = visible[index];
            final room = Map<String, dynamic>.from(row['call_rooms'] as Map);
            final outgoing = room['created_by'] == id;
            final peer = outgoing ? room['direct_peer_id']?.toString() : room['created_by']?.toString();
            final name = room['group_id'] != null ? 'Group call' : (contactNames[peer] ?? 'Contact');
            final video = room['media_type'] == 'video';
            final status = _status(row, room, id);
            final duration = _duration(row, room);
            final rawDate = room['created_at']?.toString();
            final date = rawDate == null ? '' : (DateTime.tryParse(rawDate)?.toLocal().toString() ?? rawDate);
            final missed = status == 'Missed call';
            final icon = missed ? Icons.call_missed : (video ? Icons.videocam_outlined : Icons.call_outlined);
            final detail = [outgoing ? 'Outgoing' : 'Incoming', status, if (duration.isNotEmpty) duration, date]
                .where((value) => value.isNotEmpty).join(' • ');
            return ListTile(
              dense: compact,
              contentPadding: EdgeInsets.symmetric(horizontal: compact ? 4 : 12, vertical: compact ? 0 : 3),
              leading: CircleAvatar(child: Icon(icon, color: missed ? Theme.of(context).colorScheme.error : null)),
              title: Text('$name · ${video ? 'Video' : 'Audio'} call'),
              subtitle: Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: outgoing ? const Icon(Icons.call_made, size: 18) : const Icon(Icons.call_received, size: 18),
            );
          },
        );
        return compact
            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text(missedOnly ? 'Missed calls' : 'Recent calls', style: const TextStyle(fontWeight: FontWeight.w700))),
                SizedBox(height: visible.length * 66.0, child: list),
              ])
            : list;
      },
    );
  }
}
