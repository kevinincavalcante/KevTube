# KevTube — Visão Geral e Mapa do Projeto

O **KevTube** é um fork do **FluxTube** (GPL-3.0) que mantém a interface Flutter e o player nativo Media3/ExoPlayer, mas adiciona como motor principal o plugin oficial de YouTube do **FUTO GrayJay** (`futo-org/grayjay-plugin-youtube`, AGPL-3.0) rodando localmente no Android via **QuickJS**.

## Documentos desta pasta

- [00-visao-geral.md](./00-visao-geral.md) — Mapa de alto nível, pastas e motores
- [01-motor-grayjay-quickjs.md](./01-motor-grayjay-quickjs.md) — Runtime QuickJS, bridge HTTP/Auth, cache, região `BR` e adaptador JSON
- [02-player-e-streaming.md](./02-player-e-streaming.md) — Player nativo Media3/ExoPlayer, chunking Range de 2 MB e buffering
- [03-ci-cd-e-releases.md](./03-ci-cd-e-releases.md) — GitHub Actions, keystore, releases assinadas e Obtainium

## Arquitetura em camadas

```mermaid
flowchart TD
    UI["Flutter UI (FluxTube)<br/>Home · Busca · Watch · Shorts · Inscrições"]
    BLOC["BLoC & Serviços Dart<br/>SettingsBloc · SearchBloc · HomeRecommendationImpl"]
    ROUTE{"Motor selecionado<br/>(sem fallback silencioso)"}
    GJ["GrayJayChannel<br/>MethodChannel /grayjay"]
    NP["NewPipeChannel<br/>MethodChannel /newpipe"]
    INV["Invidious API<br/>HTTP direto"]
    QJS["Android Kotlin: GrayJayEngine<br/>QuickJS-KT + OkHttp + AuthStore"]
    JS["Assets JS<br/>qjs-bootstrap · host-bridge · YoutubeScript · kev-adapter"]
    EXO["Player Nativo Media3 / ExoPlayer<br/>NewPipeExoPlayerView · ShortExoPlayerView<br/>YouTubeChunkedHttpDataSource (2 MB)"]

    UI --> BLOC --> ROUTE
    ROUTE -->|GrayJay| GJ --> QJS --> JS
    ROUTE -->|NewPipe| NP
    ROUTE -->|Invidious| INV
    GJ --> EXO
    NP --> EXO
```

## Motores independentes

O app suporta **3 fontes separadas**, sem fallback automático silencioso entre elas:

| Motor | Onde roda | Login Google | Feed de Shorts |
|---|---|---|---|
| **GrayJay (FUTO)** | No aparelho (QuickJS + OkHttp) | Opcional (WebView nativa) | `source.getShorts()` com paginação |
| **NewPipe Extractor** | No aparelho (Java/Kotlin) | Não | Aba *Shorts* dos canais inscritos |
| **Invidious** | Servidor remoto | Não | Não suportado |

## Mapa de pastas principais

```text
kevtube/
├── .github/workflows/
│   ├── android-draft-release.yml   # Build assinado e publicação de Release (tags v*)
│   └── android-ci.yml              # Validação em PRs / execução manual
├── android/app/src/main/kotlin/com/fazilvk/fluxtube/
│   ├── MainActivity.kt             # Registra canais MethodChannel e PlatformViews
│   ├── grayjay/
│   │   ├── GrayJayEngine.kt        # Runtime QuickJS, OkHttp, caches e warmup
│   │   ├── GrayJayMethodHandler.kt # Ponte Flutter ↔ GrayJayEngine + login
│   │   ├── GrayJayAuthStore.kt     # Cookies persistidos da conta Google + jars isolados
│   │   └── GrayJayLoginActivity.kt # WebView opcional de login do YouTube
│   └── player/
│       ├── NewPipeExoPlayerView.kt       # Player principal (vídeos/lives)
│       ├── ShortExoPlayerView.kt         # Player dedicado de Shorts (looping + preload)
│       └── YouTubeChunkedHttpDataSource.kt # Downloads em chunks HTTP Range de 2 MB
├── assets/grayjay/
│   ├── YoutubeScript.js            # Plugin YouTube oficial do GrayJay
│   ├── YoutubeConfig.json          # Configurações padrão e spec de autenticação
│   ├── qjs-bootstrap.js            # Polyfills Web/QuickJS (URL, btoa/atob, TextEncoder, timers)
│   ├── host-bridge.js              # Classes/APIs de contrato do GrayJay (http, Pager, etc.)
│   └── kev-adapter.js              # Traduz objetos do GrayJay para o contrato JSON do FluxTube
├── lib/
│   ├── core/                       # Enums, DI, AppInfo, operações de tempo/matemática
│   ├── domain/                     # Modelos e interfaces (watch, search, channel, etc.)
│   ├── infrastructure/
│   │   ├── grayjay/                # GrayJayChannel (Dart)
│   │   ├── newpipe/                # Roteamento por motor e timing logs
│   │   └── home_recommendation/    # Feed da Home (getHomeFeed logado ou busca local)
│   ├── application/                # BLoCs (settings, search, channel, trending, etc.)
│   └── presentation/               # Telas Flutter (Home, Watch, Shorts, Search, Settings)
└── Arquitetura/                    # Este mapa de documentação
```
