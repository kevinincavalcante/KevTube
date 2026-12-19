# Motor GrayJay + QuickJS

Este documento explica como o plugin oficial do GrayJay (`YoutubeScript.js`) roda embarcado no Android dentro do KevTube.

## Fluxo de inicialização

1. `MainActivity.kt` registra o `GrayJayMethodHandler` no canal `com.fazilvk.fluxtube/grayjay`.
2. Ao inicializar, `GrayJayMethodHandler` dispara em background (`Dispatchers.IO`):
   - `engine.warmUp()` — cria o runtime QuickJS (`io.github.dokar3:quickjs-kt:1.1.4`), carrega `qjs-bootstrap.js`, `host-bridge.js`, bytecode cacheado de `YoutubeScript.js`, `kev-adapter.js` e executa `__kevEnable(config, { region })`.
   - Após **3 segundos** (para não disputar o `evalMutex` com o carregamento inicial da Home), dispara `engine.warmUpCipher()` usando o vídeo leve `jNQXAC9IVRw`. Isso pré-aquece `base.js`, `solver.grayjay.app`/`solutions.grayjay.app` e o **BotGuard**, evitando o gargalo de ~19s ao abrir o primeiro vídeo.

## Papéis dos arquivos JS (`assets/grayjay/`)

| Arquivo | Função |
|---|---|
| `qjs-bootstrap.js` | Fornece APIs que não existem no QuickJS puro (`URL`, `btoa`/`atob` com suporte a `Uint8Array`, `TextEncoder`/`TextDecoder`, `console`, `setTimeout`, ponte `__httpCall`). |
| `host-bridge.js` | Implementa o contrato esperado pelo plugin GrayJay (`bridge`, `http`, `utility`, `PlatformVideo`, `PlatformChannel`, `PlatformID`, `PagerBase`, exceções). |
| `YoutubeScript.js` | Plugin oficial do YouTube do FUTO GrayJay (Innertube, BotGuard/PoToken, cipher, busca, canais, Shorts, comentários). |
| `YoutubeConfig.json` | Metadados, configurações padrão (`useTvSamsung`, `useIOSProducer`, `useVisionOS`, `useUMP: false`) e especificação de login. |
| `kev-adapter.js` | Adapta todas as saídas do plugin para o formato JSON `NewPipe*Resp` usado pela UI do FluxTube. |

## Detalhes importantes do `GrayJayEngine.kt`

- **Execução serializada (`evalMutex`)**: o QuickJS é single-thread; por isso `HomeRecommendationImpl` limita buscas de fallback no modo GrayJay a 2 queries quando deslogado.
- **Resolução de Promises (`runJsAsyncString`)**: usa `CompletableDeferred<String>` com callbacks `__hostResolveAsync` / `__hostRejectAsync`, pois `__kevGetStreamInfo` é `async`.
- **Cache de bytecode**: salva `grayjay_youtube_<length>.qjs` em `filesDir` para acelerar reinícios.
- **Cache HTTP em disco (OkHttp, 50 MB)**: `grayjay_http_cache` reaproveita `base.js` e respostas de `solutions.grayjay.app`.
- **Cache de streams (`streamCache`, 5 min)**: separa entradas `fast` e `full` (`isFull: Boolean`). Assim o `getStreamInfoFast` nunca mascara `chapters` e `relatedStreams` do `getStreamInfo` completo.
- **Região e idioma**:
  - `deviceRegionCode()` envia o país do aparelho (fallback `BR`) para `global.langRegion` em `__kevEnable`.
  - Nas requisições `/youtubei/v1/reel/` (Shorts), sobrescreve `Accept-Language` (ex.: `pt-BR,pt;q=0.9`) e `context.client.hl`/`gl` sem alterar `langDisplay = "en"` globalmente (preservando os parsers de texto em inglês do plugin).

## Armadilhas já resolvidas no `kev-adapter.js`

- **Descrição sempre presente**: `description: d.description || null` é retornada mesmo no modo `fast`, e o objeto `d` fica em `detailsCache` (2 min) para evitar segunda chamada de `getContentDetails`.
- **Filtros de busca reais**:
  - `channels` → `source.searchChannels(query)`
  - `playlists` → `source.searchPlaylists(query)`
  - `news` → `source.search(query, '', Type.Order.Chronological, {})` (mais recentes primeiro)
- **Shorts sem ID / `watch?v=undefined`**: recupera o ID de 11 caracteres da URL da thumbnail (`/vi/<ID>/...`) quando `item.id` ou `item.url` vierem vazios/`undefined`, e busca lotes iniciais de até 6 Shorts com paginação.
- **Filtro SABR**: remove URLs `&sabr=1`, que o ExoPlayer não consegue reproduzir via `ProgressiveMediaSource`/`MergingMediaSource`.
