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
- **Player de áudio dedicado (`KevTuneAudioPlayer.kt`)**: Media3 `ExoPlayer` só de áudio em segundo plano com pré-carregamento da próxima faixa (transições sem engasgos), reprodução direta dos arquivos offline quando baixados, foco de áudio, controles na notificação/tela de bloqueio e pausa automática quando um vídeo é iniciado (e vice-versa).

## Recursos principais (vídeo)

- **Reprodução rápida com SmartTube (`MediaServiceCore` V2)**: múltiplos clientes Innertube, solver de cipher **EJS** e minter de PoToken **BgUtils/BotGuard** em WebViews ocultas. O primeiro vídeo após abrir o app começa em poucos segundos.
- **Busca e autocomplete instantâneos**: com SmartTube selecionado, pesquisa (`loadSearch`) e sugestões (`suggestqueries.google.com`) vão direto via OkHttp, sem precisar acordar o runtime QuickJS no cold start.
- **Login opcional via FUTO / GrayJay**: disponível em *Configurações → Vídeo → YouTube Account (Optional)* via WebView (`GrayJayLoginActivity`), mantendo cookies e credenciais apenas no dispositivo.
- **Sincronização real da conta Google (FUTO)**:
  - **Home e Shorts personalizados** pelo feed da conta logada (com carregamento inicial rápido e prefetch em segundo plano).
  - **Inscrições** e **Histórico** sincronizados automaticamente nas abas do app.
  - **Playlists públicas e privadas** (incluindo *Assistir mais tarde / `WL`*), com leitura autenticada via `SAPISIDHASH` e ocultação automática de playlists vazias/inacessíveis.
  - **Ações reais na conta**: botão **Salvar** espelha no *Assistir mais tarde (`WL`)* e **Inscrever/Desinscrever** espelha diretamente no YouTube (`GrayJayAccountClient.kt`).
- **Chat ao vivo interativo**: em transmissões ao vivo, o painel de comentários vira **Live chat** com polling guiado pelo servidor via MediaServiceCore e envio de mensagens via cookies Web (com aviso claro quando o chat é exclusivo para membros).
- **Shorts interativos**: rolagem infinita, curtida (com duplo toque), salvar em playlist, comentários e respostas direto no app.
- **Notificações reais do YouTube**: sino integrado na dock com leitura persistida e abertura direta no comentário quando aplicável.
- **Categorias personalizadas**: abas **Ao vivo**, **Notícias** e **Jogos** alimentadas pelo feed TV OAuth2 quando conectado.
- **Qualidade por tipo de conexão**: defina resoluções padrão independentes para **Wi-Fi** e **dados móveis**.
- **Tradução offline de comentários (ML Kit)**: botão de traduzir em comentários em outro idioma (baixa o par de idiomas uma vez e depois traduz 100% no aparelho).
- **Canais e playlists no idioma do aparelho**: `FluxTubeDownloader` fixa `Accept-Language`, cookie `PREF` e `context.client.hl` no locale do dispositivo; playlists carregam via extractor nativo (com fallback autenticado FUTO para privadas/`WL`).
- **Player nativo e PiP aprimorado**: ExoPlayer compartilhado entre inline, tela cheia e Picture-in-Picture, com rotação automática para paisagem, retomada confiável ao maximizar o PiP e parada automática ao fechar o app nos Recentes.
- **Build automático via GitHub Actions**: workflows em [.github/workflows/android-ci.yml](.github/workflows/android-ci.yml) e [.github/workflows/android-draft-release.yml](.github/workflows/android-draft-release.yml) geram os APKs (`release` assinado por ABI) automaticamente ao subir tags `v*`.

## Como os motores se dividem (modo SmartTube + login FUTO)

