# plamo-server

PLaMo 3 Translate をローカルの OpenAI 互換 API として再現可能に起動するための Nix flake です。低スペックな CPU マシンでも軽快かつ低メモリで動く構成を既定としています。

## 特徴

- flake.lock と pinned `llama-cpp` により推論バイナリのバージョンを固定
- Hugging Face のリポジトリ名・コミットハッシュ・SHA-256 を `models.json` に固定し、取得時に検証
- `chat_template.jinja` を Nix store に固定し、`--jinja --no-prefill-assistant` 付きで起動
- 単体起動用アプリ、systemd user unit インストーラ、Home Manager モジュールを提供

## Intel N150 での実測比較

Intel N150（4 コア CPU・メモリ 14 GiB・`llama.cpp` v1.1.0 Alder Lake バックエンド・`-t 3`・`-c 8192` 運用 / ベンチ時は `-c 4096`・`-np 1`）で各量子化モデルを比較した結果です。`Q4_0` 系は Alder Lake 向け SIMD 最適化によりプロンプト処理が高速になり、特に独立派生版の `plamo-3-translate-0.8b-GSQ-Q4_0-MLP` が最小サイズ・最速・低メモリを両立したため既定モデルとしています。

| モデル ID | 配布元 | ファイルサイズ | pp64 (t/s) | tg48 (t/s) | 実翻訳時間 | VmRSS |
| --- | --- | --- | --- | --- | --- | --- |
| `plamo-3-translate-0.8b-gsq-q4_0-mlp` | `SU-IKA` | 480.4 MiB | 109.7 | 39.5 | 1.40–1.52s | 約 960 MiB |
| `plamo-3-translate-0.8b-q4_0` | `pfnet` | 522.2 MiB | 109.3 | 38.9 | 1.47–1.67s | 約 1032 MiB |
| `plamo-3-translate-0.8b-q4_k_s-small-output` | `SU-IKA` | 504.1 MiB | 94.8 | 36.1 | 1.48–1.65s | 約 1018 MiB |
| `plamo-3-translate-0.8b-q4_k_m` | `pfnet` | 546.6 MiB | 86.7 | 37.4 | — | — |
| `plamo-3-translate-0.8b-q3_k_m` | `pfnet` | 463.9 MiB | 77.5 | 35.7 | — | — |
| `plamo-3-translate-2b-q4_k_m` | `pfnet` | 1723.5 MiB | — | 約 11.0 | 3.38–5.88s | 約 1.5 GiB |

## 使い方

### 直接起動する

```bash
nix run github:OJII3/plamo-server
```

モデル一覧の確認や任意のモデル指定、事前ダウンロードのみを行うこともできます。

```bash
nix run github:OJII3/plamo-server -- --list-models
nix run github:OJII3/plamo-server -- --model plamo-3-translate-0.8b-q4_0 --port 8080
nix run github:OJII3/plamo-server -- --fetch-only
```

### systemd user service として常駐させる

モデルを事前取得して SHA-256 を検証したあと、`~/.config/systemd/user/plamo-translate.service` を作成して起動します。

```bash
nix run github:OJII3/plamo-server#install-systemd-user-unit
```

インストーラはパッケージを `$XDG_DATA_HOME/plamo-server/current`（既定 `~/.local/share/plamo-server/current`）へのシンボリックリンクに固定し、`nix-store --add-root` で GC ルートも張ります。unit の `ExecStart` はこの安定パス経由になるため、`/nix/store` のパスがガベージコレクションされてもサービスが起動不能になりません。`Restart=` の無限ループを避けるため `StartLimitIntervalSec=60` / `StartLimitBurst=5` も設定します。リンク先は `--bin-link` で変更できます。

起動確認は `/health` エンドポイントで行えます。

```bash
curl -sS http://127.0.0.1:8080/health
```

### Home Manager で管理する

`flake.nix` の入力に追加し、`homeManagerModules.default` を読み込みます。

```nix
{
  inputs.plamo-server.url = "github:OJII3/plamo-server";

  outputs = { home-manager, plamo-server, ... }: {
    homeConfigurations.host = home-manager.lib.homeManagerConfiguration {
      modules = [
        plamo-server.homeManagerModules.default
        {
          services.plamo-translate = {
            enable = true;
            model = "plamo-3-translate-0.8b-gsq-q4_0-mlp";
            port = 8080;
            threads = 3;
          };
        }
      ];
    };
  };
}
```

## Klein との接続例

`.runtime/pi/models.json` にローカルプロバイダを定義します。Pi の `pi-ai` は入力上限用に安全マージン 4096 トークンを差し引くため、`contextWindow` は `4096` より大きい値（`8192` など）を指定します。

```json
{
  "providers": {
    "local-plamo": {
      "baseUrl": "http://127.0.0.1:8080/v1",
      "api": "openai-completions",
      "apiKey": "unused",
      "compat": {
        "supportsStore": false,
        "supportsDeveloperRole": false,
        "supportsReasoningEffort": false,
        "maxTokensField": "max_tokens"
      },
      "models": [
        {
          "id": "plamo-3-translate-0.8b-gsq-q4_0-mlp",
          "name": "PLaMo 3 Translate 0.8B GSQ-Q4_0-MLP (local)",
          "reasoning": false,
          "input": ["text"],
          "contextWindow": 8192,
          "maxTokens": 2048
        }
      ]
    }
  }
}
```

`config/config.jsonc` の `llm.workerResultTranslate` にそのモデルを指定します。

```jsonc
"workerResultTranslate": {
  "provider": "local-plamo",
  "model": "plamo-3-translate-0.8b-gsq-q4_0-mlp",
  "targetLanguage": "ja",
  "form": "plain",
  "timeoutMs": 15000
}
```

## ライセンス

リポジトリ内のスクリプトと Nix 定義は MIT License 相当の範囲で扱えます。各モデルの重みは Preferred Networks の PLaMo Community License に従います。
