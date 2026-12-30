import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// THE LAPTOP YOU ALREADY PAIRED.
// Address and key are kept on this phone so the Laptop tab opens ready to connect instead of
// asking for a 24-character key every time. The key lives here and in the helper; it is never
// put in the audit log and never shown again in the UI once saved.

class HelperLink {
  final String address;
  final String key;
  final int lastOk;
  final String platform;
  final int protocol;

  const HelperLink({
    required this.address,
    required this.key,
    this.lastOk = 0,
    this.platform = '',
    this.protocol = 0,
  });

  bool get complete => address.trim().isNotEmpty && key.trim().length >= 12;

  Map<String, dynamic> toJson() => {
        'address': address,
        'key': key,
        'lastOk': lastOk,
        'platform': platform,
        'protocol': protocol,
      };

  static HelperLink? fromJson(Map<String, dynamic> j) {
    final address = (j['address'] ?? '').toString().trim();
    final key = (j['key'] ?? '').toString().trim();
    if (address.isEmpty || key.length < 12) return null;
    return HelperLink(
      address: address,
      key: key,
      lastOk: (j['lastOk'] as num?)?.toInt() ?? 0,
      platform: (j['platform'] ?? '').toString(),
      protocol: (j['protocol'] as num?)?.toInt() ?? 0,
    );
  }

  String get label {
    final host = Uri.tryParse(address)?.host ?? address;
    return host.isEmpty ? address : host;
  }
}

class HelperStore {
  static const String key = 'vision_helper_link_v1';

  static Future<HelperLink?> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(key);
      if (raw == null || raw.isEmpty) return null;
      return HelperLink.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(HelperLink link) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(key, jsonEncode(link.toJson()));
    } catch (_) {}
  }

  static Future<void> clear() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(key);
    } catch (_) {}
  }
}
