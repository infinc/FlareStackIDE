# LSP Client

Language Server Protocol（LSP）の言語サーバーとつないで、コードの意味を理解した機能を使えるようにするプラグインです。

## 対応している言語と準備

使う言語の言語サーバーをインストールしてください（同じ行に複数あるときは左から順に探します）。

| 言語 | 拡張子 | 言語サーバー | インストールの例 |
|---|---|---|---|
| Python | `.py` `.pyi` `.pyw` | Pyright / basedpyright / python-lsp-server | `pip install pyright` |
| TypeScript / JavaScript | `.ts` `.tsx` `.mts` `.cts` `.js` `.jsx` `.mjs` `.cjs` | typescript-language-server | `npm install -g typescript typescript-language-server` |
| Swift | `.swift` | sourcekit-lsp | Xcode か `xcode-select --install` |
| Rust | `.rs` | rust-analyzer | `rustup component add rust-analyzer` |
| Go | `.go` | gopls | `go install golang.org/x/tools/gopls@latest` |
| C / C++ / Objective-C | `.c` `.h` `.cpp` `.cc` `.cxx` `.hpp` `.hh` `.hxx` `.m` `.mm` | clangd | Xcode か `xcode-select --install` |
| Ruby | `.rb` `.rake` | ruby-lsp / solargraph | `gem install ruby-lsp` |
| PHP | `.php` | intelephense / phpactor | `npm install -g intelephense` |
| シェルスクリプト | `.sh` `.bash` | bash-language-server | `npm install -g bash-language-server` |
| Lua | `.lua` | lua-language-server | `brew install lua-language-server` |

ログインシェル（zsh）の `PATH` から探すので、ターミナルで使えるコマンドならそのまま動きます。見つからないときは、言語ごとに一度だけ通知します。別のコマンドを使うときは、設定の「（言語）のコマンド」に書いてください（例: `/opt/homebrew/bin/pyright-langserver --stdio`）。

## 言語サーバーと実行環境の管理

右上の脳のボタン（またはコマンドパレットの「LSP: 言語サーバーを管理」）で、下に一覧を開きます。

| 種類 | このプラグインから入れられるもの | 取得元 |
|---|---|---|
| 言語サーバー | Pyright / typescript-language-server（TypeScript 同梱）/ rust-analyzer / clangd / gopls | npm registry、GitHub Releases、Go モジュール |
| 実行環境 | Node.js / Python / Go | nodejs.org、python-build-standalone、go.dev |

- 版は固定で、ダウンロードしたファイルは大きさと SHA-256 を確かめます（npm は lockfile の `integrity`、gopls は Go の sumdb）。
- `~/Library/Application Support/FlareStackIDE/Tools/` に入ります。自分で入れたものは変更も削除もしません。
- このIDEで入れた言語サーバーは、自分で入れたものより先に使います（プロジェクトの設定と「（言語）のコマンド」はさらに優先します）。
- ターミナルや Runner では自分で入れたコマンドが先で、ないときだけ `Tools/bin/` のものを使います。
- 一緒に必要なもの（Pyright と typescript-language-server は Node.js、gopls は Go）も入れます。使われている間は削除できません。
- Swift・Ruby・PHP・シェルスクリプト・Lua は、これまでどおりインストールのコマンドを実行します。

## できること

| 機能 | 操作 |
|---|---|
| 診断 | エラーと警告に波線を引きます |
| ホバー | 名前の上でマウスを1秒止めると、型や説明を表示します（診断があれば一緒に出します） |
| 定義へ移動 | F12 か ⌘クリック。別のファイルなら開きます |
| 参照を検索 | ⇧F12。一覧から選ぶとその場所へ移動します |
| 名前の変更 | F2。プロジェクト全体の該当箇所を書き換えます。通知の「元に戻す」で戻せます |
| クイックフィックス | カーソルの行に診断があると右端に電球が出ます。電球か ⌥↩ で「import を追加」などの修正候補を一覧にし、選ぶと適用します。通知の「元に戻す」で戻せます |
| シンボル一覧 | Outline プラグインが入っていれば、言語サーバーのクラス・関数の一覧をアウトラインに渡します |
| import の整理 | コマンドパレットの「LSP: import を整理」。言語サーバーが対応していれば、未使用の削除や並べ替えを一度に行います |
| 呼び出し階層 | 「LSP: 呼び出し階層」。カーソルの関数を呼んでいる関数と、呼んでいる関数を一覧にします |
| 応答なしの検出 | 言語サーバーが10秒以上答えないと、通知の「再起動」で立て直せます |
| 補完 | Interpolate Variable プラグインが入っていれば、言語サーバーの候補を先頭に出します |

どの操作もコマンドパレット（⌘⇧P）の「LSP: …」から実行でき、Shortcut プラグインでキーを割り当てることもできます。「LSP: 言語サーバーを再起動」でサーバーを起動し直せます。

## プロジェクトごとの設定

プロジェクトの `.flarestack/lsp.json` に、言語ごと（`python` `typescript` `swift` `rust` `go` `clang` `ruby` `php` `shell` `lua`）の設定を書けます。コマンドパレットの「LSP: プロジェクトの設定ファイルを開く」で、なければ雛形を作ります。

