import 'dart:io' as io;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

import 'multimodal.dart';
import 'vision_ui.dart';

// MULTIMODAL: hearing, pictures, and an honest answer when a model cannot do either.
// Everything here is a decision the app really makes, shown so the owner can see why
// voice or an image did not work, instead of guessing.

class MultimodalTab extends StatefulWidget {
  const MultimodalTab({super.key});
  @override
  State<MultimodalTab> createState() => _MultimodalTabState();
}

class _MultimodalTabState extends State<MultimodalTab> with AutomaticKeepAliveClientMixin {
  bool wantsOffline = false;
  bool online = true;
  bool phoneRecognizer = true;
  bool allowCloud = true;
  bool voskInstalled = false;
  String voskWhere = '';
  Map<String, String> visionSupport = {};

  static const String visionKey = 'vision_image_support_v1';

  static const List<String> voskDirs = [
    '/storage/emulated/0/Android/data/com.example.ai_coder/files/vosk',
    '/storage/emulated/0/VORAX/vosk',
  ];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    var installed = false;
    var where = '';
    for (final dir in voskDirs) {
      try {
        final d = io.Directory(dir);
        if (!d.existsSync()) continue;
        final found = <String>[];
        for (final e in d.listSync(recursive: true)) {
          final path = e.path.replaceAll('\\', '/');
          final i = path.indexOf('/vosk/');
          if (i >= 0) found.add(path.substring(i + 6));
        }
        if (VoskSetup.isReady(found)) {
          installed = true;
          where = dir;
          break;
        }
      } catch (_) {
        // a folder we cannot read is simply not a Vosk install
      }
    }
    var support = <String, String>{};
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(visionKey);
      if (raw != null && raw.isNotEmpty) {
        support = Map<String, String>.from(jsonDecode(raw) as Map);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      voskInstalled = installed;
      voskWhere = where;
      visionSupport = support;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final choice = SpeechRouter.pick(
      wantsOffline: wantsOffline,
      online: online,
      voskInstalled: voskInstalled,
      phoneRecognizer: phoneRecognizer,
      allowCloud: allowCloud,
    );
    const limits = AttachmentLimits.standard;
    final t = Theme.of(context);
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      visionSection(context, 'Hearing', note: 'Which engine speaks for you is decided by these facts, not by hope.', children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: wantsOffline,
          title: const Text('Work offline'),
          subtitle: const Text('No audio leaves the phone, even when the internet is on'),
          onChanged: (v) => setState(() => wantsOffline = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: online,
          title: const Text('Phone is online'),
          onChanged: (v) => setState(() => online = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: phoneRecognizer,
          title: const Text('Phone speech recognition exists'),
          onChanged: (v) => setState(() => phoneRecognizer = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: allowCloud,
          title: const Text('Cloud hearing is allowed'),
          onChanged: (v) => setState(() => allowCloud = v),
        ),
        const SizedBox(height: 4),
        Wrap(children: [
          visionChip(context, choice.label, icon: Icons.mic, color: t.colorScheme.primary),
          visionChip(context, voskInstalled ? 'Vosk model found' : 'No Vosk model', icon: Icons.offline_bolt_outlined, color: voskInstalled ? t.colorScheme.primary : t.colorScheme.tertiary),
        ]),
        const SizedBox(height: 4),
        Text(choice.reason, style: t.textTheme.bodySmall),
      ]),
      visionSection(context, 'Offline speech model', trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _check), children: [
        if (voskInstalled)
          visionLine(context, 'Found in', voskWhere)
        else ...[
          Text(VoskSetup.instructions, style: t.textTheme.bodySmall),
          const SizedBox(height: 6),
          Text('Checked: ${voskDirs.join('  ·  ')}', style: t.textTheme.labelSmall),
          const SizedBox(height: 6),
          Text('Needs: ${VoskSetup.requiredFiles.join(', ')}', style: t.textTheme.labelSmall),
        ],
      ]),
      visionSection(context, 'Pictures and files', note: 'What the chat accepts before it sends anything.', children: [
        visionLine(context, 'Images', '${limits.maxImages} per message, up to ${(limits.maxImageBytes / 1048576).toStringAsFixed(0)} MB each'),
        visionLine(context, 'Files', '${limits.maxFiles} per message'),
        visionLine(context, 'Types', limits.allowedMime.join(', ')),
      ]),
      visionSection(context, 'Which models can see', note: 'Learned from real provider errors. Unknown means untested, not "yes".', children: [
        if (visionSupport.isEmpty) visionEmpty(context, 'Nothing learned yet. The first image that a model rejects is remembered here.'),
        for (final e in visionSupport.entries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              e.value == 'yes' ? Icons.visibility : (e.value == 'no' ? Icons.visibility_off : Icons.help_outline),
              size: 18,
            ),
            title: Text(e.key),
            subtitle: Text(e.value == 'yes' ? 'accepted an image' : (e.value == 'no' ? 'refused an image' : 'unknown')),
          ),
      ]),
    ]);
  }
}
