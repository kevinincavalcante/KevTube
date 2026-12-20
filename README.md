# KevTube

Fork do [FluxTube](https://github.com/mu-fazil-vk/FluxTube) mantendo a interface moderna (*Kinetic Obsidian*) e o player nativo (**Media3 / ExoPlayer**), com **múltiplos motores do YouTube selecionáveis** no Android:

- **SmartTube (`MediaServiceCore` V2)** *(padrão)*: reprodução rápida, busca, sugestões de pesquisa, comentários e chat ao vivo em tempo real.
- **GrayJay (FUTO)**: plugin oficial ([futo-org/grayjay-plugin-youtube](https://github.com/futo-org/grayjay-plugin-youtube)) rodando embarcado em **QuickJS** (`quickjs-kt`), usado para o login opcional na conta Google/FUTO e feeds personalizados (**Home** e **Shorts**).
- **NewPipe Extractor**: alternativa on-device, usada também para páginas de canais (contagens e abas no idioma do aparelho) e playlists públicas.
- **Invidious**: fonte remota opcional.

## Recursos principais

- **Reprodução rápida com SmartTube (`MediaServiceCore` V2)**: múltiplos clientes Innertube, solver de cipher **EJS** e minter de PoToken **BgUtils/BotGuard** em WebViews ocultas. O primeiro vídeo após abrir o app começa em poucos segundos.
- **Busca e autocomplete instantâneos**: com SmartTube selecionado, pesquisa (`loadSearch`) e sugestões (`suggestqueries.google.com`) vão direto via OkHttp, sem precisar acordar o runtime QuickJS no cold start.
- **Login opcional via FUTO / GrayJay**: disponível em *Configurações → Vídeo → YouTube Account (Optional)* via WebView (`GrayJayLoginActivity`), mantendo cookies e credenciais apenas no dispositivo.
- **Sincronização real da conta Google (FUTO)**:
  - **Home e Shorts personalizados** pelo feed da conta logada (com carregamento inicial rápido e prefetch em segundo plano).
  - **Inscrições** e **Histórico** sincronizados automaticamente nas abas do app.
  - **Playlists públicas e privadas** (incluindo *Assistir mais tarde / `WL`*), com leitura autenticada via `SAPISIDHASH` e ocultação automática de playlists vazias/inacessíveis.
  - **Ações reais na conta**: botão **Salvar** espelha no *Assistir mais tarde (`WL`)* e **Inscrever/Desinscrever** espelha diretamente no YouTube (`GrayJayAccountClient.kt`).
- **Chat ao vivo (somente leitura)**: em transmissões ao vivo, o painel de comentários vira **Live chat** com polling guiado pelo servidor via MediaServiceCore.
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

## Estrutura principal

- `assets/grayjay/` — `YoutubeScript.js`, `YoutubeConfig.json`, `qjs-bootstrap.js`, `host-bridge.js` e `kev-adapter.js` (adaptador para o contrato `NewPipe*Resp`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/grayjay/` — `GrayJayEngine.kt`, `GrayJayMethodHandler.kt`, `GrayJayAuthStore.kt`, `GrayJayLoginActivity.kt`, `GrayJayAccountClient.kt` (InnerTube autenticado com `SAPISIDHASH`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/smarttube/` — `SmartTubeEngine.kt` (stream, busca, sugestões, comentários e live chat), `SmartTubeCipherSolver.kt` (EJS), `SmartTubePoTokenMinter.kt` (BgUtils/BotGuard), `HiddenWebRuntime.kt`, `SmartTubeMethodHandler.kt`.
- `android/app/src/main/assets/smarttube/` — `yt.solver.lib.min.js`, `yt.solver.core.js` (EJS) e `bgutils.js` (MIT).
- `lib/core/services/futo_account_sync_service.dart` — sincronização de inscrições, histórico, playlists, *Assistir mais tarde* e inscrições na conta FUTO.
- `lib/infrastructure/smarttube/smarttube_channel.dart`, `lib/infrastructure/grayjay/grayjay_channel.dart`, `lib/infrastructure/newpipe/newpipe_channel.dart` — pontes Dart e roteamento.

## Licenças

- Base do app (FluxTube): **GPL-3.0** (`LICENSE`)
- Plugin YouTube da GrayJay: **AGPL-3.0** (`assets/grayjay/LICENSE.grayjay-plugin`)
- MediaServiceCore (fork HydeYYHH): **GPL-3.0**
- Solver EJS: domínio público (`android/app/src/main/assets/smarttube/LICENSE-ejs.txt`)
- BgUtils: **MIT** (`android/app/src/main/assets/smarttube/LICENSE-bgutils.txt`)
