import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

// Talks to the Kotlin side of the app (the OMNILINK gateway runs there, in a background service).
class NativeBridge {
  static const _ch = MethodChannel('vorax/native');

  static Future<Map<String, dynamic>?> _map(String method) async {
    try {
      final r = await _ch.invokeMethod<Map>(method);
      return r == null ? null : Map<String, dynamic>.from(r);
    } catch (_) {
      return null;
    }
  }

  // baseUrl, apiKey (the app's own key for the gateway), adminToken
  static Future<Map<String, dynamic>?> appInfo() => _map('appInfo');

  // totalMb, availMb, freeStorageMb
  static Future<Map<String, dynamic>?> deviceInfo() => _map('deviceInfo');

  // Any native method with optional arguments; returns what the native side answered (or 'error: ...').
  static Future<dynamic> invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      return await _ch.invokeMethod(method, args);
    } catch (e) {
      return 'error: $e';
    }
  }

  static Future<void> call(String method) async {
    try {
      await _ch.invokeMethod(method);
    } catch (_) {}
  }
}

class GatewayException implements Exception {
  final String message;
  GatewayException(this.message);
  @override
  String toString() => message;
}

// The admin side of the gateway (on-device models, downloads, settings).
class Gateway {
  final String root; // http://127.0.0.1:8787
  final String admin;
  final String apiKey;
  Gateway(this.root, this.admin, [this.apiKey = '']);

  static Future<Gateway?> connect() async {
    final i = await NativeBridge.appInfo();
    if (i == null) return null;
    final base = (i['baseUrl'] ?? 'http://127.0.0.1:8787/v1').toString().replaceAll(RegExp(r'/v1/?$'), '');
    return Gateway(base, (i['adminToken'] ?? '').toString(), (i['apiKey'] ?? '').toString());
  }

  Map<String, String> get _h => {'Content-Type': 'application/json', 'Authorization': 'Bearer $admin'};

  dynamic _decode(http.Response r) {
    dynamic j;
    try {
      j = jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      j = null;
    }
    if (r.statusCode >= 400) {
      String msg = 'Error ${r.statusCode}';
      if (j is Map && j['error'] is Map && j['error']['message'] != null) msg = j['error']['message'].toString();
      throw GatewayException(msg);
    }
    return j;
  }

  Future<Map<String, dynamic>> get(String path) async {
    final r = await http.get(Uri.parse('$root$path'), headers: _h).timeout(const Duration(seconds: 15));
    return Map<String, dynamic>.from(_decode(r) as Map);
  }

  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body, {int seconds = 20}) async {
    final r = await http
        .post(Uri.parse('$root$path'), headers: _h, body: jsonEncode(body))
        .timeout(Duration(seconds: seconds));
    return Map<String, dynamic>.from(_decode(r) as Map);
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final r = await http.delete(Uri.parse('$root$path'), headers: _h).timeout(const Duration(seconds: 20));
    return Map<String, dynamic>.from(_decode(r) as Map);
  }
}
