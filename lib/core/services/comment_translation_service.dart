import 'package:google_mlkit_language_id/google_mlkit_language_id.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

/// UI strings for the per-comment translation affordance and its settings
/// toggle, keyed by language code. Kept in code (instead of ARB/codegen)
/// like other feature-local strings in the app.
class CommentTranslationStrings {
  final String translateButton;
  final String showOriginal;
  final String translatedFrom;
  final String settingTitle;
  final String settingDescription;

  const CommentTranslationStrings({
    required this.translateButton,
    required this.showOriginal,
    required this.translatedFrom,
    required this.settingTitle,
    required this.settingDescription,
  });
}

const _enStrings = CommentTranslationStrings(
  translateButton: 'Translate',
  showOriginal: 'Show original',
  translatedFrom: 'Translated from',
  settingTitle: 'Translate comments',
  settingDescription:
      'Show a translate button on foreign-language comments (on-device ML Kit)',
);

const _stringsByLanguage = <String, CommentTranslationStrings>{
  'pt': CommentTranslationStrings(
    translateButton: 'Traduzir',
    showOriginal: 'Mostrar original',
    translatedFrom: 'Traduzido de',
    settingTitle: 'Traduzir comentários',
    settingDescription:
        'Mostrar botão de tradução em comentários em outro idioma (ML Kit no aparelho)',
  ),
  'es': CommentTranslationStrings(
    translateButton: 'Traducir',
    showOriginal: 'Mostrar original',
    translatedFrom: 'Traducido de',
    settingTitle: 'Traducir comentarios',
    settingDescription:
        'Mostrar un botón de traducción en comentarios en otro idioma (ML Kit en el dispositivo)',
  ),
  'fr': CommentTranslationStrings(
    translateButton: 'Traduire',
    showOriginal: 'Afficher l’original',
    translatedFrom: 'Traduit de',
    settingTitle: 'Traduire les commentaires',
    settingDescription:
        'Afficher un bouton de traduction sur les commentaires en langue étrangère (ML Kit sur l’appareil)',
  ),
  'de': CommentTranslationStrings(
    translateButton: 'Übersetzen',
    showOriginal: 'Original anzeigen',
    translatedFrom: 'Übersetzt aus',
    settingTitle: 'Kommentare übersetzen',
    settingDescription:
        'Übersetzungsbutton bei fremdsprachigen Kommentaren anzeigen (ML Kit auf dem Gerät)',
  ),
  'it': CommentTranslationStrings(
    translateButton: 'Traduci',
    showOriginal: 'Mostra originale',
    translatedFrom: 'Tradotto da',
    settingTitle: 'Traduci i commenti',
    settingDescription:
        'Mostra un pulsante di traduzione sui commenti in altre lingue (ML Kit sul dispositivo)',
  ),
  'ru': CommentTranslationStrings(
    translateButton: 'Перевести',
    showOriginal: 'Показать оригинал',
    translatedFrom: 'Переведено с',
    settingTitle: 'Переводить комментарии',
    settingDescription:
        'Показывать кнопку перевода для комментариев на иностранных языках (ML Kit на устройстве)',
  ),
  'uk': CommentTranslationStrings(
    translateButton: 'Перекласти',
    showOriginal: 'Показати оригінал',
    translatedFrom: 'Перекладено з',
    settingTitle: 'Перекладати коментарі',
    settingDescription:
        'Показувати кнопку перекладу для коментарів іноземною мовою (ML Kit на пристрої)',
  ),
  'pl': CommentTranslationStrings(
    translateButton: 'Przetłumacz',
    showOriginal: 'Pokaż oryginał',
    translatedFrom: 'Przetłumaczono z',
    settingTitle: 'Tłumacz komentarze',
    settingDescription:
        'Wyświetlaj przycisk tłumaczenia przy komentarzach w obcych językach (ML Kit na urządzeniu)',
  ),
  'ar': CommentTranslationStrings(
    translateButton: 'ترجمة',
    showOriginal: 'عرض الأصل',
    translatedFrom: 'تُرجم من',
    settingTitle: 'ترجمة التعليقات',
    settingDescription:
        'إظهار زر الترجمة للتعليقات بلغات أجنبية (ML Kit على الجهاز)',
  ),
  'ja': CommentTranslationStrings(
    translateButton: '翻訳',
    showOriginal: '原文を表示',
    translatedFrom: '翻訳元:',
    settingTitle: 'コメントを翻訳',
    settingDescription:
        '外国語のコメントに翻訳ボタンを表示します（端末上の ML Kit）',
  ),
  'ko': CommentTranslationStrings(
    translateButton: '번역',
    showOriginal: '원본 표시',
    translatedFrom: '번역 출처:',
    settingTitle: '댓글 번역',
    settingDescription: '외국어 댓글에 번역 버튼 표시 (기기 내 ML Kit)',
  ),
  'zh': CommentTranslationStrings(
    translateButton: '翻译',
    showOriginal: '显示原文',
    translatedFrom: '译自',
    settingTitle: '翻译评论',
    settingDescription: '在外语评论上显示翻译按钮（设备端 ML Kit）',
  ),
};

CommentTranslationStrings commentTranslationStringsFor(String languageCode) =>
    _stringsByLanguage[languageCode.toLowerCase()] ?? _enStrings;

/// On-device comment translation via ML Kit: language identification plus
/// per-pair translation with on-demand model downloads. Text never leaves
/// the device. Translators are cached per language pair for the lifetime
/// of the app.
class CommentTranslationService {
  static final CommentTranslationService instance =
      CommentTranslationService._();

  CommentTranslationService._();

  LanguageIdentifier? _identifier;
  final _translators = <String, OnDeviceTranslator>{};

  TranslateLanguage? languageForCode(String code) {
    final normalized = code.toLowerCase();
    for (final language in TranslateLanguage.values) {
      if (language.bcpCode == normalized) return language;
    }
    return null;
  }

  /// The supported BCP-47 code for [code], or null when ML Kit translation
  /// does not cover that language.
  String? supportedCode(String code) => languageForCode(code)?.bcpCode;

  /// Returns the ML Kit BCP-47 code when [text] is confidently in a
  /// supported language, otherwise null.
  Future<String?> detectLanguage(String text) async {
    final code = await (_identifier ??=
            LanguageIdentifier(confidenceThreshold: 0.5))
        .identifyLanguage(text);
    if (code == 'und') return null;
    return languageForCode(code)?.bcpCode;
  }

  Future<String> translate(
      String text, String sourceCode, String targetCode) async {
    final source = languageForCode(sourceCode);
    final target = languageForCode(targetCode);
    if (source == null || target == null) {
      throw Exception('Unsupported translation pair: $sourceCode -> $targetCode');
    }
    final models = OnDeviceTranslatorModelManager();
    await models.downloadModel(source.bcpCode, isWifiRequired: false);
    await models.downloadModel(target.bcpCode, isWifiRequired: false);
    final key = '${source.bcpCode}->${target.bcpCode}';
    final translator = _translators.putIfAbsent(
      key,
      () => OnDeviceTranslator(sourceLanguage: source, targetLanguage: target),
    );
    return translator.translateText(text);
  }
}
