import 'package:flutter/material.dart';
import 'package:fluxtube/core/services/ai_provider_service.dart';
import 'package:fluxtube/core/services/ai_settings_service.dart';
import 'package:fluxtube/core/services/web_search_service.dart';
import 'package:fluxtube/presentation/settings/widgets/settings_components.dart';

/// Settings for the optional in-app AI: an OpenAI-compatible provider
/// (OpenRouter, OpenAI, Groq, DeepSeek or a custom endpoint/key), model,
/// and the language the assistant must always answer in.
class AiSettingsSection extends StatefulWidget {
  const AiSettingsSection({super.key});

  @override
  State<AiSettingsSection> createState() => _AiSettingsSectionState();
}

class _AiSettingsSectionState extends State<AiSettingsSection> {
  final _baseUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _modelController = TextEditingController();
  final _braveKeyController = TextEditingController();

  String _provider = 'openrouter';
  String _languageCode = 'auto';
  bool _obscureKey = true;
  bool _obscureBraveKey = true;
  bool _loading = true;
  bool _saving = false;
  bool _testing = false;
  bool _testingBrave = false;
  bool _fetchingModels = false;
  String? _statusMessage;
  bool _statusIsError = false;
  String? _braveStatusMessage;
  bool _braveStatusIsError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _braveKeyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final settings = await AiSettingsService.instance.load();
    final apiKey = await AiSettingsService.instance.readApiKey();
    final braveKey = await AiSettingsService.instance.readBraveApiKey();
    if (!mounted) return;
    setState(() {
      _provider = aiPresetFor(settings.provider).id;
      _baseUrlController.text = settings.baseUrl;
      _modelController.text = settings.model;
      _languageCode = kAiLanguageOptions.any(
        (option) => option.code == settings.languageCode,
      )
          ? settings.languageCode
          : 'auto';
      _apiKeyController.text = apiKey;
      _braveKeyController.text = braveKey;
      _loading = false;
    });
  }

  AiSettings _currentSettings() => AiSettings(
        provider: _provider,
        baseUrl: _baseUrlController.text.trim(),
        model: _modelController.text.trim(),
        languageCode: _languageCode,
      );

  void _setStatus(String message, {required bool isError}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
      _statusIsError = isError;
    });
  }

  void _selectProvider(String? value) {
    if (value == null || value == _provider) return;
    final preset = aiPresetFor(value);
    setState(() {
      _provider = value;
      if (value != 'custom') {
        _baseUrlController.text = preset.baseUrl;
      }
      _statusMessage = null;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _statusMessage = null;
      _braveStatusMessage = null;
    });
    try {
      await AiSettingsService.instance
          .save(_currentSettings(), _apiKeyController.text);
      await AiSettingsService.instance
          .saveBraveApiKey(_braveKeyController.text);
      _setStatus('Configurações de IA salvas.', isError: false);
    } catch (e) {
      _setStatus('Não foi possível salvar: $e', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _setBraveStatus(String message, {required bool isError}) {
    if (!mounted) return;
    setState(() {
      _braveStatusMessage = message;
      _braveStatusIsError = isError;
    });
  }

  Future<void> _testBraveSearch() async {
    if (_testingBrave) return;
    final key = _braveKeyController.text.trim();
    if (key.isEmpty) {
      _setBraveStatus('Informe a chave da Brave Search API antes de testar.',
          isError: true);
      return;
    }
    setState(() {
      _testingBrave = true;
      _braveStatusMessage = null;
    });
    try {
      final count = await WebSearchService.instance.testKey(key);
      _setBraveStatus(
        'Busca OK! A Brave Search API retornou $count resultado(s).',
        isError: false,
      );
    } on WebSearchException catch (e) {
      _setBraveStatus(e.message, isError: true);
    } catch (e) {
      _setBraveStatus('Falha ao testar busca: $e', isError: true);
    } finally {
      if (mounted) setState(() => _testingBrave = false);
    }
  }

  Future<void> _saveBraveOnly() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _braveStatusMessage = null;
    });
    try {
      await AiSettingsService.instance
          .saveBraveApiKey(_braveKeyController.text);
      _setBraveStatus(
        _braveKeyController.text.trim().isEmpty
            ? 'Chave da busca web removida.'
            : 'Chave da busca web salva neste aparelho.',
        isError: false,
      );
    } catch (e) {
      _setBraveStatus('Não foi possível salvar: $e', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    final settings = _currentSettings();
    if (!settings.isConfigured) {
      _setStatus('Informe a Base URL e o modelo antes de testar.',
          isError: true);
      return;
    }
    setState(() {
      _testing = true;
      _statusMessage = null;
    });
    try {
      await AiProviderService.instance.testConnection(
        settings: settings,
        apiKey: _apiKeyController.text,
      );
      _setStatus('Conexão bem-sucedida! O provedor respondeu.', isError: false);
    } on AiException catch (e) {
      _setStatus(e.message, isError: true);
    } catch (e) {
      _setStatus('Falha ao testar conexão: $e', isError: true);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _fetchModels() async {
    if (_fetchingModels) return;
    final baseUrl = _baseUrlController.text.trim();
    if (baseUrl.isEmpty) {
      _setStatus('Informe a Base URL antes de buscar os modelos.',
          isError: true);
      return;
    }
    final settings = _currentSettings();
    setState(() {
      _fetchingModels = true;
      _statusMessage = null;
    });
    try {
      final models = await AiProviderService.instance.listModels(
        settings: settings,
        apiKey: _apiKeyController.text,
      );
      if (!mounted) return;
      setState(() => _fetchingModels = false);
      if (models.isEmpty) {
        _setStatus('Nenhum modelo retornado pelo provedor.', isError: true);
        return;
      }
      final selected = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => _ModelPickerSheet(
          models: models,
          selected: _modelController.text.trim(),
        ),
      );
      if (selected != null && mounted) {
        setState(() {
          _modelController.text = selected;
          _statusMessage = 'Modelo selecionado.';
          _statusIsError = false;
        });
      }
    } on AiException catch (e) {
      _setStatus(e.message, isError: true);
    } catch (e) {
      _setStatus('Não foi possível buscar os modelos: $e', isError: true);
    } finally {
      if (mounted && _fetchingModels) {
        setState(() => _fetchingModels = false);
      }
    }
  }

  InputDecoration _fieldDecoration(
    BuildContext context, {
    required String label,
    String? hint,
    Widget? suffixIcon,
    String? helperText,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helperText,
      helperMaxLines: 2,
      isDense: true,
      suffixIcon: suffixIcon,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 1.4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preset = aiPresetFor(_provider);

    return SettingsSectionCard(
      title: 'Assistente de IA',
      children: [
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Conecte um provedor compatível com OpenAI. A chave fica '
                  'guardada só neste aparelho, em armazenamento seguro.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 14),
                InputDecorator(
                  decoration: _fieldDecoration(
                    context,
                    label: 'Provedor',
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _provider,
                      isExpanded: true,
                      isDense: true,
                      dropdownColor: scheme.surfaceContainerHigh,
                      items: kAiProviderPresets
                          .map((p) => DropdownMenuItem<String>(
                                value: p.id,
                                child: Text(
                                  p.label,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: _selectProvider,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _baseUrlController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: _fieldDecoration(
                    context,
                    label: 'Base URL (compatível com OpenAI)',
                    hint: preset.baseUrl.isNotEmpty
                        ? preset.baseUrl
                        : 'https://seu-servidor/v1',
                    helperText:
                        'Aceita a base (/v1) ou o endpoint completo (/chat/completions).',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _apiKeyController,
                  obscureText: _obscureKey,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: _fieldDecoration(
                    context,
                    label: 'API Key',
                    hint: preset.keyPage != null
                        ? 'Cole sua chave aqui'
                        : 'Opcional para servidores locais',
                    suffixIcon: IconButton(
                      tooltip:
                          _obscureKey ? 'Mostrar chave' : 'Ocultar chave',
                      icon: Icon(
                        _obscureKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                      ),
                      onPressed: () =>
                          setState(() => _obscureKey = !_obscureKey),
                    ),
                  ),
                ),
                if (preset.keyPage != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Obtenha sua chave em ${preset.keyPage}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11.5,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _modelController,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: _fieldDecoration(
                    context,
                    label: 'Modelo',
                    hint: preset.modelHint,
                    suffixIcon: _fetchingModels
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : IconButton(
                            tooltip: 'Buscar modelos',
                            icon: const Icon(Icons.sync_rounded, size: 20),
                            onPressed: _fetchModels,
                          ),
                  ),
                ),
                const SizedBox(height: 6),
                TextButton.icon(
                  onPressed: _fetchingModels ? null : _fetchModels,
                  icon: const Icon(Icons.search_rounded, size: 18),
                  label: const Text('Buscar modelos disponíveis'),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                const SizedBox(height: 8),
                InputDecorator(
                  decoration: _fieldDecoration(
                    context,
                    label: 'Idioma das respostas da IA',
                    helperText:
                        'A IA responde sempre neste idioma, mesmo que o vídeo esteja em outro.',
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: kAiLanguageOptions.any((o) => o.code == _languageCode)
                          ? _languageCode
                          : 'auto',
                      isExpanded: true,
                      isDense: true,
                      dropdownColor: scheme.surfaceContainerHigh,
                      items: kAiLanguageOptions
                          .map((option) => DropdownMenuItem<String>(
                                value: option.code,
                                child: Text(
                                  option.label,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setState(() {
                          _languageCode = value;
                          _statusMessage = null;
                        });
                      },
                    ),
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: (_statusIsError ? scheme.error : scheme.primary)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _statusMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: _statusIsError ? scheme.error : scheme.primary,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _testing ? null : _testConnection,
                        icon: _testing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.wifi_tethering_rounded, size: 18),
                        label: Text(_testing ? 'Testando...' : 'Testar'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.check_rounded, size: 18),
                        label: Text(_saving ? 'Salvando...' : 'Salvar'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),
                Divider(color: scheme.outlineVariant.withValues(alpha: 0.6)),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(Icons.travel_explore_rounded,
                        size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Busca na Web (opcional)',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Permite que a IA pesquise fontes via Brave Search quando '
                  'você pedir, quando o vídeo não responder à pergunta ou em '
                  'vídeos sem legenda. A chave permanece salva entre atualizações.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _braveKeyController,
                  obscureText: _obscureBraveKey,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: _fieldDecoration(
                    context,
                    label: 'Brave Search API Key',
                    hint: 'Cole sua chave BSA... aqui',
                    suffixIcon: IconButton(
                      tooltip: _obscureBraveKey
                          ? 'Mostrar chave'
                          : 'Ocultar chave',
                      icon: Icon(
                        _obscureBraveKey
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 20,
                      ),
                      onPressed: () => setState(
                          () => _obscureBraveKey = !_obscureBraveKey),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Obtenha sua chave em https://api.search.brave.com',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontSize: 11.5,
                  ),
                ),
                if (_braveStatusMessage != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color:
                          (_braveStatusIsError ? scheme.error : scheme.primary)
                              .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _braveStatusMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: _braveStatusIsError
                            ? scheme.error
                            : scheme.primary,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _testingBrave ? null : _testBraveSearch,
                        icon: _testingBrave
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.search_rounded, size: 18),
                        label: Text(
                            _testingBrave ? 'Testando...' : 'Testar busca'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: _saving ? null : _saveBraveOnly,
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: const Text('Salvar chave'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ModelPickerSheet extends StatefulWidget {
  const _ModelPickerSheet({
    required this.models,
    required this.selected,
  });

  final List<String> models;
  final String selected;

  @override
  State<_ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<_ModelPickerSheet> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? widget.models
        : widget.models
            .where((m) => m.toLowerCase().contains(query))
            .toList();

    return Container(
      height: MediaQuery.sizeOf(context).height * 0.68,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12, bottom: 8),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.outlineVariant,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Escolher modelo',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  Text(
                    '${filtered.length} de ${widget.models.length}',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _searchController,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'Buscar modelo...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        'Nenhum modelo encontrado.',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    )
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final model = filtered[index];
                        final isSelected = model == widget.selected;
                        return ListTile(
                          dense: true,
                          title: Text(
                            model,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight:
                                  isSelected ? FontWeight.w700 : FontWeight.w500,
                              color: isSelected ? scheme.primary : null,
                            ),
                          ),
                          trailing: isSelected
                              ? Icon(Icons.check_rounded,
                                  size: 18, color: scheme.primary)
                              : null,
                          onTap: () => Navigator.pop(context, model),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
