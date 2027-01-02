# KevTube & KevTune

Fork do [FluxTube](https://github.com/mu-fazil-vk/FluxTube) mantendo a interface moderna (*Kinetic Obsidian*) e o player nativo (**Media3 / ExoPlayer**), agora com **vídeo e música no mesmo app** — basta tocar na logo **KEVTUBE** no topo para alternar instantaneamente para o modo música **KEVTUNE** (inspirado no [MeeTube](https://github.com/yashoncode/meetube)) — além de **múltiplos motores do YouTube selecionáveis** no Android:

- **SmartTube (`MediaServiceCore` V2)** *(padrão)*: reprodução rápida, busca, sugestões de pesquisa, comentários e chat ao vivo em tempo real.
- **GrayJay (FUTO)**: plugin oficial ([futo-org/grayjay-plugin-youtube](https://github.com/futo-org/grayjay-plugin-youtube)) rodando embarcado em **QuickJS** (`quickjs-kt`), usado para o login opcional na conta Google/FUTO e feeds personalizados (**Home** e **Shorts**).
- **NewPipe Extractor**: alternativa on-device, usada também para páginas de canais (contagens e abas no idioma do aparelho) e playlists públicas.
- **Invidious**: fonte remota opcional.

## Capturas de tela

| Início — KEVTUNE | Player — KEVTUNE | Início — KEVTUBE |
| :---: | :---: | :---: |
| <img src="doc/screenshots/kevtune-home.jpg" alt="KEVTUNE Início" width="240"> | <img src="doc/screenshots/kevtune-player.jpg" alt="KEVTUNE Player" width="240"> | <img src="doc/screenshots/kevtube-home.jpg" alt="KEVTUBE Início" width="240"> |
| **Vídeo e relacionados** | **Live com chat** | **Shorts** |
| <img src="doc/screenshots/kevtube-watch.jpg" alt="KEVTUBE Vídeo" width="240"> | <img src="doc/screenshots/kevtube-live-chat.jpg" alt="KEVTUBE Live com chat" width="240"> | <img src="doc/screenshots/kevtube-shorts.jpg" alt="KEVTUBE Shorts" width="240"> |
| **Assistente de IA** | | |
| <img src="doc/screenshots/kevtube-ai.jpg" alt="KEVTUBE Assistente de IA" width="240"> | | |

## Assistente de IA nos vídeos

Direto na barra de ações do vídeo, o botão de IA abre um painel com três abas (**Resumir**, **Perguntar** e **Transcrição**) para entender rapidamente o conteúdo sem sair da reprodução:

- **Traga seu próprio provedor (OpenAI-compatible)**: sem ficar preso a uma única IA — você pode usar **OpenRouter**, **OpenAI**, **Groq**, **DeepSeek** ou qualquer **endpoint/servidor personalizado** compatível com `/chat/completions` (com buscador de modelos, botão de teste e escolha do idioma de resposta).
- **Chaves seguras e preservadas entre atualizações**: tanto a chave da IA quanto a de busca na web ficam salvas apenas no aparelho via Android Keystore (`FlutterSecureStorage` com `resetOnError: false`), sem serem apagadas quando o app atualiza.
- **Resumo sob demanda + cache em sessão**: o app não dispara resumo automaticamente ao abrir o painel — só consome tokens quando você toca em **Resumir vídeo** (ou **Gerar novamente**), e mantém o resumo, o chat e as fontes em memória para reabrir instantaneamente no mesmo vídeo.
- **Timestamps clicáveis**: os pontos citados no resumo e nas respostas (ex.: `0:37 - 0:42`) são clicáveis e pulam direto para aquele trecho no player.
- **Pesquisa na Web opcional (Brave Search)**:
  - Permite que a IA consulte fontes reais na web para **verificar fatos**, trazer **contexto adicional** ou responder sobre **vídeos sem legenda** (deixando explícito o que veio da web e exibindo **fontes clicáveis** `[1]`, `[2]`).
  - Funciona de forma inteligente e econômica: perguntas normais não gastam busca; quando você pede explicitamente fontes/verificação a busca roda na hora, e quando o vídeo não cobre a pergunta a IA exibe um botão de 1 toque (**Pesquisar na web**) com o termo sugerido.

## Modo música integrado: KEVTUNE

Toque na logo **KEVTUBE** no topo da Home para entrar no **KEVTUNE** (e na logo **KEVTUNE** para voltar aos vídeos). Você também pode definir o modo padrão ao abrir o app em *Configurações → Comum → Abrir app em* (**`KEVTUBE`**, **`KEVTUNE`** ou **`Último usado`**).

- **Autenticação híbrida (`WEB_REMIX` + fallback OAuth2 TV)**:
  - **Login Web (cookies + `SAPISIDHASH`)**: quando conectado via WebView (`GrayJayAuthStore`), sincroniza Home personalizada, mixes, biblioteca, curtidas e histórico diretamente com `music.youtube.com`.
  - **Fallback OAuth2 TV**: mesmo sem login Web, mantém catálogo, busca, explorar, álbuns, artistas, rádio e letras via `WEB_REMIX` anônimo (`visitorData`) e puxa playlists, histórico e likes da conta TV (`SmartTubeAccountClient`).
  - **Modo anônimo**: navegação, busca, álbuns, artistas, rádio e letras funcionam sem login.
- **Interface inspirada no MeeTube (*Liquid Glass* + AMOLED)**:
  - Fundo preto puro, cápsula única de filtros na Home, *lead cards* em destaque (`236×310`), cards de humor/categorias em **pilha 3D** e barra inferior *glass* com ícones e rótulos (**Início**, **Explorar**, **Biblioteca**, **Buscar**).
  - **Player em tela cheia**: capa *full-bleed* se fundindo ao fundo desfocado, controles minimalistas brancos, tempo decorrido/restante (`-3:12`), velocidade de reprodução, pill com **codec/bitrate/sample rate reais** (ex.: `OPUS · 157 kbps · 48 kHz · Stereo`), mini player flutuante em cápsula e botões circulares *glass*.
- **Letras sincronizadas ao vivo (LRCLIB + fallback YouTube Music)**:
  - Destaque em tempo real no verso cantado, *auto-scroll* suave (que pausa ao rolar manualmente), **toque em qualquer linha para pular** para aquele momento e prévia animada de 1 linha abaixo do título.
  - Saída rápida do modo Letras/Fila pelo botão **`← Voltar para capa`**, tocando no título/artista ou pelo botão Voltar do Android.
- **Downloads e músicas offline (estilo MeeTube)**:
  - Baixe faixas individuais direto pelo player/menu `⋮`, **álbuns completos** ou **playlists inteiras** — tudo salvo fora do cache LRU (`filesDir/kevtune_downloads/`) com capa local para tocar 100% sem internet.
  - Tela de **Downloads** organizada em abas (**Músicas**, **Álbuns**, **Artistas** e **Playlists**) com busca local, ordenação (`Mais recentes`, `A–Z`, `Z–A`) e páginas offline dedicadas (faixas de álbuns na ordem original).
  - Playlists agrupam músicas sem duplicar arquivos de áudio: baixar uma playlist cujas faixas já estão no aparelho só cria o vínculo; ao remover, você escolhe entre **"Só da lista"** (mantém os áudios) ou **"Apagar músicas"**.
  - Reprodução offline usa `autoRadio: false` para tocar apenas a fila baixada.
- **Playlists de música organizadas**:
  - Adicione qualquer faixa em uma playlist existente ou crie uma nova direto pelo menu `⋮` da música ou pelo `⋯` do player.
  - Remova faixas de dentro da própria playlist e exclua playlists do usuário na Biblioteca ou na barra superior da playlist.
  - Oculta automaticamente listas exclusivas de vídeo (*Assistir mais tarde / `WL`* e *Vídeos com gostei / `LL`*) dentro do KEVTUNE.
- **Player de áudio dedicado (`KevTuneAudioPlayer.kt`)**: Media3 `ExoPlayer` só de áudio em segundo plano com pré-carregamento da próxima faixa, estabilidade reforçada nas trocas de faixa (`WakeLock`/`WifiLock` de transição, buffer maior e `NetworkCallback`), reprodução direta dos arquivos offline quando baixados, foco de áudio, controles na notificação/tela de bloqueio e pausa automática quando um vídeo é iniciado (e vice-versa).

## Recursos principais (vídeo)

- **Reprodução rápida com SmartTube (`MediaServiceCore` V2)**: múltiplos clientes Innertube, solver de cipher **EJS** e minter de PoToken **BgUtils/BotGuard** em WebViews ocultas. O primeiro vídeo após abrir o app começa em poucos segundos.
- **Busca e autocomplete instantâneos**: com SmartTube selecionado, pesquisa (`loadSearch`) e sugestões (`suggestqueries.google.com`) vão direto via OkHttp, sem precisar acordar o runtime QuickJS no cold start.
- **Home minimalista e navegação imersiva**:
  - Cards compactos padronizados na **Home**, **Busca**, **Em alta**, **Relacionados** e **Canal**, com selo de verificado inline ao lado do nome do canal e sem Shorts misturados na Home (Shorts ficam na aba própria e nos resultados de pesquisa).
  - Faixa **Continuar assistindo** rolando junto com o feed (sem ocupar espaço fixo).
  - **Header e dock flutuantes** que se ocultam ao rolar para baixo e reaparecem ao rolar para cima (dock sempre visível nos Shorts), com barras do sistema 100% transparentes (*edge-to-edge*).
- **Chips personalizados da Home**: com sessão Web ativa, carrega diretamente os filtros personalizados da Home Web do YouTube (suporte a `lockupViewModel` e paginação própria), substituindo os tópicos fixos. Sem sessão Web, mantém fallback para **Jogos**, **Podcasts**, **Ao vivo** e **Notícias** (alimentados pelo feed TV OAuth2 quando conectado).
- **Página de vídeo redesenhada**:
  - Carregamento em etapas, título compacto expansível, pílulas de ação enxutas e suporte a **vídeos em colaboração** (avatares duplos sobrepostos e folha **Colaboradores**).
  - **Prévia rotativa de comentários** que abre em largura/altura total abaixo do player com botão fechar (**X**).
  - Seção *A seguir* com abas (**Tudo**, **De `<canal>`** e **Continuar assistindo**), **contagem regressiva de 10s** para o próximo vídeo e **timestamps clicáveis na descrição**.
- **Login opcional via FUTO / GrayJay**: disponível em *Configurações → Vídeo → YouTube Account (Optional)* via WebView (`GrayJayLoginActivity`), mantendo cookies e credenciais apenas no dispositivo.
- **Sincronização real da conta Google (FUTO)**:
  - **Home e Shorts personalizados** pelo feed da conta logada (com carregamento inicial rápido e prefetch em segundo plano).
  - **Inscrições** e **Histórico** sincronizados automaticamente nas abas do app.
  - **Playlists públicas e privadas** (incluindo *Assistir mais tarde / `WL`*), com leitura autenticada via `SAPISIDHASH` e ocultação automática de playlists vazias/inacessíveis.
  - **Ações reais na conta**: botão **Salvar** espelha no *Assistir mais tarde (`WL`)* e **Inscrever/Desinscrever** espelha diretamente no YouTube (`GrayJayAccountClient.kt`).
- **Chat ao vivo interativo**: em transmissões ao vivo, o painel de comentários vira **Live chat** em altura total (com cabeçalho e botão **X** para fechar), polling guiado pelo servidor via MediaServiceCore e envio de mensagens via cookies Web (com aviso claro quando o chat é exclusivo para membros).
- **Shorts interativos**: rolagem infinita, **barra de progresso arrastável** (toque/arraste com prévia de tempo), curtida (com duplo toque), salvar em playlist, comentários (com curtida) e respostas direto no app.
- **Notificações reais do YouTube**: sino integrado na dock com leitura persistida e abertura direta no comentário quando aplicável.
- **SponsorBlock integrado**: pule trechos configuráveis (patrocínio, introdução, encerramento, autopromoção e mais) com preferências persistidas localmente.
- **Qualidade por tipo de conexão**: defina resoluções padrão independentes para **Wi-Fi** e **dados móveis**.
- **Tradução offline de comentários (ML Kit)**: botão de traduzir em comentários em outro idioma (baixa o par de idiomas uma vez e depois traduz 100% no aparelho).
- **Canais e playlists no idioma do aparelho**: `FluxTubeDownloader` fixa `Accept-Language`, cookie `PREF` e `context.client.hl` no locale do dispositivo; playlists carregam via extractor nativo (com fallback autenticado FUTO para privadas/`WL`).
- **Player nativo e PiP aprimorado**: ExoPlayer compartilhado entre inline, tela cheia e Picture-in-Picture, com rotação automática para paisagem, **controles no PiP** (Play/Pause e botão de **fone de ouvido** para ocultar a janela e continuar ouvindo em segundo plano), retomada confiável ao maximizar e parada automática ao fechar nos Recentes.
- **Atualização automática dentro do app**: consulta o GitHub Releases, baixa automaticamente o APK da arquitetura do celular (`arm64-v8a`, `armeabi-v7a`, `x86_64` ou universal) com barra de progresso e abre o instalador nativo do Android via `FileProvider` — sem precisar abrir o navegador.
- **Build automático via GitHub Actions**: workflows em [.github/workflows/android-ci.yml](.github/workflows/android-ci.yml) e [.github/workflows/android-draft-release.yml](.github/workflows/android-draft-release.yml) geram os APKs assinados por ABI e publicam releases públicas automaticamente ao subir tags `v*` (consumidas pelo atualizador in-app).

## Como os motores se dividem (modo SmartTube + login FUTO)

| Área | Motor |
| --- | --- |
| Login e sessão | GrayJay / FUTO (`GrayJayAuthStore`) |
| Feed Home e Shorts | GrayJay / FUTO (personalizado pela conta) |
| Chips personalizados da Home Web | SmartTube (`SmartTubeEngine.getHomeChips` / `getHomeChipFeed`, `lockupViewModel`) |
| Tópicos TV (`Ao vivo`, `Notícias`, `Jogos`) | SmartTube TV OAuth2 (`SmartTubeAccountClient`) |
| Streaming (vídeo/áudio) | SmartTube V2 → ExoPlayer |
| Busca e sugestões | SmartTube V2 |
| Comentários e chat ao vivo | SmartTube V2 (fallback GrayJay) |
| Canais e playlists públicas | NewPipe Extractor (locale do aparelho) |
| Playlists privadas (`WL`), Salvar, Inscrever | InnerTube autenticado (`GrayJayAccountClient` + `SAPISIDHASH`) |
| SponsorBlock | API pública `sponsor.ajay.app` (configuração persistida no SQLite) |
| Atualizador in-app | `UpdateChecker` (GitHub Releases API + fallback web anti-403) + `FileProvider` / instalador nativo |
| Assistente de IA e busca web | Provedor OpenAI-compatible configurável + `TranscriptService` + `WebSearchService` (Brave Search opcional) |
| **KEVTUNE** — Catálogo, Home, Explorar, Busca, Rádio | YouTube Music InnerTube (`WEB_REMIX` em `KevTuneMusicClient.kt`) |
| **KEVTUNE** — Letras sincronizadas | [LRCLIB](https://lrclib.net) (LRC com timestamps) + fallback YouTube Music |
| **KEVTUNE** — Downloads e músicas offline | `KevTuneDownloadStore.kt` + `KevTuneDownloadService` (Músicas, Álbuns, Artistas e Playlists) |
| **KEVTUNE** — Reprodução de áudio em segundo plano | Media3 ExoPlayer dedicado (`KevTuneAudioPlayer.kt`) via `SmartTubeEngine` + arquivos offline |

## Estrutura principal

- `assets/grayjay/` — `YoutubeScript.js`, `YoutubeConfig.json`, `qjs-bootstrap.js`, `host-bridge.js` e `kev-adapter.js` (adaptador para o contrato `NewPipe*Resp`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/MainActivity.kt` — modo *edge-to-edge* transparente, `RemoteAction`s no PiP (fone de ouvido / Play-Pause) e canal `com.fazilvk.fluxtube/updater` (seleção de ABI, permissão e instalador nativo).
- `android/app/src/main/res/xml/update_file_paths.xml` — escopo privado do `FileProvider` (`cacheDir/updates/`) para APKs baixados.
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/grayjay/` — `GrayJayEngine.kt`, `GrayJayMethodHandler.kt`, `GrayJayAuthStore.kt`, `GrayJayLoginActivity.kt`, `GrayJayAccountClient.kt` (InnerTube autenticado com `SAPISIDHASH`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/smarttube/` — `SmartTubeEngine.kt` (stream, busca, sugestões, comentários, live chat, chips da Home Web e colaboradores), `SmartTubeAccountClient.kt` (OAuth2 TV), `SmartTubeCipherSolver.kt` (EJS), `SmartTubePoTokenMinter.kt` (BgUtils/BotGuard), `HiddenWebRuntime.kt`, `SmartTubeMethodHandler.kt`.
- `android/app/src/main/assets/smarttube/` — `yt.solver.lib.min.js`, `yt.solver.core.js` (EJS) e `bgutils.js` (MIT).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/kevtune/` — `KevTuneMusicClient.kt` (InnerTube `WEB_REMIX` híbrido, LRCLIB e exclusão de playlists), `KevTuneDownloadStore.kt` (downloads offline persistentes e metadados de álbuns/playlists), `KevTuneAudioPlayer.kt` (ExoPlayer só de áudio) e `KevTuneMethodHandler.kt`.
- `lib/core/services/ai_settings_service.dart`, `lib/core/services/ai_provider_service.dart`, `lib/core/services/transcript_service.dart`, `lib/core/services/video_ai_service.dart`, `lib/core/services/web_search_service.dart`, `lib/presentation/settings/widgets/ai_settings_section.dart` e `lib/presentation/watch/widgets/ai/ai_assistant_sheet.dart` — assistente de IA nos vídeos (provedor OpenAI-compatible, resumo sob demanda com cache, timestamps clicáveis e busca na web opcional via Brave Search).
- `lib/core/services/update_checker.dart`, `lib/domain/update/update_info.dart` e `lib/widgets/update_available_dialog.dart` — checagem de releases, download com progresso e instalação in-app.
- `lib/core/app_mode.dart`, `lib/core/player/kevtune_player_controller.dart`, `lib/core/services/kevtune_download_service.dart`, `lib/domain/kevtune/`, `lib/infrastructure/kevtune/` e `lib/presentation/kevtune/` — modo KEVTUNE, downloads organizados por abas, fila, rádio automático, letras sincronizadas e telas *glass*.
- `lib/core/services/futo_account_sync_service.dart` — sincronização de inscrições, histórico, playlists, *Assistir mais tarde* e inscrições na conta FUTO.
- `lib/infrastructure/smarttube/smarttube_channel.dart`, `lib/infrastructure/grayjay/grayjay_channel.dart`, `lib/infrastructure/newpipe/newpipe_channel.dart` — pontes Dart e roteamento.

## Licenças

- Base do app (FluxTube): **GPL-3.0** (`LICENSE`)
- Plugin YouTube da GrayJay: **AGPL-3.0** (`assets/grayjay/LICENSE.grayjay-plugin`)
- MediaServiceCore (fork HydeYYHH): **GPL-3.0**
- Solver EJS: domínio público (`android/app/src/main/assets/smarttube/LICENSE-ejs.txt`)
- BgUtils: **MIT** (`android/app/src/main/assets/smarttube/LICENSE-bgutils.txt`)
