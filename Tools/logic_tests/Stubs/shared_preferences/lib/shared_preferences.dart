// Minimal in-memory stand-in so the real Guard code can run outside Flutter.
class SharedPreferences {
  static final SharedPreferences _i = SharedPreferences._();
  SharedPreferences._();
  final Map<String, Object> _m = {};
  static Future<SharedPreferences> getInstance() async => _i;
  String? getString(String k) => _m[k] as String?;
  int? getInt(String k) => _m[k] as int?;
  Future<bool> setString(String k, String v) async { _m[k] = v; return true; }
  Future<bool> setInt(String k, int v) async { _m[k] = v; return true; }
}
