# Calico

[English](README.md) | [简体中文](README.zh-CN.md) | **日本語**

**Calico** は、純粋なネイティブ Wayland デスクトップ向けの軽量すりガラス風デスクトップシェル（**`calico-shell`**）および関連セッションエコシステムです。

コアとなる `calico-shell` は、**Zig**、**Vulkan**、独自 GPU UI ライブラリ [**zui**](https://github.com/bintis/zui) でゼロから実装されています。単一の常駐プロセスでバー、ドック、デスクトップ（壁紙・アイコン・ウィジェット）、ランチャー、コントロールセンター、3D ウィンドウ切替、ロック画面、通知、OSD、クリップボード履歴、トレイ、IME 候補ウィンドウを提供し、**Hyprland**・**niri**・**COSMIC（`cosmic-comp`）**・**umbriel** を標準サポートしています。

> **クイックスタート**：初心者向けのインストール・初期設定手順（**Nix Flake** / **Arch Linux** / **Ubuntu `.deb`** / **汎用 Linux バイナリ**対応）は **[インストールガイド（`docs/install.ja.md`）](docs/install.ja.md)** をご覧ください。

---

## 特徴

- **本物のデスクトップ（アイコン・ウィジェット・動的壁紙）**：壁紙・デスクトップアイコン（`inotify` 監視、範囲選択、配置保存、ソート、右クリックメニュー）・すりガラス製ウィジェット（時計・カレンダー・プラグインカード）・[`liuguang`](https://github.com/suluoMISS/liuguang) 動画背景を同一キャンバスに直接描画し、**デスクトップ編集モード**（`calico-shell edit`）で直感的に配置・リサイズできます。
- **GUI で即座に反映される豊富なカスタマイズ**：`calico-shell settings`（`shell.toml`）から上下左右の配置、バー／アイランド形状（角丸・ピル・斜めカット・ひし形・矢印・切り欠き・多角形エディタ・ドック横並びモード）、壁紙連動カラー、ガラス透明度、アイコンテーマ、IME スキン、ドック動作、ジニー最小化、**Flip 3D / Cover Flow / グリッド** `Alt+Tab` 切替をリアルタイムに調整できます。
- **柔軟なプラグイン＆マルチコンポジタ対応**：スクリプトだけでバーボタン、ウィジェット、ドロップダウン端末（`qqtui`）、端末配色同期（`ghostty`）、専用ワークスペース（`looking-glass`）、ライブ壁紙（`liuguang`）を追加可能。既定同梱は `liuguang` と内蔵コンポジタドライバのみで、他プラグインは **Settings → Plugins**（`OWNER/REPO`）から導入できます。
- **単一プロセス・超低リソース消費**：アイドル時ポーリングゼロ、描画後の `/proc/self/pagemap` ページ返却、フルスクリーン `dmabuf` ゼロコピー出力、単一 `zui` GPU アトラス共有により軽量に動作します（詳細は [`docs/memory.md`](docs/memory.md)）。

> **実測値とテスト環境について**：作者環境（**NixOS unstable / `seatd` / Hyprland 0.57.2 (XWayland 無効) / 4K 1.5x / AMD RX 9070 XT + LLVM 除外などの独自軽量ビルド Mesa RADV ドライバ**）での計測値は、アイドル時 **PSS 約 7.2 MiB / RSS 約 8.1 MiB**、65 分連続負荷ピーク **PSS 約 11.8 MiB / RSS 約 15.3 MiB / VRAM 約 163 MiB** です。一般的なディストリビューション標準ドライバや他ハードウェアではドライバ側のマップ領域が増えるため、実測値はこれより高くなるのが通常です。

---

## インストールと基本コマンド

既定パッケージには **`liuguang`** と内蔵コンポジタドライバ（**`hyprland`**・**`niri`**・**`cosmic`**・**`umbriel`**）のみが同梱されます：

| ディストリビューション / 方法 | クイックインストール |
|---|---|
| **Nix / NixOS (Flake)** | お試し：`nix run github:bintis/calico#calico-shell` ・ 導入：`nix profile add github:bintis/calico#calico-shell`（[Nix 詳細](docs/nix.md)） |
| **Arch Linux** | [GitHub Releases](https://github.com/bintis/calico/releases) から `.pkg.tar.zst` を取得 ・ `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` |
| **Ubuntu / Debian** | [GitHub Releases](https://github.com/bintis/calico/releases) から `.deb` を取得 ・ `sudo apt install ./calico-shell_*_amd64.deb` |
| **汎用 Linux バイナリ** | 解凍後、`bin/` と `share/` を `~/.local` または `/usr/local` へ配置 |

```bash
calico-shell                     # デスクトップシェルを起動
calico-shell settings            # グラフィカル設定を開く
calico-shell launcher toggle     # ランチャーを開閉
calico-shell lock                # 画面ロック
calicoctl state                  # サーフェス・ドライバ・サービス状態を表示
calicoctl plugins list           # 読み込み済みプラグイン一覧を表示
```

全コマンドは `calico-shell --help` / `calicoctl help`、自動起動やコンポジタ別設定は **[`docs/install.ja.md`](docs/install.ja.md)** をご参照ください。

---

## ドキュメント一覧

詳細なリファレンス・機能マトリクス・開発者向けガイドは [`docs/`](docs/) 配下の各ドキュメントに分割されています：

| ドキュメント | 内容 |
|---|---|
| [`docs/install.ja.md`](docs/install.ja.md) | 初心者向け導入手順、自動起動・キーバインド、Fcitx5 設定、トラブルシューティング（[EN](docs/install.md) · [中文](docs/install.zh-CN.md)） |
| [`docs/compositor-support.md`](docs/compositor-support.md) | 画面・モジュール一覧、Hyprland / niri / COSMIC / umbriel 対応表、既定ショートカット（英語） |
| [`docs/plugins.md`](docs/plugins.md) | プラグイン API（`plugin.toml` 仕様・設定項目・環境変数・`exec` 出力形式・サンプル・`calicoctl`） |
| [`docs/compositor-sdk.md`](docs/compositor-sdk.md) | コンポジタドライバ SDK（`driver.zig`、`sdk.Header`、`sdk.Verb`、導入チェックリスト） |
| [`docs/nix.md`](docs/nix.md) | Nix Flake 出力一覧、`calico-suite` セッションスタック、`lib.mkCalicoSession` 利用例 |
| [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md) | Fcitx5 Kimpanel 候補ウィンドウ、`Tab` グリッド（`fcitx5-calico-grid`）、カーソル追従仕様 |
| [`docs/ipc.md`](docs/ipc.md) | `calicoctl` ソケット IPC プロトコル仕様 |
| [`docs/memory.md`](docs/memory.md) | メモリ・VRAM 予算、ページ回収、ゼロコピー `dmabuf` 設計 |
| [`docs/compositors.md`](docs/compositors.md) | 各コンポジタドライバの実測ベンチマーク・リソース計測記録 |

対応コンポジタはすべて**公式の上流パッケージのまま**利用でき、改造版 WM は不要です。

---

## ディレクトリ構成

```text
flake.nix                    Nix Flake：packages、overlays、lib.mkCalicoSession
shell/                       calico-shell / calicoctl ソースコード（Zig + zui）
plugins/                     コンポジタドライバ（hyprland / niri / cosmic / umbriel）と公式プラグイン
addons/                      fcitx5-calico-grid / hypr-ime-cursor 任意アドオン
nix/                         Nix パッケージ定義とセッションスタック（calico-session.nix / calico-sessions.nix）
patches/                     アップストリーム向け任意パッチ（Hyprland / hyprbars / hymission / COSMIC）
config/                      公式セッション既定設定（calico.lua 等）
src/                         calico-login1-shim（seatd 環境向けの任意 login1 シム）
icons/                       NeoLine アイコン・アプリ/トレイ置換アイコン（icons/README.md 参照）
tools/                       自動テスト・受け入れ検証ツール
docs/                        インストールガイド、対応表、プラグイン/SDK 仕様、計測ドキュメント
```

---

## FAQ

- **X11 や XWayland に対応していますか？** いいえ。`calico-shell` は X11 ライブラリを持たない純粋なネイティブ Wayland シェルであり、XWayland 向けの最適化も行いません。
- **他のコンポジタ（Sway / River / Labwc など）は使えますか？** `wlr-layer-shell` 対応コンポジタなら基本シェル機能はそのまま動作します。ワークスペースやウィンドウ管理まで連携したい場合は [`docs/compositor-sdk.md`](docs/compositor-sdk.md) に沿ってドライバを作成できます。
- **プラグインの追加導入は必要ですか？** 既定同梱は `liuguang` と内蔵コンポジタドライバのみです。その他は `~/.config/calico-shell/plugins/` への配置または **Settings → Plugins** から導入できます。
- **Fcitx5 で Calico の候補窓を使うには？** `fcitx5-configtool` で **Kimpanel** を有効にしてください。`Tab` グリッド展開には `addons/fcitx5-calico-grid/` を併用します（[`docs/ime-kimpanel.md`](docs/ime-kimpanel.md)）。

---

## コントリビュートと PR ガイドライン

Issue や Pull Request の投稿を歓迎します。スムーズなレビューのため、コードを提出する際は以下の点にご協力ください：

1. **大きな変更は事前に Issue で相談**
   - 新機能の追加や設計変更を行う場合は、事前に Issue で方針をすり合わせておくとスムーズです（大きな PR は設計方針によりマージされない場合があります）。
2. **ローカルチェックの実行**
   - 提出前に `shell/` ディレクトリで組み込みチェックを実行してください（オフライン時は `-Dlint=false` と `zig build i18n` を併用できます）：

     ```bash
     cd shell
     zig build check
     ```

   - ユニットテスト、ファイル・行長ルール、ゼロコピー／`zlinter` チェック、i18n チェック（`shell/src/locales/` 外の CJK リテラル検出）、`git diff --check` が含まれます。
3. **コードの再利用とリソース基準の維持**
   - AI ツールの利用も問題ありませんが、提出前に既存モジュール（`shell/src/core/`、`shell/src/ui/`、コンポジタ SDK 等）を再利用しているか確認し、[`docs/memory.md`](docs/memory.md)・[`docs/compositors.md`](docs/compositors.md) のリソース基準（不要な常駐スレッド・ポーリングタイマー・リークの回避）に沿うようにしてください。

---

## ライセンス

本リポジトリは **三毛猫ライセンス（Calico License、SPDX: `LicenseRef-Calico`）** を採用しています（全文は [`LICENSE`](LICENSE)）：

- **条件**：「三毛猫には白、茶（オレンジ）、黒の三色がある。」（*"A calico cat has three colors: white, orange, and black."* / 「三花猫猫有白，橘，黑三种颜色。」）に同意すること。
- **許諾**：同意のうえ **MIT**（[`LICENSE-MIT`](LICENSE-MIT)）または **Apache-2.0**（[`LICENSE-APACHE`](LICENSE-APACHE)）から選択して利用・改変・配布できます。（この条件を含むため、形式上は標準の MIT や Apache-2.0 ではなくカスタムライセンスです。）

例外：`patches/` は各アップストリームのライセンスに従います。NeoLine アイコンは MIT（[`icons/LICENSE-NeoLine`](icons/LICENSE-NeoLine)）、`icons/tray/comm-qq.svg` と `plugins/qqtui/qq.svg` はサードパーティ素材です。プラグインは外部プログラムを起動・制御するのみで本体は同梱しません（`plugins/qqtui` → [qqtui](https://github.com/bintis/qqtui), MPL-2.0 / `plugins/liuguang` → [liuguang](https://github.com/suluoMISS/liuguang), MIT）。
