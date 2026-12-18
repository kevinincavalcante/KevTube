# KevTube

Fork do [FluxTube](https://github.com/mu-fazil-vk/FluxTube) mantendo a interface e player nativo (Media3/ExoPlayer), usando o plugin oficial de YouTube da **FUTO GrayJay** ([futo-org/grayjay-plugin-youtube](https://github.com/futo-org/grayjay-plugin-youtube)) rodando embarcado em **QuickJS** (`quickjs-kt`) como motor principal no Android, com fallback automático para **NewPipe Extractor**.

## Recursos principais

- **Motor principal GrayJay (FUTO)**: extração on-device em QuickJS com suporte a BotGuard/PoToken e decifração de streams.
- **Fallback automático para NewPipe**: se o solver remoto da FUTO der timeout em um player recém-lançado, as chamadas de extração caem automaticamente para o `NewPipeMethodHandler`.
- **Login opcional na conta YouTube**: disponível em *Settings → Video → YouTube Account (Optional)* via WebView (`GrayJayLoginActivity`) para personalizar o feed da Home com `source.getHome()`, mantendo credenciais apenas no dispositivo.
- **Build automático via GitHub Actions**: workflow em [.github/workflows/android-ci.yml](.github/workflows/android-ci.yml) gera os APKs (`debug` instalável direto e `release` por ABI) sem exigir SDK local.

## Estrutura da integração GrayJay

- `assets/grayjay/` — `YoutubeScript.js`, `YoutubeConfig.json`, `qjs-bootstrap.js`, `host-bridge.js` e `kev-adapter.js` (tradutor para o contrato `NewPipe*Resp`).
- `android/app/src/main/kotlin/com/fazilvk/fluxtube/grayjay/` — `GrayJayEngine.kt` (QuickJS + OkHttp síncrono + cache de bytecode), `GrayJayMethodHandler.kt`, `GrayJayAuthStore.kt`, `GrayJayLoginActivity.kt`.
- `lib/infrastructure/grayjay/grayjay_channel.dart` e `lib/infrastructure/newpipe/newpipe_channel.dart` — ponte Flutter + roteamento com fallback.

## Licenças

- Base do app (FluxTube): **GPL-3.0** (`LICENSE`)
- Plugin YouTube da GrayJay: **AGPL-3.0** (`assets/grayjay/LICENSE.grayjay-plugin`)
