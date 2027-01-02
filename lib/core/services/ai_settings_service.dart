import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A preset for an OpenAI-compatible provider. Every preset speaks the same
/// `POST /chat/completions` API, so one client covers all of them.
class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.modelHint,
    this.keyPage,
  });

  final String id;
  final String label;
  final String baseUrl;
  final String modelHint;
  final String? keyPage;
}

const List<AiProviderPreset> kAiProviderPresets = [
  AiProviderPreset(
    id: 'openrouter',
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    modelHint: 'ex.: openai/gpt-4o-mini',
    keyPage: 'https://openrouter.ai/keys',
  ),
  AiProviderPreset(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    modelHint: 'ex.: gpt-4o-mini',
    keyPage: 'https://platform.openai.com/api-keys',
  ),
  AiProviderPreset(
    id: 'groq',
    label: 'Groq',
    baseUrl: 'https://api.groq.com/openai/v1',
    modelHint: 'ex.: llama-3.3-70b-versatile',
    keyPage: 'https://console.groq.com/keys',
  ),
  AiProviderPreset(
    id: 'deepseek',
    label: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    modelHint: 'ex.: deepseek-chat',
    keyPage: 'https://platform.deepseek.com/api_keys',
  ),
  AiProviderPreset(
    id: 'custom',
    label: 'Personalizado (OpenAI compatível)',
    baseUrl: '',
    modelHint: 'ex.: llama3.1, qwen2.5',
  ),
];

AiProviderPreset aiPresetFor(String? id) {
  return kAiProviderPresets.firstWhere(
    (p) => p.id == id,
    orElse: () => kAiProviderPresets.first,
  );
}

class AiLanguageOption {
  const AiLanguageOption(this.code, this.label);

  final String code;
  final String label;
}

const List<AiLanguageOption> kAiLanguageOptions = [
  AiLanguageOption('auto', 'Mesmo idioma do app'),
  AiLanguageOption('pt', 'Português (Brasil)'),
  AiLanguageOption('en', 'English'),
  AiLanguageOption('es', 'Español'),
  AiLanguageOption('fr', 'Français'),
  AiLanguageOption('de', 'Deutsch'),
  AiLanguageOption('it', 'Italiano'),
  AiLanguageOption('ja', '日本語'),
  AiLanguageOption('ko', '한국어'),
  AiLanguageOption('zh', '中文'),
  AiLanguageOption('ru', 'Русский'),
  AiLanguageOption('ar', 'العربية'),
  AiLanguageOption('uk', 'Українська'),
  AiLanguageOption('pl', 'Polski'),
  AiLanguageOption('tr', 'Türkçe'),
  AiLanguageOption('ml', 'മലയാളം'),
];

String resolveAiLanguageCode(String settingCode, String appLocaleCode) {
  final value = settingCode.trim().toLowerCase();
  final picked = value.isEmpty || value == 'auto' ? appLocaleCode : value;
  final normalized = picked.trim().toLowerCase();
  return normalized.isEmpty ? 'en' : normalized;
}

/// Human-friendly language name placed in the system prompt. The model is told
/// to answer in this language even when the video/transcript is in another one.
String aiLanguagePromptName(String languageCode) {
  final code = languageCode.trim().toLowerCase();
  switch (code) {
    case 'pt':
    case 'pt-br':
      return 'Português do Brasil (pt-BR)';
    case 'en':
      return 'English (en)';
    case 'es':
      return 'Español (es)';
    case 'fr':
      return 'Français (fr)';
    case 'de':
      return 'Deutsch (de)';
    case 'it':
      return 'Italiano (it)';
    case 'ja':
      return '日本語 (ja)';
    case 'ko':
      return '한국어 (ko)';
    case 'zh':
      return '中文 (zh)';
    case 'ru':
      return 'Русский (ru)';
    case 'ar':
      return 'العربية (ar)';
    case 'uk':
      return 'Українська (uk)';
    case 'pl':
      return 'Polski (pl)';
    case 'tr':
      return 'Türkçe (tr)';
    case 'ml':
      return 'മലയാളം (ml)';
    default:
      return '${code.toUpperCase()} ($code)';
  }
}

