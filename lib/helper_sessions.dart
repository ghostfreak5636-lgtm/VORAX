import 'helper_client.dart';

// THE LAPTOP HAS EIGHT SEATS.
// The helper allows eight sessions and keeps them until they are closed. The app used to open one per
// diagnostic run and per visit to the remote screen and never close any, so after a few tries the
// laptop answered 429 "session limit reached" and every later check failed for a reason that had
// nothing to do with the check. Sessions are now leased: taken, used, and given back. When the helper
// is already full, stale seats are cleared once and the lease is retried.
class HelperSessions {
  // Sessions this app is using right now. Tidy never closes these, so a running mission is safe.
  static final Set<String> _live = <String>{};

  static int get liveCount => _live.length;

  static Future<HelperSession> acquire(HelperClient client, String agent) async {
    try {
      final s = await client.createSession(agent);
      _live.add(s.id);
      return s;
    } on HelperException catch (e) {
      if (e.status != 429) rethrow;
      // The helper is full of sessions nobody is using. Clear them and try once more.
      final freed = await tidy(client);
      try {
        final s = await client.createSession(agent);
        _live.add(s.id);
        return s;
      } on HelperException catch (again) {
        if (again.status == 429) {
          throw HelperException(
            'the laptop helper is full: it allows 8 sessions and ${freed > 0 ? 'it would not free one' : 'no session could be closed'}'
            '${_live.isEmpty ? '' : ' (${_live.length} in use here)'}. Close Vision on the laptop and start the helper again.',
            429,
          );
        }
        rethrow;
      }
    }
  }

  static Future<void> release(HelperClient client, String id) async {
    if (id.isEmpty) return;
    _live.remove(id);
    try {
      await client.closeSession(id);
    } on HelperException {
      // A session that is already gone is not an error worth showing.
    }
  }

  // Closes every session this app is not using. Returns how many it closed.
  static Future<int> tidy(HelperClient client) async {
    List<HelperSession> all;
    try {
      all = await client.sessions();
    } on HelperException {
      // An older helper with no /sessions cannot be tidied; say nothing and move on.
      return 0;
    }
    var closed = 0;
    for (final s in all) {
      if (_live.contains(s.id)) continue;
      try {
        await client.closeSession(s.id);
        closed++;
      } on HelperException {
        // keep going: one stubborn session must not stop the rest
      }
    }
    return closed;
  }
}