| Área | Motor |
| --- | --- |
| Login e sessão | GrayJay / FUTO (`GrayJayAuthStore`) |
| Feed Home e Shorts | GrayJay / FUTO (personalizado pela conta) |
| Streaming (vídeo/áudio) | SmartTube V2 → ExoPlayer |
| Busca e sugestões | SmartTube V2 |
| Comentários e chat ao vivo | SmartTube V2 (fallback GrayJay) |
| Canais e playlists públicas | NewPipe Extractor (locale do aparelho) |
| Playlists privadas (`WL`), Salvar, Inscrever | InnerTube autenticado (`GrayJayAccountClient` + `SAPISIDHASH`) |
| **KEVTUNE** — Catálogo, Home, Explorar, Busca, Rádio | YouTube Music InnerTube (`WEB_REMIX` em `KevTuneMusicClient.kt`) |
| **KEVTUNE** — Letras sincronizadas | [LRCLIB](https://lrclib.net) (LRC com timestamps) + fallback YouTube Music |
| **KEVTUNE** — Downloads e músicas offline | `KevTuneDownloadStore.kt` + `KevTuneDownloadService` (Músicas, Álbuns, Artistas e Playlists) |
| **KEVTUNE** — Reprodução de áudio em segundo plano | Media3 ExoPlayer dedicado (`KevTuneAudioPlayer.kt`) via `SmartTubeEngine` + arquivos offline |

## Estrutura principal

- `assets/grayjay/` — `YoutubeScript.js`, `YoutubeConfig.json`, `qjs-bootstrap.js`, `host-bridge.js` e `kev-adapter.js` (adaptador para o contrato `NewPipe*Resp`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/grayjay/` — `GrayJayEngine.kt`, `GrayJayMethodHandler.kt`, `GrayJayAuthStore.kt`, `GrayJayLoginActivity.kt`, `GrayJayAccountClient.kt` (InnerTube autenticado com `SAPISIDHASH`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/smarttube/` — `SmartTubeEngine.kt` (stream, busca, sugestões, comentários e live chat), `SmartTubeCipherSolver.kt` (EJS), `SmartTubePoTokenMinter.kt` (BgUtils/BotGuard), `HiddenWebRuntime.kt`, `SmartTubeMethodHandler.kt`.
- `android/app/src/main/assets/smarttube/` — `yt.solver.lib.min.js`, `yt.solver.core.js` (EJS) e `bgutils.js` (MIT).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/kevtune/` — `KevTuneMusicClient.kt` (InnerTube `WEB_REMIX` híbrido, LRCLIB e exclusão de playlists), `KevTuneDownloadStore.kt` (downloads offline persistentes e metadados de álbuns/playlists), `KevTuneAudioPlayer.kt` (ExoPlayer só de áudio) e `KevTuneMethodHandler.kt`.
- `lib/core/app_mode.dart`, `lib/core/player/kevtune_player_controller.dart`, `lib/core/services/kevtune_download_service.dart`, `lib/domain/kevtune/`, `lib/infrastructure/kevtune/` e `lib/presentation/kevtune/` — modo KEVTUNE, downloads organizados por abas, fila, rádio automático, letras sincronizadas e telas *glass*.
- `lib/core/services/futo_account_sync_service.dart` — sincronização de inscrições, histórico, playlists, *Assistir mais tarde* e inscrições na conta FUTO.
- `lib/infrastructure/smarttube/smarttube_channel.dart`, `lib/infrastructure/grayjay/grayjay_channel.dart`, `lib/infrastructure/newpipe/newpipe_channel.dart` — pontes Dart e roteamento.

## Licenças

- Base do app (FluxTube): **GPL-3.0** (`LICENSE`)
- Plugin YouTube da GrayJay: **AGPL-3.0** (`assets/grayjay/LICENSE.grayjay-plugin`)
- MediaServiceCore (fork HydeYYHH): **GPL-3.0**
- Solver EJS: domínio público (`android/app/src/main/assets/smarttube/LICENSE-ejs.txt`)
- BgUtils: **MIT** (`android/app/src/main/assets/smarttube/LICENSE-bgutils.txt`)
