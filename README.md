# KevTube

Fork do [FluxTube](https://github.com/mu-fazil-vk/FluxTube) mantendo a interface e player nativo (Media3/ExoPlayer), com **múltiplos motores de extração do YouTube selecionáveis** no Android: o plugin oficial da **FUTO GrayJay** ([futo-org/grayjay-plugin-youtube](https://github.com/futo-org/grayjay-plugin-youtube)) rodando embarcado em **QuickJS** (`quickjs-kt`), o motor nativo **SmartTube/MediaServiceCore** (o mesmo core dos players SmartTube/LiTube) para reprodução rápida, **NewPipe Extractor** como alternativa on-device e **Invidious** como fonte remota. O motor de feed/login é sempre o GrayJay — incluindo o login opcional da FUTO — independente da fonte de reprodução escolhida.

## Recursos principais

- **Motor principal GrayJay (FUTO)**: extração on-device em QuickJS com suporte a BotGuard/PoToken e decifração de streams.
- **Fonte SmartTube (MediaServiceCore)**: reprodução via motor nativo Kotlin do SmartTube/LiTube — múltiplos clientes Innertube, solver de cipher EJS e minter de PoToken BgUtils em WebViews ocultas. Primeiro vídeo após abrir o app em poucos segundos, em vez dos ~20s de aquecimento do plugin JS. Home, busca, comentários e o login FUTO continuam no GrayJay.
- **Fallback automático para NewPipe**: se o solver remoto da FUTO der timeout em um player recém-lançado, as chamadas de extração caem automaticamente para o `NewPipeMethodHandler`.
- **Login opcional na conta YouTube**: disponível em *Settings → Video → YouTube Account (Optional)* via WebView (`GrayJayLoginActivity`) para personalizar o feed da Home com `source.getHome()`, mantendo credenciais apenas no dispositivo.
- **Build automático via GitHub Actions**: workflow em [.github/workflows/android-ci.yml](.github/workflows/android-ci.yml) gera os APKs (`debug` instalável direto e `release` por ABI) sem exigir SDK local.

## Estrutura da integração GrayJay

- `assets/grayjay/` — `YoutubeScript.js`, `YoutubeConfig.json`, `qjs-bootstrap.js`, `host-bridge.js` e `kev-adapter.js` (tradutor para o contrato `NewPipe*Resp`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/grayjay/` — `GrayJayEngine.kt` (QuickJS + OkHttp síncrono + cache de bytecode), `GrayJayMethodHandler.kt`, `GrayJayAuthStore.kt`, `GrayJayLoginActivity.kt`.
- `lib/infrastructure/grayjay/grayjay_channel.dart` e `lib/infrastructure/newpipe/newpipe_channel.dart` — ponte Flutter + roteamento com fallback.

## Estrutura da integração SmartTube (MediaServiceCore)

- `android/app/src/main/kotlin/com/fazilvk/fluxtube/smarttube/` — `SmartTubeEngine.kt` (sessão V2 do MediaServiceCore + mapeamento para `NewPipeWatchResp`), `SmartTubeCipherSolver.kt` (EJS), `SmartTubePoTokenMinter.kt` (BgUtils/BotGuard), `HiddenWebRuntime.kt` (WebView oculta como runtime JS), `SmartTubeMethodHandler.kt`.
- `android/app/src/main/assets/smarttube/` — `yt.solver.lib.min.js`, `yt.solver.core.js` (EJS, domínio público) e `bgutils.js` (MIT).
- `lib/infrastructure/smarttube/smarttube_channel.dart` — canal Dart; o roteamento em `NewPipeChannel` usa o SmartTube apenas para `getStreamInfo*` quando o serviço SmartTube está selecionado.

## Licenças

- Base do app (FluxTube): **GPL-3.0** (`LICENSE`)
- Plugin YouTube da GrayJay: **AGPL-3.0** (`assets/grayjay/LICENSE.grayjay-plugin`)
- MediaServiceCore (fork HydeYYHH): **GPL-3.0**
- Solver EJS: domínio público (`android/app/src/main/assets/smarttube/LICENSE-ejs.txt`)
- BgUtils: **MIT** (`android/app/src/main/assets/smarttube/LICENSE-bgutils.txt`)
