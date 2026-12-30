// MULTIMODAL CHAT: speech in, images in, and an honest answer when a model cannot do either.
// The decisions live here so they can be tested without a microphone or a camera.

enum SpeechEngine { cloud, speechRecognizer, vosk }

class SpeechChoice {
  final SpeechEngine engine;
  final String reason;
  const SpeechChoice(this.engine, this.reason);

  String get label => switch (engine) {
        SpeechEngine.cloud => 'Cloud hearing (needs internet)',
        SpeechEngine.speechRecognizer => 'Phone speech recognition',
        SpeechEngine.vosk => 'Offline Vosk',
      };
}

// Offline-first: if the owner asked for offline and Vosk is installed, use it. The phone's own
// recogniser is used when it exists and the phone is online. Cloud is the last resort, and only
// when the owner allows it.
class SpeechRouter {
  static SpeechChoice pick({
    required bool wantsOffline,
    required bool online,
    bool voskInstalled = false,
    bool phoneRecognizer = true,
    bool allowCloud = true,
  }) {
    if (wantsOffline) {
      if (voskInstalled) return const SpeechChoice(SpeechEngine.vosk, 'offline was requested and Vosk is installed');
      const missing = 'offline was requested but Vosk is not installed; install a Vosk model for reliable offline speech';
      if (phoneRecognizer) {
        return const SpeechChoice(SpeechEngine.speechRecognizer, '$missing (the phone recogniser is used for now)');
      }
      return const SpeechChoice(SpeechEngine.vosk, missing);
    }
    if (phoneRecognizer) return const SpeechChoice(SpeechEngine.speechRecognizer, 'the phone recogniser is available');
    if (online && allowCloud) return const SpeechChoice(SpeechEngine.cloud, 'no phone recogniser; cloud hearing is allowed and the phone is online');
    if (voskInstalled) return const SpeechChoice(SpeechEngine.vosk, 'no phone recogniser and no internet; using Vosk');
    return const SpeechChoice(SpeechEngine.speechRecognizer, 'nothing else is available; the phone recogniser is the only option');
  }
}

class VoskSetup {
  static const String folder = 'vosk';
  static const List<String> requiredFiles = ['model/am/final.mdl', 'model/conf/model.conf'];
  static const String instructions =
      'Offline speech needs a Vosk model in the app folder (Android/data/com.example.ai_coder/files/vosk/model). '
      'Download a small English model (about 40 MB) from alphacephei.com/vosk/models, unzip it, and copy the "model" folder there. '
      'Vision checks for the model files before it claims offline speech works.';

  static bool isReady(Iterable<String> presentFiles) {
    final set = presentFiles.map((f) => f.replaceAll('\\', '/').toLowerCase()).toSet();
    return requiredFiles.every((f) => set.contains(f.toLowerCase()));
  }
}

class AttachmentLimits {
  final int maxImages;
  final int maxImageBytes;
  final int maxFiles;
  final Set<String> allowedMime;
  const AttachmentLimits({
    this.maxImages = 4,
    this.maxImageBytes = 6 * 1024 * 1024,
    this.maxFiles = 6,
    this.allowedMime = const {'image/jpeg', 'image/png', 'image/webp', 'image/gif'},
  });

  static const AttachmentLimits standard = AttachmentLimits();
}

enum AttachmentKind { image, file }

class ChatAttachment {
  final AttachmentKind kind;
  final String name;
  final String mime;
  final int bytes;
  final String? base64Data; // only for images that are being sent
  final String? text; // for files that were unpacked to text

  const ChatAttachment({
    required this.kind,
    required this.name,
    this.mime = '',
    this.bytes = 0,
    this.base64Data,
    this.text,
  });

  bool get isImage => kind == AttachmentKind.image;
}

class AttachmentCheck {
  final bool ok;
  final String reason;
  const AttachmentCheck(this.ok, this.reason);
}

class Attachments {
  static AttachmentCheck check(List<ChatAttachment> list, {AttachmentLimits limits = AttachmentLimits.standard}) {
    final images = list.where((a) => a.isImage).length;
    if (images > limits.maxImages) return AttachmentCheck(false, 'too many images ($images); the limit is ${limits.maxImages}');
    if (list.length > limits.maxFiles + limits.maxImages) return AttachmentCheck(false, 'too many attachments (${list.length})');
    for (final a in list) {
      if (a.isImage) {
        if (a.mime.isNotEmpty && !limits.allowedMime.contains(a.mime.toLowerCase())) {
          return AttachmentCheck(false, '${a.name}: only JPEG, PNG, WEBP or GIF images are supported');
        }
        if (a.bytes > limits.maxImageBytes) {
          return AttachmentCheck(false, '${a.name} is too large (${(a.bytes / 1048576).toStringAsFixed(1)} MB); the limit is ${limits.maxImageBytes ~/ 1048576} MB');
        }
        if (a.base64Data == null || a.base64Data!.isEmpty) return AttachmentCheck(false, '${a.name}: the image data is empty');
      }
    }
    return const AttachmentCheck(true, '');
  }

