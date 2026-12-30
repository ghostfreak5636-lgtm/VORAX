import 'package:flutter/material.dart';

import 'native_bridge.dart';

// Small shared pieces for the Vision Centre screens. No logic here: just the look, and the one
// helper that finds the OMNILINK agent endpoint.

class AgentEndpoint {
  final String base;
  final String key;
  const AgentEndpoint(this.base, this.key);
}

Future<AgentEndpoint?> agentEndpoint() async {
  final i = await NativeBridge.appInfo();
  if (i == null) return null;
  final b = (i['baseUrl'] ?? '').toString().replaceAll(RegExp(r'/v1/?$'), '').replaceAll(RegExp(r'/+$'), '');
  if (b.isEmpty) return null;
  return AgentEndpoint(b, (i['apiKey'] ?? '').toString());
}

String clockTime(int ms) {
  if (ms <= 0) return 'never';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int x) => x.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
}

Widget visionSection(BuildContext context, String title, {required List<Widget> children, String? note, Widget? trailing}) {
  final t = Theme.of(context);
  return Card(
    margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text(title, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
            if (trailing != null) trailing,
          ]),
          if (note != null) ...[
            const SizedBox(height: 4),
            Text(note, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );
}

Widget visionLine(BuildContext context, String label, String value, {Color? color}) {
  final t = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 96, child: Text(label, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant))),
        Expanded(child: Text(value, style: t.textTheme.bodyMedium?.copyWith(color: color))),
      ],
    ),
  );
}

Widget visionChip(BuildContext context, String label, {Color? color, IconData? icon}) {
  final t = Theme.of(context);
  final c = color ?? t.colorScheme.primary;
  return Container(
    margin: const EdgeInsets.only(right: 6, bottom: 6),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20), border: Border.all(color: c.withValues(alpha: 0.35))),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[Icon(icon, size: 13, color: c), const SizedBox(width: 4)],
      Text(label, style: t.textTheme.labelSmall?.copyWith(color: c, fontWeight: FontWeight.w600)),
    ]),
  );
}

Widget visionEmpty(BuildContext context, String text) {
  final t = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 12),
    child: Text(text, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
  );
}

Future<void> showVisionText(BuildContext context, String title, String body) {
  return showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(child: SelectableText(body)),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
    ),
  );
}

Future<String?> showVisionPrompt(BuildContext context, String title, String initial) async {
  final ctl = TextEditingController(text: initial);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Name')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('OK')),
      ],
    ),
  );
  final text = ctl.text;
  ctl.dispose();
  return ok == true ? text : null;
}

Future<String?> showVisionTextInput(BuildContext context, String title, String initial) async {
  final ctl = TextEditingController(text: initial);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: double.maxFinite,
        child: TextField(controller: ctl, minLines: 8, maxLines: 20, autofocus: true, style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
      ],
    ),
  );
  final text = ctl.text;
  ctl.dispose();
  return ok == true ? text : null;
}
