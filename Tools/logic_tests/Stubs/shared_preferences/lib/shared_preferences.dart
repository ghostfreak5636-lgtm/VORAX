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
  bool? getBool(String k) => _m[k] as bool?;
  Future<bool> setBool(String k, bool v) async { _m[k] = v; return true; }
  double? getDouble(String k) => _m[k] as double?;
  Future<bool> setDouble(String k, double v) async { _m[k] = v; return true; }
  List<String>? getStringList(String k) => (_m[k] as List?)?.cast<String>();
  Future<bool> setStringList(String k, List<String> v) async { _m[k] = v; return true; }
  bool containsKey(String k) => _m.containsKey(k);
  Future<bool> remove(String k) async { _m.remove(k); return true; }
  Future<bool> clear() async { _m.clear(); return true; }
}
