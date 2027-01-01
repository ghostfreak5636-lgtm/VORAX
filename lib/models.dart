// Data classes shared by the chat screen, the bubble and the on-device models screen.

// "control": 'ai' = the app may use this provider as an automatic backup;
//            'ask' = the app asks first; 'local' = privacy mode, this provider is used alone and a failure
//            is never silently sent to another (cloud) provider.
class Provider {
  String name, url, key, model, control;
  bool visionCapable;
  DateTime? cooldownUntil;
  DateTime? lastUsed; // in-memory only, for the World view; not persisted, resets each app launch

  Provider(this.name, this.url, this.key, this.model, {this.control = 'ai', this.visionCapable = false});

  Map<String, dynamic> toJson() =>
      {'name': name, 'url': url, 'key': key, 'model': model, 'control': control, 'vision': visionCapable};

  factory Provider.fromJson(Map<String, dynamic> j) => Provider(
        (j['name'] ?? 'Provider').toString(),
        (j['url'] ?? '').toString(),
        (j['key'] ?? '').toString(),
        (j['model'] ?? '').toString(),
        control: (j['control'] ?? 'ai').toString(),
        visionCapable: j['vision'] == true,
      );

  bool get onCooldown => cooldownUntil != null && DateTime.now().isBefore(cooldownUntil!);

  // The built-in gateway serving the models that run inside this phone.
  bool get isOnDevice => url.contains(':8787') && (model == 'local' || model.startsWith('local/'));

  // The built-in gateway with the model "auto": it reads the question and picks FRIDAY, ULTRON, JARVIS or the strongest model.
  bool get isSmart => url.contains(':8787') && model == 'auto';

  // Anything on this phone or on the home network (Ollama, llama.cpp, LM Studio, the on-device models).
  bool get isLocal {
    final u = url.toLowerCase();
    return isOnDevice ||
        u.contains('127.0.0.1') ||
        u.contains('localhost') ||
        u.contains('://192.168.') ||
        u.contains('://10.') ||
        u.contains('://172.16.');
  }
}

class Msg {
  String role;
  String text;
  List<String> images;
  int imgCount; // images are not saved with the chat (they are huge); only how many there were
  bool cut = false;
  String shown = '';
  String via = ''; // which provider answered, shown under the reply
  String think = ''; // what the AI thought before answering (when it shares it)
  int vote = 0; // 1 = thumbs up, -1 = thumbs down
  String flag = ''; // set by the Truth Guard when the reply claims something that no tool result backs

  Msg(this.role, this.text, [List<String>? images, this.imgCount = 0]) : images = images ?? [];

  int get imageTotal => images.length > imgCount ? images.length : imgCount;

  // Pictures are left out on purpose: saving them made every message slower as the chat grew.
  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        'imgCount': imageTotal,
        'shown': shown,
        'via': via,
        'think': think,
        'vote': vote,
        'flag': flag,
      };

  factory Msg.fromJson(Map<String, dynamic> m) {
    final old = m['images'];
    final x = Msg(
      (m['role'] ?? 'user').toString(),
      (m['text'] ?? '').toString(),
      null,
      (m['imgCount'] is num) ? (m['imgCount'] as num).toInt() : (old is List ? old.length : 0),
    );
    x.shown = (m['shown'] ?? '').toString();
    x.via = (m['via'] ?? '').toString();
    x.think = (m['think'] ?? '').toString();
    x.vote = (m['vote'] is num) ? (m['vote'] as num).toInt() : 0;
    x.flag = (m['flag'] ?? '').toString();
    return x;
  }
}

class Paste {
  String name;
  String text;
  Paste(this.name, this.text);
}

class Thread {
  String id, title, providerName;
  List<Msg> msgs;
  int updatedAt;
  Thread(this.id, this.title, this.providerName, this.msgs, {this.updatedAt = 0});

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'providerName': providerName,
        'updatedAt': updatedAt,
        'msgs': msgs.map((m) => m.toJson()).toList(),
      };

  factory Thread.fromJson(Map<String, dynamic> t) => Thread(
        (t['id'] ?? DateTime.now().millisecondsSinceEpoch.toString()).toString(),
        (t['title'] ?? 'New chat').toString(),
        (t['providerName'] ?? '').toString(),
        ((t['msgs'] as List?) ?? const []).map((m) => Msg.fromJson(Map<String, dynamic>.from(m as Map))).toList(),
        updatedAt: (t['updatedAt'] as num?)?.toInt() ?? 0,
      );

  // Most recently used first, the open chat always on top, and a chat that is already open does not
  // jump while it is being read. Ties keep the order they were saved in, so nothing shuffles.
  static List<Thread> ordered(List<Thread> threads, String? open) {
    final index = {for (var i = 0; i < threads.length; i++) threads[i].id: i};
    final out = List<Thread>.of(threads);
    out.sort((a, b) {
      if (a.id == open && b.id != open) return -1;
      if (b.id == open && a.id != open) return 1;
      final byTime = b.updatedAt.compareTo(a.updatedAt);
      if (byTime != 0) return byTime;
      return index[a.id]!.compareTo(index[b.id]!);
    });
    return out;
  }
}