  // OpenAI-compatible content parts. Images become data URLs, text files become text parts.
  static List<Map<String, dynamic>> contentParts(String prompt, List<ChatAttachment> list) {
    final parts = <Map<String, dynamic>>[
      if (prompt.trim().isNotEmpty) {'type': 'text', 'text': prompt},
    ];
    for (final a in list) {
      if (a.isImage && a.base64Data != null && a.base64Data!.isNotEmpty) {
        parts.add({
          'type': 'image_url',
          'image_url': {'url': 'data:${a.mime.isEmpty ? 'image/jpeg' : a.mime};base64,${a.base64Data}'},
        });
      } else if (!a.isImage && (a.text ?? '').isNotEmpty) {
        parts.add({'type': 'text', 'text': '[file ${a.name}]\n${a.text}'});
      }
    }
    return parts;
  }

  static String describe(List<ChatAttachment> list) {
    if (list.isEmpty) return 'no attachments';
    final images = list.where((a) => a.isImage).length;
    final files = list.length - images;
    return [if (images > 0) '$images image(s)', if (files > 0) '$files file(s)'].join(', ');
  }
}

// What a model can do with an image is a fact about that model, learned from its metadata or
// from a real failed attempt. "Unknown" is its own state: Vision does not assume it works.
enum ImageSupport { yes, no, unknown }

class VisionRegistry {
  final Map<String, ImageSupport> _byModel = {};

  ImageSupport support(String model) => _byModel[model] ?? ImageSupport.unknown;

  void set(String model, ImageSupport support) => _byModel[model] = support;

  // A provider error like "does not support image input" is real evidence; it is remembered.
  bool learnFromError(String model, String error) {
    final e = error.toLowerCase();
    final no = e.contains('does not support image') || e.contains('image input is not supported') || e.contains('vision is not supported') || e.contains('unsupported content type');
    if (no) {
      _byModel[model] = ImageSupport.no;
      return true;
    }
    return false;
  }

  Map<String, String> toJson() => {for (final e in _byModel.entries) e.key: e.value.name};

  static VisionRegistry fromJson(Map<String, dynamic> j) {
    final r = VisionRegistry();
    j.forEach((k, v) {
      final s = ImageSupport.values.firstWhere((x) => x.name == '$v', orElse: () => ImageSupport.unknown);
      r.set(k, s);
    });
    return r;
  }
}

enum FallbackPlan { sendWithImage, useVisionModel, sendTextOnly, askOwner }

class FallbackDecision {
  final FallbackPlan plan;
  final String message;
  const FallbackDecision(this.plan, this.message);
}

class Multimodal {
  // Decides what to do when the chosen model may not take an image. It never silently drops the
  // image: the owner is told what happened and which model would work.
  static FallbackDecision decide({
    required String model,
    required ImageSupport support,
    required bool hasImage,
    List<String> visionModels = const [],
    bool ownerAllowsTextOnly = true,
  }) {
    if (!hasImage) return const FallbackDecision(FallbackPlan.sendTextOnly, '');
    switch (support) {
      case ImageSupport.yes:
        return FallbackDecision(FallbackPlan.sendWithImage, '$model takes images');
      case ImageSupport.unknown:
        return FallbackDecision(FallbackPlan.sendWithImage, '$model has not been tested with images yet; Vision will try and report the real error');
      case ImageSupport.no:
        final alt = visionModels.where((m) => m != model).toList();
        if (alt.isNotEmpty) {
          return FallbackDecision(FallbackPlan.useVisionModel, '$model cannot read images; Vision will use ${alt.first} for the picture and pass the description on');
        }
        if (ownerAllowsTextOnly) {
          return FallbackDecision(FallbackPlan.sendTextOnly, '$model cannot read images and no vision model is available; the message will be sent without the picture');
        }
        return const FallbackDecision(FallbackPlan.askOwner, 'this model cannot read images; ask the owner whether to switch models');
    }
  }
}
