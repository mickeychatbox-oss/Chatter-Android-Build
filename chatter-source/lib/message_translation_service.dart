import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

class MessageTranslation {
  const MessageTranslation({required this.text, required this.sourceLanguage});
  final String text;
  final String sourceLanguage;
}

class MessageTranslationService {
  MessageTranslationService._();
  static final MessageTranslationService instance = MessageTranslationService._();

  final LanguageIdentifier _identifier = LanguageIdentifier(confidenceThreshold: 0.45);
  final Map<String, OnDeviceTranslator> _translators = {};

  static const Map<String, String> _labels = {
    'af':'Afrikaans','ar':'Arabic','be':'Belarusian','bg':'Bulgarian','bn':'Bengali',
    'ca':'Catalan','cs':'Czech','cy':'Welsh','da':'Danish','de':'German','el':'Greek',
    'en':'English','es':'Spanish','et':'Estonian','fa':'Persian','fi':'Finnish',
    'fr':'French','ga':'Irish','gl':'Galician','gu':'Gujarati','he':'Hebrew',
    'hi':'Hindi','hr':'Croatian','ht':'Haitian Creole','hu':'Hungarian','id':'Indonesian',
    'is':'Icelandic','it':'Italian','ja':'Japanese','ka':'Georgian','kn':'Kannada',
    'ko':'Korean','lt':'Lithuanian','lv':'Latvian','mk':'Macedonian','mr':'Marathi',
    'ms':'Malay','mt':'Maltese','nl':'Dutch','no':'Norwegian','pl':'Polish',
    'pt':'Portuguese','ro':'Romanian','ru':'Russian','sk':'Slovak','sl':'Slovenian',
    'sq':'Albanian','sv':'Swedish','sw':'Swahili','ta':'Tamil','te':'Telugu',
    'th':'Thai','tl':'Tagalog','tr':'Turkish','uk':'Ukrainian','ur':'Urdu',
    'vi':'Vietnamese','zh':'Chinese',
  };

  Future<MessageTranslation?> translate(String text, String targetCode) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed.length < 2) return null;
    final sourceCode = await _identifier.identifyLanguage(trimmed);
    if (sourceCode == 'und' || sourceCode == targetCode) return null;
    final sources = TranslateLanguage.values.where((item) => item.bcpCode == sourceCode).toList();
    final targets = TranslateLanguage.values.where((item) => item.bcpCode == targetCode).toList();
    if (sources.isEmpty || targets.isEmpty) return null;
    final source = sources.first;
    final target = targets.first;
    final key = '$sourceCode-$targetCode';
    final translator = _translators.putIfAbsent(
      key,
      () => OnDeviceTranslator(sourceLanguage: source, targetLanguage: target),
    );
    final translated = await translator.translateText(trimmed);
    if (translated.trim().isEmpty || translated.trim() == trimmed) return null;
    return MessageTranslation(
      text: translated,
      sourceLanguage: _labels[sourceCode] ?? sourceCode,
    );
  }

  Future<void> close() async {
    await _identifier.close();
    for (final translator in _translators.values) {
      await translator.close();
    }
    _translators.clear();
  }
}
