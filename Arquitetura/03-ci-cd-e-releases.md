# CI/CD, Keystore e Releases (Obtainium)

Não é necessário ter Flutter ou Android SDK instalados localmente para gerar APKs — todo o build e a assinatura acontecem no **GitHub Actions**.

## Workflows (`.github/workflows/`)

| Workflow | Gatilho | O que faz |
|---|---|---|
| [android-draft-release.yml](../.github/workflows/android-draft-release.yml) | Tags `v*` ou execução manual | Restaura a keystore, valida SHA-256, usa cache do Gradle, roda `flutter analyze`, compila APK universal + splits por ABI, verifica assinatura e **publica a GitHub Release** (sem `--draft`). |
| [android-ci.yml](../.github/workflows/android-ci.yml) | `pull_request` ou execução manual | Valida o projeto sem duplicar builds quando uma tag é publicada na `main`. Usa `cancel-in-progress: true`. |

## Secrets configurados no GitHub

Em **Settings → Secrets and variables → Actions**:

- `ANDROID_KEYSTORE_BASE64` — arquivo `kevtube-release.jks` em base64 (linha única)
- `ANDROID_KEYSTORE_PASSWORD` — senha da keystore
- `ANDROID_KEY_PASSWORD` — senha da chave
- `ANDROID_KEY_ALIAS` — alias (`kevtube`)
- `ANDROID_CERT_SHA256` — impressão digital SHA-256 do certificado de assinatura

> **Segurança:** a pasta local `keystore/` fica **fora** do repositório Git. Nunca faça commit de `.jks` ou senhas. Faça backup externo da chave para não perder a capacidade de atualizar o app por cima nos celulares já instalados.

## Como publicar uma nova versão

```bash
cd kevtube
git tag v0.10.1-kev.10
git push origin v0.10.1-kev.10
```

Isso dispara **apenas** o workflow `Android Draft Release`. Quando terminar:
- Os APKs assinados (`app-arm64-v8a-release.apk`, etc.) ficam disponíveis em **Releases**.
- O **Obtainium** apontado para `https://github.com/kevinincavalcante/KevTube` detecta e atualiza automaticamente.

## Dicas de troubleshooting no CI

- **Erro HTTP `429 Too Many Requests` no Maven Central**: limite temporário de taxa nos IPs compartilhados do GitHub Actions. Ambos os workflows usam `actions/cache@v4` para `~/.gradle/caches` e `~/.gradle/wrapper`; se ainda ocorrer, basta clicar em **Re-run jobs**.
- **Mudança de código gerado (`@freezed` / `@JsonSerializable`)**: o `build_runner` upstream está quebrado; prefira manter alterações em código Dart manual ou Kotlin/JS sem alterar arquivos `.freezed.dart` / `.g.dart`.
