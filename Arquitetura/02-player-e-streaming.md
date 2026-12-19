# Player Nativo e Streaming

O KevTube usa **Media3 / ExoPlayer 1.4.1** em Android nativo, exposto ao Flutter via `PlatformView`.

## Componentes

| Arquivo | Papel |
|---|---|
| [NewPipeExoPlayerView.kt](../android/app/src/main/kotlin/com/fazilvk/fluxtube/player/NewPipeExoPlayerView.kt) | Player principal (`NewPipeSharedExoPlayer`), compartilhado entre Watch, miniplayer e PiP. |
| [ShortExoPlayerView.kt](../android/app/src/main/kotlin/com/fazilvk/fluxtube/player/ShortExoPlayerView.kt) | Player independente para o feed vertical de Shorts (permite preload do próximo Short com `REPEAT_MODE_ONE`). |
| [YouTubeChunkedHttpDataSource.kt](../android/app/src/main/kotlin/com/fazilvk/fluxtube/player/YouTubeChunkedHttpDataSource.kt) | Intercepta URLs `googlevideo.com` e baixa em chunks HTTP `Range` de **2 MB**. |

## Por que existe o `YouTubeChunkedHttpDataSource`

O CDN do YouTube (`googlevideo.com`) limita a banda de conexões HTTP abertas sem limite de byte (`Range: bytes=0-`) depois da rajada inicial — causando o clássico travamento entre **5 e 7 segundos** de reprodução.

O `YouTubeChunkedHttpDataSource` resolve isso de forma transparente para qualquer stream progressivo/merging (tanto GrayJay quanto NewPipe):
1. Ao abrir uma URL `googlevideo.com` com `length == C.LENGTH_UNSET` ou maior que 2 MB, solicita o primeiro chunk (`0` até `2 MB - 1`).
2. Lê o tamanho total real no header `Content-Range` para que o ExoPlayer nunca enxergue EOF falso e mantenha *seek* preciso.
3. Ao terminar cada chunk, abre automaticamente o próximo `Range` de 2 MB até o fim do arquivo.
4. Fica **abaixo** do `CacheDataSource` (`SimpleCache` de **256 MB** LRU em `cacheDir/exo_media`), então os chunks ficam cacheados localmente.

## Parâmetros de buffer (alinhados com o GrayJay oficial)

| Parâmetro | `NewPipeExoPlayerView` | `ShortExoPlayerView` |
|---|---|---|
| `DefaultAllocator` | `trimOnReset = true`, `64 KB` | `trimOnReset = true`, `64 KB` |
| `minBufferMs` | `10_000` (10s) | `10_000` (10s) |
| `maxBufferMs` | `60_000` (60s) | `30_000` (30s) |
| `bufferForPlaybackMs` | `500` (0,5s) | `400` (0,4s) |
| `bufferForPlaybackAfterRebufferMs` | `2_500` (2,5s) | `1_500` (1,5s) |
| `targetBufferBytes` | `-1` (orientado por tempo) | `-1` (orientado por tempo) |
| `prioritizeTimeOverSizeThresholds` | `true` | `true` |
| `setTunnelingEnabled` | desativado (evita stalls em alguns SoCs) | desativado |
| `User-Agent` | Chrome 131 desktop | Chrome 131 desktop |

> **Nota sobre logs**: a tag `[NewPipeScreenWatch]` aparece no Debug Console mesmo usando o motor GrayJay, porque ambos os motores locais compartilham a mesma tela e o mesmo player nativo.
