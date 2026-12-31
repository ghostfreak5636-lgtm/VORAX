// WHY THE PHONE CANNOT SEE THE LAPTOP.
// "the helper did not answer in 10s" is true and useless. The phone can work out most of the
// answer itself: which network it is on, and whether the laptop's address can possibly be on
// that same network. That is the difference between "check the firewall" and "you are on 4G".
import 'dart:io';

class NetworkVerdict {
  final String cause;
  final String action;
  final bool hopeless; // true when the address cannot be reached from here at all
  const NetworkVerdict(this.cause, this.action, {this.hopeless = false});
}

class NetworkDiagnosis {
  // RFC 1918 home networks.
  static bool isPrivate(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((x) => x == null)) return false;
    final a = p[0]!, b = p[1]!;
    return a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
  }

  // 100.64.0.0/10 is what a phone gets from the carrier, never a home LAN.
  static bool isCarrierGrade(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((x) => x == null)) return false;
    return p[0] == 100 && p[1]! >= 64 && p[1]! <= 127;
  }

  static bool isLoopback(String ip) => ip == 'localhost' || ip.startsWith('127.');

  static String subnet(String ip) {
    final p = ip.split('.');
    return p.length == 4 ? '${p[0]}.${p[1]}.${p[2]}' : ip;
  }

  // The addresses this phone actually has. dart:io needs no plugin for this.
  static Future<List<String>> phoneAddresses() async {
    try {
      final out = <String>[];
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false)) {
        for (final a in i.addresses) {
          if (!a.isLoopback) out.add(a.address);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static NetworkVerdict judge({required String host, required List<String> phone}) {
    if (isLoopback(host)) {
      return const NetworkVerdict('the address is the phone itself', 'Use the address the helper printed on the laptop, not 127.0.0.1.');
    }
    if (phone.isEmpty) {
      return const NetworkVerdict(
        'this phone has no network address at all',
        'Turn Wi-Fi on and join the same network as the laptop.',
        hopeless: true,
      );
    }
    final wifi = phone.where((a) => isPrivate(a) && !isCarrierGrade(a)).toList();
    if (isPrivate(host)) {
      if (wifi.isEmpty) {
        return const NetworkVerdict(
          'this phone is on mobile data, and the laptop is on a home network it cannot reach from there',
          'Join the laptop\'s Wi-Fi. Mobile data cannot see 192.168.x.x addresses on your home network.',
          hopeless: true,
        );
      }
      final same = wifi.where((a) => subnet(a) == subnet(host)).toList();
      if (same.isEmpty) {
        return NetworkVerdict(
          'the phone is on ${subnet(wifi.first)}.x and the laptop is on ${subnet(host)}.x, so they are on different networks',
          'One of them is on the wrong Wi-Fi (often a 5GHz/guest network or a hotspot). Join the same one as the laptop.',
        );
      }
      return NetworkVerdict(
        'the phone (${same.first}) and the laptop are on the same network, so the helper is not running or the firewall is blocking port 8799',
        'Start windows_helper.py on the laptop and allow python through the Windows firewall on the private network.',
      );
    }
    return const NetworkVerdict(
      'that is not a home network address, so it is not the one the helper printed',
      'Copy the address from the helper window: it looks like 192.168.x.x:8799.',
    );
  }

  static Future<NetworkVerdict> explain({required String host}) async =>
      judge(host: host, phone: await phoneAddresses());
}