| 項目 | 内容 |
|---|---|
| `command` / `args` | 使う言語サーバー。プラグインの設定より優先します |
| `initializationOptions` | 起動時に言語サーバーへ渡す設定 |
| `settings` | `workspace/configuration` の問い合わせへの答えと、起動後の `didChangeConfiguration` |

ファイルを書き換えると通知が出るので、「再起動」で反映します。

## Swift のプロジェクト

sourcekit-lsp はビルドの設定がないと1ファイルだけで解析するため、同じモジュールの別ファイルにある型が「Cannot find 'X' in scope」と誤ってエラーになります。プロジェクトに `Package.swift`・`compile_commands.json`（ルートか `build/`）・`compile_flags.txt`・`buildServer.json` のどれもないときは、フォルダごとに1つのモジュールとみなした `compile_commands.json` を `~/Library/Application Support/FlareStackIDE/LSP/` に作って sourcekit-lsp に渡します。別のモジュールを `import` するなど、これで足りないときはビルドツールで `compile_commands.json` を出力してください。

言語サーバーの起動・通信・診断の変換はバックグラウンドで行うので、大きなファイルでも入力が止まりません。

言語サーバーはプロジェクトと言語の組ごとに1つ起動し、そのプロジェクトのウィンドウをすべて閉じると終了します。

## Code Scanner と一緒に使うとき

両方入れても競合しないようにしています。

- 波線・右上の数・問題フィード・ミニマップの印は Code Scanner がまとめて表示します（問題フィードには出元の `Pyright` などが付きます）
- 言語サーバーが動いているファイルでは、Code Scanner の外部ツールによる検査（`python3` の構文チェックなど）を止め、同じエラーが二重に出ないようにします。全角スペースやマージ競合の印など、Code Scanner だけが見つけるものは引き続き表示します
- ホバーのポップアップは1つにまとめ、言語サーバーの診断と型の情報を一緒に出します
- どちらかを外すと、残った方だけで元どおりに動きます

## 更新履歴

### v1.13

- 名前の変更などの複数ファイルの編集を、失敗したらすべて元に戻すように変更
- UTF-8 以外の文字コードのファイルも、元の文字コードのまま書き換えるように変更
- 同じファイルを複数の画面で開いたときの同期に対応
- 言語サーバーを「プロセスの一覧」に表示

### v1.12

- 右上の脳のボタンから、言語サーバーと Node.js / Python / Go をインストール・更新・アンインストールできるように（`network` の権限を追加）

### v1.11

- 「LSP: import を整理」を追加（`source.organizeImports`）
- 「LSP: 呼び出し階層」を追加（呼んでいる関数・呼ばれている関数）
- 言語サーバーが10秒以上答えないと、通知から再起動できるように
- プロジェクトの `.flarestack/lsp.json` で、言語サーバーのコマンド・起動時の設定・設定値を指定できるように

### v1.10

- 本体 v1.4.3 に合わせて作り直し

### v1.9

- 言語サーバーを XPC のワーカー（FlareStackPluginHost）の下で動かす。ワーカーが使えない本体や、ワーカーが異常終了したときは今までどおり本体のプロセスで動かす

### v1.8

- 言語サーバーが見つからないとき、通知の「インストールする」でインストールのコマンドを実行し、終わったら言語サーバーを起動する（「コマンドをコピー」も追加）
- コマンドパレットに「LSP: ワークスペースのシンボルを検索」を追加（`workspace/symbol`）

### v1.6

- Intel Mac（x86_64）への対応

### v1.5

- 言語サーバーとの通信の読み書きを、Debugger と共通の処理に変更
- シグネチャヘルプの追加。`(` や `,` を入力すると関数の引数を表示し、今の引数を強調。`)` や Esc で閉じる
- インレイヒント（型・引数名）を行末に表示する設定の追加（初期は無効）

### v1.4

- クイックフィックス（電球のボタン・⌥↩・コマンドパレット）の追加。修正の候補を選んで適用し、トーストの「元に戻す」で戻せる
- Outline にシンボル一覧（documentSymbol）を渡す機能の追加
- 言語サーバーからの変更の要求（workspace/applyEdit）への対応
- プラグイン API 4（apiVersion 4）への対応

### v1.3

- プラグイン API 3（apiVersion 3）への対応
- 行の位置の計算を本体の LineIndex に統一し、大きなファイルでの処理を軽量化

### v1.2

- Swift でビルドの設定がないプロジェクトに、フォルダ単位の `compile_commands.json` を自動で用意
- 言語サーバーの起動・通信・診断の変換をバックグラウンドで処理し、大きなファイルでも入力が止まらないよう改善

### v1.1

- TypeScript / JavaScript・Swift・Rust・Go・C / C++ / Objective-C・Ruby・PHP・シェルスクリプト・Lua に対応
- 言語ごとの言語サーバーのコマンドの設定を追加
- 言語サーバーが見つからないときに言語ごとに一度だけ通知
- プラグイン API 2（apiVersion 2）への対応
- プラグインフィードのカテゴリ「言語・補完」の追加
- インストール時に確認する権限（外部コマンドの実行・ファイルの読み書き）の追加

### v1.0

- 初版
