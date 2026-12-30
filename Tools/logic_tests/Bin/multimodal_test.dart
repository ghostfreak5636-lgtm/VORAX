import 'harness.dart';
import '../lib/multimodal.dart';

Future<void> run(Harness h) async {
  h.group('Multimodal: speech engines, images, honest fallbacks');

  // ---------------------------------------------------------------- speech
  h.t('offline + Vosk installed uses Vosk',
      SpeechRouter.pick(wantsOffline: true, online: false, voskInstalled: true).engine == SpeechEngine.vosk);
  h.t('offline without Vosk says so plainly',
      SpeechRouter.pick(wantsOffline: true, online: false, voskInstalled: false).reason.contains('not installed'));
  h.t('online uses the phone recogniser when it exists',
      SpeechRouter.pick(wantsOffline: false, online: true).engine == SpeechEngine.speechRecognizer);
  h.t('no phone recogniser online falls back to cloud hearing',
      SpeechRouter.pick(wantsOffline: false, online: true, phoneRecognizer: false).engine == SpeechEngine.cloud);
  h.t('no phone recogniser and no internet uses Vosk when installed',
      SpeechRouter.pick(wantsOffline: false, online: false, phoneRecognizer: false, voskInstalled: true).engine == SpeechEngine.vosk);
  h.t('cloud hearing is never used when the owner forbids it',
      SpeechRouter.pick(wantsOffline: false, online: true, phoneRecognizer: false, allowCloud: false).engine != SpeechEngine.cloud);
  h.t('the choice explains itself', SpeechRouter.pick(wantsOffline: false, online: true).label.contains('Phone'));

  h.t('Vosk is not ready without its model files', !VoskSetup.isReady(['vosk/README.txt']));
  h.t('Vosk is ready when the model files are there', VoskSetup.isReady(['model/am/final.mdl', 'model/conf/model.conf']));
  h.t('the Vosk instructions name the folder and the size', VoskSetup.instructions.contains('vosk/model') && VoskSetup.instructions.contains('MB'));

  // ---------------------------------------------------------------- attachments
  ChatAttachment img(String name, {String mime = 'image/jpeg', int bytes = 1000, String? data = 'AAAA'}) =>
      ChatAttachment(kind: AttachmentKind.image, name: name, mime: mime, bytes: bytes, base64Data: data);
  ChatAttachment doc(String name, {String text = 'hello'}) => ChatAttachment(kind: AttachmentKind.file, name: name, text: text);

  h.t('a normal image is accepted', Attachments.check([img('a.jpg')]).ok);
  h.t('too many images are refused', !Attachments.check([for (var i = 0; i < 5; i++) img('$i.jpg')]).ok);
  h.t('an unsupported image type is refused', !Attachments.check([img('a.bmp', mime: 'image/bmp')]).ok);
  h.t('an oversized image is refused', !Attachments.check([img('a.jpg', bytes: 7 * 1024 * 1024)]).ok);
  h.t('an empty image is refused', !Attachments.check([img('a.jpg', data: '')]).ok);
  h.t('text files and images can be mixed', Attachments.check([img('a.jpg'), doc('notes.txt')]).ok);

  final parts = Attachments.contentParts('what is this?', [img('a.png', mime: 'image/png'), doc('n.txt', text: 'file body')]);
  h.t('the prompt becomes a text part', parts.first['type'] == 'text' && parts.first['text'] == 'what is this?');
  h.t('an image becomes an image_url data part',
      parts.any((p) => p['type'] == 'image_url' && '${p['image_url']['url']}'.startsWith('data:image/png;base64,')));
  h.t('a text file becomes a text part', parts.any((p) => p['type'] == 'text' && '${p['text']}'.contains('file body')));
  h.t('attachments are described for the log', Attachments.describe([img('a.jpg'), doc('b.txt')]) == '1 image(s), 1 file(s)');

  // ---------------------------------------------------------------- vision capability
  final reg = VisionRegistry();
  h.t('an untested model is unknown, not assumed', reg.support('local/qwen3') == ImageSupport.unknown);
  h.t('a provider error is learned as "no images"', reg.learnFromError('gemma-1b', 'This model does not support image input') && reg.support('gemma-1b') == ImageSupport.no);
  h.t('an unrelated error teaches nothing', !reg.learnFromError('gemma-1b', 'HTTP 500 server error') && reg.support('gemma-1b') == ImageSupport.no);
  final round = VisionRegistry.fromJson(reg.toJson());
  h.t('learned capability survives a save', round.support('gemma-1b') == ImageSupport.no);

  // ---------------------------------------------------------------- fallbacks
  final yes = Multimodal.decide(model: 'a', support: ImageSupport.yes, hasImage: true);
  h.t('a vision model gets the image', yes.plan == FallbackPlan.sendWithImage);
  final unknown = Multimodal.decide(model: 'b', support: ImageSupport.unknown, hasImage: true);
  h.t('an untested model is tried, with an honest note', unknown.plan == FallbackPlan.sendWithImage && unknown.message.contains('not been tested'));
  final noAlt = Multimodal.decide(model: 'c', support: ImageSupport.no, hasImage: true, visionModels: ['vision-pro']);
  h.t('a text-only model hands the picture to a vision model', noAlt.plan == FallbackPlan.useVisionModel && noAlt.message.contains('vision-pro'));
  final noAltNone = Multimodal.decide(model: 'c', support: ImageSupport.no, hasImage: true);
  h.t('without any vision model the owner is told the picture is dropped', noAltNone.plan == FallbackPlan.sendTextOnly && noAltNone.message.contains('without the picture'));
  final ask = Multimodal.decide(model: 'c', support: ImageSupport.no, hasImage: true, ownerAllowsTextOnly: false);
  h.t('Vision asks instead of guessing when it may not drop the image', ask.plan == FallbackPlan.askOwner);
  h.t('no image means nothing to decide', Multimodal.decide(model: 'c', support: ImageSupport.no, hasImage: false).plan == FallbackPlan.sendTextOnly);
}