String aiLanguageDisplayName(String code) {
  final lower = code.trim().toLowerCase();
  for (final option in kAiLanguageOptions) {
    if (option.code == lower) return option.label;
  }
  return lower.toUpperCase();
}

class AiSettings {
  const AiSettings({
    required this.provider,
    required this.baseUrl,
    required this.model,
    required this.languageCode,
  });

  final String provider;
  final String baseUrl;
  final String model;

  /// `auto` (follow the app language) or an explicit language code.
  final String languageCode;

  bool get isConfigured =>
      baseUrl.trim().isNotEmpty && model.trim().isNotEmpty;

  String get normalizedBaseUrl {
    var value = baseUrl.trim();
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  String get chatCompletionsUrl {
    final base = normalizedBaseUrl;
    if (base.endsWith('/chat/completions')) return base;
    return '$base/chat/completions';
  }

  String get modelsUrl {
    final base = normalizedBaseUrl;
    final chatSuffix = '/chat/completions';
    if (base.endsWith(chatSuffix)) {
      return '${base.substring(0, base.length - chatSuffix.length)}/models';
    }
    return '$base/models';
  }

  AiSettings copyWith({
    String? provider,
    String? baseUrl,
    String? model,
    String? languageCode,
  }) {
    return AiSettings(
      provider: provider ?? this.provider,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      languageCode: languageCode ?? this.languageCode,
    );
  }
}

/// Persists the non-secret provider settings in SharedPreferences and the API
/// key in platform secure storage (Android Keystore backed). The key is never
/// written to backups/logs by this service.
class AiSettingsService {
  AiSettingsService._();

  static final AiSettingsService instance = AiSettingsService._();

  static const _kProvider = 'ai-provider';
  static const _kBaseUrl = 'ai-base-url';
  static const _kModel = 'ai-model';
  static const _kLanguage = 'ai-language';
  static const _kApiKey = 'kevtube_ai_api_key';
  static const _kBraveApiKey = 'kevtube_brave_search_api_key';

  // `resetOnError: false` ensures app updates never wipe saved API keys on
  // transient Android Keystore errors.
  final FlutterSecureStorage _secure = const FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
  );

  Future<AiSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final provider = prefs.getString(_kProvider) ?? 'openrouter';
    final preset = aiPresetFor(provider);
    final storedBase = prefs.getString(_kBaseUrl)?.trim() ?? '';
    final baseUrl =
        storedBase.isEmpty && provider != 'custom' ? preset.baseUrl : storedBase;
    return AiSettings(
      provider: provider,
      baseUrl: baseUrl,
      model: prefs.getString(_kModel) ?? '',
      languageCode: prefs.getString(_kLanguage) ?? 'auto',
    );
  }

  Future<void> save(AiSettings settings, String apiKey) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kProvider, settings.provider);
    await prefs.setString(_kBaseUrl, settings.baseUrl.trim());
    await prefs.setString(_kModel, settings.model.trim());
    await prefs.setString(_kLanguage, settings.languageCode);
    final key = apiKey.trim();
    if (key.isEmpty) {
      await _secure.delete(key: _kApiKey);
    } else {
      await _secure.write(key: _kApiKey, value: key);
    }
  }

  Future<String> readApiKey() async {
    try {
      return (await _secure.read(key: _kApiKey)) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<String> readBraveApiKey() async {
    try {
      return (await _secure.read(key: _kBraveApiKey)) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> saveBraveApiKey(String apiKey) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      await _secure.delete(key: _kBraveApiKey);
    } else {
      await _secure.write(key: _kBraveApiKey, value: key);
    }
  }
}
