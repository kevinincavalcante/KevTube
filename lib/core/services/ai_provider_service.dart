import 'package:dio/dio.dart';
import 'package:fluxtube/core/services/ai_settings_service.dart';

class AiException implements Exception {
  const AiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AiChatMessage {
  const AiChatMessage({required this.role, required this.content});

  final String role;
  final String content;

  Map<String, String> toJson() => {'role': role, 'content': content};
}

/// Minimal client for OpenAI-compatible `/chat/completions` providers
/// (OpenRouter, OpenAI, Groq, DeepSeek, Ollama, LM Studio, ...).
class AiProviderService {
  AiProviderService._();

  static final AiProviderService instance = AiProviderService._();

  final Dio _dio = Dio();

  Map<String, String> _headers(AiSettings settings, String apiKey) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    final key = apiKey.trim();
    if (key.isNotEmpty) {
      headers['Authorization'] = 'Bearer $key';
    }
    if (settings.baseUrl.contains('openrouter.ai')) {
      headers['HTTP-Referer'] =
          'https://github.com/kevinincavalcante/KevTube';
      headers['X-Title'] = 'KevTube';
    }
    return headers;
  }

  Future<List<String>> listModels({
    required AiSettings settings,
    required String apiKey,
    String? baseUrlOverride,
  }) async {
    final effective = baseUrlOverride == null
        ? settings
        : settings.copyWith(baseUrl: baseUrlOverride);
    if (effective.normalizedBaseUrl.isEmpty) {
      throw const AiException('Informe a Base URL do provedor.');
    }
    try {
      final response = await _dio.get<dynamic>(
        effective.modelsUrl,
        options: Options(
          headers: _headers(effective, apiKey),
          responseType: ResponseType.json,
          connectTimeout: const Duration(seconds: 15),
          sendTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final data = response.data;
      final rawList = data is Map ? data['data'] : null;
      if (rawList is! List) {
        throw const AiException(
            'O provedor não retornou uma lista de modelos.');
      }
      final models = <String>{};
      for (final item in rawList) {
        if (item is Map) {
          final id = item['id']?.toString().trim() ?? '';
          if (id.isNotEmpty) models.add(id);
        } else if (item is String && item.trim().isNotEmpty) {
          models.add(item.trim());
        }
      }
      final sorted = models.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      return sorted;
    } on DioException catch (e) {
      throw AiException(_friendlyError(e));
    } on AiException {
      rethrow;
    } catch (e) {
      throw AiException('Não foi possível listar os modelos: $e');
    }
  }

  Future<String> chat({
    required AiSettings settings,
    required String apiKey,
    required List<AiChatMessage> messages,
    Duration? receiveTimeout,
  }) async {
    if (settings.normalizedBaseUrl.isEmpty) {
      throw const AiException('Informe a Base URL do provedor.');
    }
    if (settings.model.trim().isEmpty) {
      throw const AiException('Informe o modelo.');
    }
    try {
      final response = await _dio.post<dynamic>(
        settings.chatCompletionsUrl,
        data: <String, dynamic>{
          'model': settings.model.trim(),
          'messages': messages.map((m) => m.toJson()).toList(),
          'stream': false,
        },
        options: Options(
          headers: _headers(settings, apiKey),
          responseType: ResponseType.json,
          connectTimeout: const Duration(seconds: 15),
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: receiveTimeout ?? const Duration(minutes: 2),
        ),
      );
      final content = _extractContent(response.data);
      if (content.isEmpty) {
        throw const AiException('O provedor retornou uma resposta vazia.');
      }
      return content;
    } on DioException catch (e) {
      throw AiException(_friendlyError(e));
    } on AiException {
      rethrow;
    } catch (e) {
      throw AiException('Falha ao chamar a IA: $e');
    }
  }

  Future<String> testConnection({
    required AiSettings settings,
    required String apiKey,
  }) async {
    return chat(
      settings: settings,
      apiKey: apiKey,
      messages: const [
        AiChatMessage(
          role: 'user',
          content: 'Reply with exactly: OK',
        ),
      ],
      receiveTimeout: const Duration(seconds: 45),
    );
  }

  String _extractContent(dynamic data) {
    if (data is! Map) return '';
    final choices = data['choices'];
    if (choices is List && choices.isNotEmpty) {
      final first = choices.first;
      if (first is Map) {
        final message = first['message'];
        if (message is Map) {
          final content = message['content'];
          if (content is String) return content.trim();
          if (content is List) {
            final buffer = StringBuffer();
            for (final part in content) {
              if (part is Map) {
                final text = part['text'];
                if (text != null) buffer.write(text.toString());
              } else if (part is String) {
                buffer.write(part);
              }
            }
            return buffer.toString().trim();
          }
        }
        final legacyText = first['text'];
        if (legacyText is String) return legacyText.trim();
      }
    }
    return '';
  }

  String _friendlyError(DioException e) {
    final status = e.response?.statusCode;
    String? providerMessage;
    try {
      final data = e.response?.data;
      if (data is Map) {
        final error = data['error'];
        if (error is Map) {
          providerMessage = error['message']?.toString();
        } else if (error != null) {
          providerMessage = error.toString();
        } else {
          providerMessage = data['message']?.toString();
        }
      } else if (data is String && data.trim().length <= 300) {
        providerMessage = data.trim();
      }
    } catch (_) {
      // Ignore malformed provider error bodies.
    }
    final detail = (providerMessage ?? '').trim();
    final suffix = detail.isEmpty ? '' : ' $detail';

    if (status == 401 || status == 403) {
      return 'Chave de API inválida ou sem permissão para este modelo.$suffix';
    }
    if (status == 402) {
      return 'Sem créditos/saldo suficiente no provedor.$suffix';
    }
    if (status == 404) {
      return 'Endpoint ou modelo não encontrado. Verifique a URL e o modelo.$suffix';
    }
    if (status == 429) {
      return 'Limite de uso atingido no provedor. Tente novamente em instantes.$suffix';
    }
    if (status != null && status >= 500) {
      return 'O provedor está indisponível agora (HTTP $status).$suffix';
    }
    if (status != null && status >= 400) {
      return 'O provedor recusou a requisição (HTTP $status).$suffix';
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return 'Tempo esgotado ao conectar ao provedor.';
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return 'Não foi possível conectar ao provedor. Verifique a URL e sua conexão.';
      case DioExceptionType.cancel:
        return 'Requisição cancelada.';
      case DioExceptionType.badCertificate:
        return 'Certificado inválido no provedor.';
      case DioExceptionType.badResponse:
        return 'Resposta inválida do provedor.$suffix';
    }
  }
}
