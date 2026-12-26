# プラグイン用の作業ツール

「YAYA as PLUGIN」のプラグインを、SSP を起動せずに確かめるための道具です。配布物（nar とネットワーク更新）には入りません（`.narignore` / `.updateignore`）。Windows 標準の PowerShell だけで動きます。

プラグインのフォルダを一時フォルダにコピーし、その中の `yaya.dll` を動かすので、手元のセーブデータや `icon` フォルダは変わりません。

```
powershell -NoProfile -ExecutionPolicy Bypass -File tools/plugin.ps1 [オプション]
```

| したいこと | オプション |
|---|---|
| 辞書の読み込みエラーを調べる | （なし） |
| リクエストを 1 回送る | `-Event OnMenuExec -Sender ゴースト名 -Reference 値0,値1`（NOTIFY なら `-Notify`） |
| YAYA のコードを評価する | `-Eval 'ARRAYSIZE(stamplist)'` |
| 手元のセーブデータのコピーを使う | `-WithSave` |
| テストをまとめて流す | `-Scenario tools/scenario.json`（応答も見るなら `-ShowResponse`） |
| 別の yaya.dll で試す | `-Dll <yaya.dll のパス>` |

- `scenario.json`: スタンプ帳のテスト。辞書や yaya.dll を変えたら流してください。
- `scenario_noicon.json`: `icon` フォルダが無いときのテスト。

シナリオの書式と終了コードは `plugin.ps1` の先頭にあります。`plugin.ps1` はスタンプ帳に依存しないので、ほかのプラグインでは `tools/` に置いて、シナリオだけ書き換えれば使えます。
