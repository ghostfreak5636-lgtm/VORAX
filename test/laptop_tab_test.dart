import 'dart:convert';
import 'dart:io';

import 'package:ai_coder/helper_store.dart';
import 'package:ai_coder/vision_helper_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The Laptop tab is where the owner hit three failures in a row, so it is built here on every
// run: once with nothing saved, once with a remembered laptop. A tab that throws while building
// must fail the tests, not the phone.
void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('the Laptop tab opens ready to connect', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(wrap(const LaptopTab()));
    await tester.pump();

    expect(find.text('Connect to the laptop'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.text('Forget this laptop'), findsNothing);
    expect(find.textContaining('Remembered on this phone'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a remembered laptop is filled in and can be forgotten', (tester) async {
    SharedPreferences.setMockInitialValues({
      HelperStore.key: jsonEncode({
        'address': 'http://192.168.0.33:8799',
        'key': 'abcdefghijklmnopqrstuvwx',
        'lastOk': 1700000000000,
        'platform': 'win32',
        'protocol': 2,
      }),
    });
    await tester.pumpWidget(wrap(const LaptopTab()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('192.168.0.33'), findsWidgets);
    expect(find.text('Forget this laptop'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // The exact failure the owner reported: https typed in front of a plain http helper used to end
  // in 'HandshakeException: WRONG_VERSION_NUMBER' and nothing else.
  testWidgets('https in front of a plain helper connects instead of dying', (tester) async {
    SharedPreferences.setMockInitialValues({});
    // flutter_test replaces HttpClient with a stub that answers 400, so real sockets need this.
    HttpOverrides.global = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      if (req.uri.path == '/capabilities') {
        res.statusCode = 200;
        res.write(jsonEncode({
          'ok': true,
          'protocol_version': 2,
          'features': ['session_scoped_requests', 'owner_approval'],
          'limitations': <String>[],
          'platform': 'win32',
        }));
      } else if (req.uri.path == '/sessions') {
        res.statusCode = 200;
        res.write(jsonEncode({'sessions': <Object>[]}));
      } else {
        res.statusCode = 404;
        res.write(jsonEncode({'error': 'not found'}));
      }
      await res.close();
    });
    addTearDown(() => server.close(force: true));

    await tester.pumpWidget(wrap(const LaptopTab()));
    await tester.pump();

    await tester.enterText(find.byType(TextField).first, 'https://127.0.0.1:${server.port}');
    await tester.enterText(find.byType(TextField).last, 'abcdefghijklmnopqrstuvwx');
    await tester.tap(find.text('Connect'));

    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
      if (find.textContaining('Connected to 127.0.0.1').evaluate().isNotEmpty) break;
    }

    expect(find.textContaining('Connected to 127.0.0.1'), findsOneWidget);
    expect(find.textContaining('plain http'), findsOneWidget);
    expect(find.textContaining('HandshakeException'), findsNothing);
    expect(find.text('Forget this laptop'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
