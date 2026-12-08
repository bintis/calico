# Calico

[English](README.md) | [简体中文](README.zh-CN.md) | **日本語**

**Calico** は、純粋なネイティブ Wayland デスクトップ向けの軽量すりガラス風デスクトップシェル（**`calico-shell`**）および関連セッションエコシステムです。

コアとなる `calico-shell` は、**Zig**、**Vulkan**、独自 GPU UI ライブラリ [**zui**](https://github.com/bintis/zui) を用いてゼロから開発されています。単一の常駐プロセスでバー、ドック、デスクトップ（壁紙・アイコン・ウィジェット）、アプリランチャー、コントロールセンター、3D ウィンドウ切替、ロック画面、通知、OSD、クリップボード履歴、システムトレイ、IME 候補ウィンドウまで一括提供します。**Hyprland**、**niri**、**COSMIC（`cosmic-comp`）**、**umbriel** の 4 大 Wayland コンポジタを標準サポートし、プラグインによるデスクトップ機能や他コンポジタの拡張にも対応しています。

> **クイックスタート**：初心者向けのインストール・初期設定ガイド（**Nix Flake**、**Arch Linux**、**Ubuntu `.deb`**、**汎用 Linux バイナリアーカイブ**対応）は **[インストールガイド（`docs/install.ja.md`）](docs/install.ja.md)** をご覧ください。

---

## 特徴

- **本物のデスクトップ体験：デスクトップアイコンとウィジェット対応（Icons & Widgets）**
  ステータスバーだけを提供する多くの Wayland ツールとは異なり、`calico-shell` は完全なデスクトップレイヤーを標準搭載しています。壁紙・デスクトップアイコン・デスクトップウィジェットを同一キャンバスに直接描画するため、追加の Wayland サーフェスやテクスチャを増やしません：
  - **デスクトップアイコン**：デスクトップフォルダを `inotify` でリアルタイム監視。ドラッグによる範囲選択や `Ctrl` 複数選択、任意のグリッド位置への自由配置（座標は自動保存）、大・中・小の 3 サイズ切替、名前・更新日時・サイズ順ソート、ファイルや `.desktop` のダブルクリック起動、右クリックメニュー（新規フォルダ作成、端末を開く、名前変更、ゴミ箱へ移動、壁紙変更など）に対応しています。
  - **デスクトップウィジェット＆動的ライブ壁紙**：アナログ時計や月送り可能なカレンダーなどのすりガラス製ウィジェットを内蔵し、プラグインで任意のカスタムカード（進捗バー・アクションボタン付き）を追加できるほか、**[`liuguang`](https://github.com/suluoMISS/liuguang) プラグインによる動画・アニメーションの動的デスクトップ背景にも対応**。**インタラクティブなデスクトップ編集モード**（`calico-shell edit` または設定の「Edit desktop / 编辑桌面」）に入れば、デスクトップ上で直接ドラッグやリサイズができます。
- **豊富な DIY カスタマイズ（GUI で即時ホットリロード）**
  長い CSS や複雑なスクリプトを手書きする必要はありません。独立した設定アプリ `calico-shell settings`（`shell.toml` に保存）から、見た目と操作をリアルタイムに変更できます：
  - **多彩なバー＆ドック形状**：上下左右の 4 辺への配置、自由な高さ調整に対応。バーやアイランドの輪郭は直角・角丸・カプセル（Pill）に加え、**平行四辺形（斜めカット）、ひし形（Diamond）、矢印（Chevron）、切り欠き（Notch）、さらにカスタム多角形エディタ（Shape Board）**まで用意。独立フローティングアイランド（Separate）、トレイ内ネストカプセル（Nested）、さらに DDE 風の**ドック横並び融合モード（`beside_dock`）**も選べます。バー上の全アプレットの表示オン/オフと並び替えも自由です。
  - **マテリアル・テーマ・アニメーション**：ダーク／ライト／自動モード、壁紙からの動的アクセントカラー抽出とカスタム配色、すりガラス不透明度スライダー、GTK カラースキーム同期、アイコンテーマ切替（内蔵 NeoLine バリエーションまたはシステムアイコンテーマ）、カスタムフォントと全体文字スケール、IME 候補窓スキン、4 種類のドック外観と自動非表示、ジニー（Genie）最小化アニメーション、**Flip 3D / Cover Flow / グリッド** の 3 種類のリアルタイムサムネイル付き `Alt+Tab` ウィンドウ切替を備えています。
- **柔軟なプラグインサポート（スクリプトプラグイン＋マルチコンポジタドライバ）**
  - **コンパイル不要のスクリプトプラグイン**：`plugin.toml` と任意のスクリプトを置くだけで、バーボタン、デスクトップウィジェット、ドロップダウン端末ウィンドウ（端末 QQ `qqtui` など）、動画ライブ壁紙（`liuguang`）、端末の配色・透明度同期（`ghostty`）、アプリ専用ワークスペース（`looking-glass`）を追加可能。既定パッケージには `liuguang`（および内蔵コンポジタドライバ）のみが同梱され、その他の任意・サードパーティプラグインは必要に応じて導入（または **Settings → Plugins** から GitHub の `OWNER/REPO` 入力でワンクリック導入）できます。
  - **マルチコンポジタドライバプラグイン**：**Hyprland**、**niri**、**COSMIC（`cosmic-comp`）**、**umbriel** の 4 つのネイティブドライバを内蔵。起動時に実行中のコンポジタを自動判別し、対応機能に応じて設定画面を自動調整します。他の Wayland コンポジタもドライバプラグインを書くことで対応できます。
- **超低リソース消費（単一プロセス・フルスタック）**
  バー、ドック、デスクトップアイコン＆ウィジェット、ランチャー、コントロールセンター、3D スイッチャー、ロック画面、通知、OSD、クリップボード履歴、システムトレイ、Polkit、Fcitx5 Kimpanel IME をすべて 1 つの常駐プロセスに統合。アイドル時ポーリングゼロ、描画後に `/proc/self/pagemap` を通じてクリーンなコードページおよび CJK フォントページを安全に返却し、フルスクリーンサーフェスは `dmabuf` ゼロコピーで直接出力、複数サーフェス間で単一の [zui](https://github.com/bintis/zui)（Zig + Vulkan）GPU アトラスを共有します（詳細は [`docs/memory.md`](docs/memory.md)）。

> **実測値と作者テストマシンの実環境について（重要）**
>
> - **実測データ**：常駐アイドル時 **PSS 約 7.2 MiB / RSS 約 8.1 MiB**、65 分間の連続負荷テスト（soak）で **PSS ピーク 約 11.8 MiB / RSS ピーク 約 15.3 MiB / VRAM ピーク 約 163 MiB**。
> - **動的デスクトップ背景（`liuguang` プラグイン）**：動画・ライブ壁紙機能は **`liuguang`** プラグイン経由で実現されており、こちら自体も非常に低いリソース消費で動作します。
> - **テストマシンの実環境**：上記数値は作者個人の実機環境——**NixOS（`nixos-unstable`、`seatd`）+ Hyprland 0.57.2（XWayland 無効）+ 4K モニタ（`3840×2160`、1.5x スケール）+ AMD Radeon RX 9070 XT**——にて計測したものであり、**このマシンでは独自に改変・軽量ビルドしたグラフィックドライバ（LLVM を外し ACO のみに絞ったカスタム Mesa RADV Vulkan ドライバ、暗黙レイヤー削減など）を使用しています**。
> - **他環境に関する注意事項**：Linux プロセスの RSS / PSS や VRAM には、ユーザースペースの Vulkan ドライバがプロセス内にマップする常駐ページや内部バッファも含まれます。そのため、**他のハードウェア・別メーカー GPU・ディストリビューション標準の未改変ドライバ環境では実測値がこれより高くなるのが一般的であり、すべてのプラットフォームで同等の超低消費を保証するものではありません**。

---

## インストールとクイックスタート

初心者向けの詳しい手順（事前確認、各コンポジタの自動起動とキーバインド設定、Fcitx5 設定、トラブルシューティング）は **[`docs/install.ja.md`](docs/install.ja.md)** をご覧ください。

### 自動インストールスクリプト（`install.sh`）

OS・パッケージマネージャ・導入済みソフト（端末、通知デーモン、Fcitx5、Vulkan）・Wayland コンポジタ（`Hyprland`、`niri`、`COSMIC`、`umbriel`、`sway`）を自動判定し、最適なパッケージの導入と既定プラグイン（**`liuguang`** ＋ **`hyprland`** / 検出コンポジタ）・標準キーバインド設定まで自動で行う [`install.sh`](install.sh) を用意しています。**ユーザー設定を変更する前に必ずバックアップを作成**し、`--restore` で完全に元へ戻せます：

```bash
# GitHub から直接実行
curl -fsSL https://raw.githubusercontent.com/bintis/calico/main/install.sh | bash

# またはローカルクローンから実行
./install.sh

# 変更を加えずに検出結果のみ確認
./install.sh --status

# バックアップした元の設定を復元（任意でアンインストールも実行）
./install.sh --restore
./install.sh --restore --uninstall
```

### ディストリビューション別の手動インストール

既定パッケージには **`liuguang`** 動的壁紙プラグインと内蔵コンポジタドライバ（**`hyprland`** 等）のみが同梱されます（その他の拡張プラグインは任意導入）：

| ディストリビューション / 方法 | クイックインストール |
|---|---|
| **Nix / NixOS (Flake)** | お試し実行：`nix run github:bintis/calico#calico-shell`<br>ユーザー導入：`nix profile add github:bintis/calico#calico-shell`（NixOS は `flake.nix` に追加） |
| **Arch Linux** | [GitHub Releases](https://github.com/bintis/calico/releases) から GitHub Actions ビルド済みの `.pkg.tar.zst` を取得し、`sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` |
| **Ubuntu / Debian** | [GitHub Releases](https://github.com/bintis/calico/releases) から `.deb` を取得し、`sudo apt install ./calico-shell_*_amd64.deb` |
| **汎用 Linux バイナリ** | アーカイブを解凍し、`bin/` と `share/` を `~/.local`（`sudo` 不要）または `/usr/local` へ配置 |

よく使うコマンド早見表：

```bash
calico-shell                     # デスクトップシェルを起動
calico-shell settings            # グラフィカル設定ウィンドウを開く
calico-shell launcher toggle     # アプリランチャーを開閉
calico-shell lock                # 今すぐロック画面を表示
calico-shell clipboard toggle    # クリップボード履歴を開閉
calico-shell volume up           # 音量を上げて OSD を表示
calicoctl state                  # サーフェス・有効ドライバ・サービス状態を表示
calicoctl plugins list           # 読み込み済みプラグイン一覧を表示
```

全コマンドとオプションは `calico-shell --help` または `calicoctl help` で確認できます。

---

## 画面・コンポーネント一覧

| 画面 / モジュール | 主な機能 |
|---|---|
| **バー（Bar）** | ランチャーボタン、ワークスペース、起動中アプリ、中央カプセル（音楽・アクティブウィンドウ・天気・時計）、システムトレイ、リソース監視、タイル切替、音量、ネットワーク、通知、電源、デスクトップ表示。フル幅・ピル・多角形・ドック横並びに対応。 |
| **ドック（Dock）** | ピン留め＆実行中アプリアイコン、ウィンドウ重なり時の自動非表示、ジニー最小化アニメーション。 |
| **デスクトップ（Desktop）** | クロスフェード壁紙切替、壁紙からの動的配色抽出、デスクトップアイコン＆右クリックメニュー、デスクトップウィジェット、インタラクティブ編集モード。 |
| **ランチャー（Launcher）** | グリッド／リスト表示、アプリ検索（あいまい検索・ピンイン頭文字対応）、内蔵電卓。 |
| **コントロールセンター（Center）** | メディア制御（MPD / MPRIS / 歌詞）、カレンダー、天気、システム使用率。 |
| **ウィンドウ切替（Switcher）** | `Alt+Tab` 切替。Flip 3D（既定）、Cover Flow、グリッド表示とリアルタイムサムネイル対応。 |
| **ロック画面（Lock）** | `ext-session-lock-v1` + PAM 認証、アイドル自動ロックと画面消灯。 |
| **IME 候補ウィンドウ（IME）** | Fcitx5 Kimpanel すりガラス候補バー、`Tab` キーによる 3×3 / 複数行グリッド展開とカーソル追従。 |
| **システムサービス** | 通知デーモン（`org.freedesktop.Notifications`）、音量/輝度 OSD、クリップボード履歴、トレイメニュー、電源アニメーション（シャットダウン・再起動・ログアウト・スリープ）、ワークスペースホバープレビュー。 |

---

## 対応コンポジタと機能マトリクス

> **改造版 WM は不要**：対応するすべてのコンポジタは**ディストリビューション公式の素のパッケージ**のまま利用でき、`calico-shell` を導入するだけで動作します。起動時に現在のコンポジタを自動判定し、`calico-shell settings` でも非対応項目を自動的に非表示にします。
>
> 注：Nix セッションスタックに含まれる `hyprland-calico` は、純粋な `text-input-v3` アプリ向けの高精度カーソル座標出力（`hypr-ime-cursor`）や `hymission` 連携などの任意拡張を追加するものであり、**必須ではありません**。素の Hyprland でも主要機能はすべて動作します。

| 機能 / モジュール | Hyprland (0.57+) | umbriel | COSMIC (`cosmic-comp`) | niri | その他 `wlr-layer-shell`（Sway / River / Labwc 等） |
|---|---|---|---|---|---|
| **改造版 WM の要否** | 不要（公式版で動作。任意パッチは純 `text-input-v3` カーソル追従と `hymission` のみ） | 不要（公式版） | 不要（公式版 ≥ 1.12） | 不要（公式版） | 不要（公式版） |
| **基本デスクトップシェル**（バー、ドック、壁紙/アイコン/ウィジェット、ランチャー、コントロールセンター、通知、OSD、クリップボード、トレイ、`ext-session-lock-v1` ロック） | ✅ | ✅ | ✅ | ✅ | ✅ |
| **パネル背景すりガラスぼかし** | ✅（`layerrule blur` + `ignore_alpha`） | ✅（`ext-background-effect-v1` 角丸領域ぼかし） | ➖ 半透明ティントガラス（`cosmic-comp` はレイヤーぼかし未対応） | ✅（`ext-background-effect-v1` 角丸領域 + `xray false`） | ➖ `ext-background-effect-v1` 対応状況に依存 |
| **ワークスペース・ウィンドウ一覧連携**（切替・実行中アプリ・フォーカス/終了/移動） | ✅（固定番号・改名・プラグイン専用ワークスペース対応） | ✅（動的ワークスペース） | ✅（`ext-workspace-v1` + `zcosmic-toplevel`） | ✅（動的ワークスペース） | ❌（Plugin SDK で拡張可能） |
| **最小化・デスクトップ表示・ジニーアニメーション** | ✅ | ✅（フローティングウィンドウ） | ✅ | ❌（`niri` に最小化概念なし） | ❌ |
| **ドックのウィンドウ重なり自動非表示**（`overlap`） | ✅ | ✅ | ✅ | ❌（画面座標非公開。`always` / `never` は対応） | ❌（`always` / `never` は対応） |
| **`Alt+Tab` リアルタイムサムネイル**（Flip 3D / Cover Flow / グリッド） | ✅（`hyprland-toplevel-export-v1`） | ✅（`ext-image-copy-capture-v1`） | ✅（`ext-image-copy-capture-v1`） | ➖ アプリアイコンカード表示（単ウィンドウ取得ハンドルなし） | ❌ |
| **IME 候補ウィンドウ：すりガラス外観・スプリング動作・`Tab` 複数行グリッド** | ✅（`Tab` 展開は Fcitx5 プラグイン `fcitx5-calico-grid` のみ必要・WM 非依存） | ✅（同左） | ✅（同左） | ✅（同左） | ✅（同左） |
| **IME 候補ウィンドウ：入力カーソル追従** | ✅ Fcitx5 モジュール / XWayland で高精度追従。任意 `hypr-ime-cursor` 導入で純 `text-input-v3` も高精度追従（未導入時はウィンドウ左下） | ✅ Fcitx5 モジュール / XWayland で高精度追従。純 `text-input-v3` はフォーカスウィンドウ左下 | ✅ Fcitx5 モジュール / XWayland で高精度追従。純 `text-input-v3` はフォーカスウィンドウ左下 | ➖ 固定フォールバック位置（`niri` IPC が画面絶対座標を公開しないため） | ➖ Fcitx5 が絶対座標を返さない場合は固定位置 |
| **バーアプレット・ドロップダウン端末**（`calico.drop.*`、`qqtui` 等） | ✅（フローティング精密配置 + スライドアニメ） | ➖ 自動フローティング起動 | ➖ 通常ウィンドウ起動 | ✅（自動フローティング + ボタン直下へ精密配置） | ➖ 通常ウィンドウ起動 |
| **レイアウトモード切替**（タイル / スクロール / フロート） | ✅（全体 & ワークスペース個別） | ✅（現在のワークスペース） | ❌ | ❌（ネイティブスクロール + ウィンドウ浮動切替） | ❌ |
| **設定：GUI ディスプレイ設定** | ✅（`hyprland.lua`） | ✅（`wlr-output-management`） | ✅（`wlr-output-management`） | ✅（`wlr-output-management` + `appearance.kdl` `output` ブロック） | ➖ `wlr-output-management` 対応状況に依存 |
| **設定：コンポジタ外観・入力設定の即時同期** | ✅ 全項目同期（`hyprland.lua`） | ✅ 主要項目を IPC 即時反映 | ➖ ギャップ・ヒント枠・スナップ・入力（`cosmic-config`） | ✅ 主要項目を `appearance.kdl` で即時リロード | ❌ |
| **設定：GUI ウィンドウルール画面** | ✅（`window-rules.lua`） | ✅（`window-rules.umbriel.toml`） | ❌ | ❌ | ❌ |
| **設定：GUI ショートカット画面** | ✅ | ❌ | ❌ | ❌ | ❌ |
| **オーバービュー（Overview）連携** | ✅（シェル独自 / `hymission`） | ✅（ネイティブオーバービュー） | ❌ | ✅（ネイティブオーバービュー） | ❌ |

---

## プラグインシステム・開発ガイド (Plugin API)

`calico-shell` はアイドル時オーバーヘッドゼロの宣言的プラグインエンジンを備えており、**スクリプト／外部プログラムプラグイン**（コンパイル不要・言語不問）と **ネイティブコンポジタドライバプラグイン**（新規 Wayland コンポジタ向け Zig モジュール）の 2 種類に対応しています。導入済みプラグインは `calico-shell settings` → **Plugins** から一元管理できます（英語詳細仕様：[`docs/plugins.md`](docs/plugins.md)、[`docs/compositors.md`](docs/compositors.md)）。

### 1. 同梱プラグインと読み込みパス

#### 内蔵コンポジタドライバプラグイン（`kind = "compositor"`）

ドライバコードは `calico-shell` バイナリに組み込まれ、対応する `plugin.toml` で有効/無効を切り替えます。起動時に環境変数から現在のコンポジタを自動判定し、一致するドライバのみ起動します：

| ドライバ ID | 対象コンポジタ | 対応機能 |
|---|---|---|
| `hyprland` | **Hyprland**（0.57+） | ワークスペース、ウィンドウ、最小化、レイアウト切替、ウィンドウルール、外観・ショートカット連携、ライブサムネイル |
| `niri` | **niri** | ワークスペース、ウィンドウ一覧、ディスプレイ設定、外観同期（`appearance.kdl`）、ドロップダウン配置、ネイティブオーバービュー |
| `cosmic` | **COSMIC**（`cosmic-comp`） | ワークスペース、ウィンドウ、最小化、ディスプレイ設定、外観同期（`cosmic-config`）、ライブサムネイル |
| `umbriel` | **umbriel** | ワークスペース、ウィンドウ、最小化、レイアウト、ウィンドウルール、ディスプレイ設定、外観同期、ライブサムネイル |

#### 公式拡張プラグイン

`calico-shell` に既定で同梱・有効化されるのは **`liuguang`**（流光ライブ壁紙）と内蔵コンポジタドライバのみです。`plugins/` 配下のその他の拡張プラグインは**既定では同梱されない**ため、必要に応じて `~/.config/calico-shell/plugins/<id>/` への配置や **Settings → Plugins** から導入できます：

| プラグイン | 既定の配布状態 | 内容 |
|---|---|---|
| `plugins/liuguang` | **標準同梱・有効** | **流光ライブ壁紙**：低リソース消費の動画・画像ライブ壁紙プロバイダ＋バーメニュー（[liuguang](https://github.com/suluoMISS/liuguang) と連携）。 |
| `plugins/ghostty` | 任意導入（既定では非同梱） | **Ghostty テーマ同期**：Ghostty 端末の背景色・文字色・透明度をシェル外観と自動同期。 |
| `plugins/looking-glass` | 任意導入（既定では非同梱） | **Looking Glass**：`looking-glass-client` 専用に `LG` ワークスペースを確保し、他ウィンドウの混入を防止。 |
| `plugins/qqtui` | 任意導入（既定では非同梱） | **端末 QQ**：バーのボタンから直下に [qqtui](https://github.com/bintis/qqtui) 端末ウィンドウを開閉（Nix では別パッケージ `calico-plugin-qqtui`）。 |

#### 検索優先順と実行ルール

- **ディレクトリと ID**：各プラグインは `<id>/` フォルダ内に `plugin.toml` とスクリプトを配置します。フォルダ名がそのまま ID になります（小文字英数字と `-` を推奨）。1 セッションあたり最大 **12 個**まで読み込み可能（実行中でないコンポジタドライバは読み込まれずスロットを消費しません）。
- **3 段階の検索優先順**（同名 `<id>` は先に見つかったものが優先）：
  1. `$XDG_CONFIG_HOME/calico-shell/plugins/<id>/`（ユーザー自作または設定画面から導入した書き込み可能ディレクトリ）
  2. `$XDG_DATA_DIRS` 内の各 `<dir>/calico-shell/plugins/<id>/`
  3. `<インストール先プレフィックス>/share/calico-shell/plugins/<id>/`（パッケージ同梱の読み取り専用プラグイン。有効状態・位置・設定値は `$XDG_CONFIG_HOME/calico-shell/plugin-state/<id>.toml` へ別保存）
- **無効時のコストゼロ**：`enabled = false` のプラグインはコマンド実行・定期タイマー・ファイル監視・設定画面表示のすべてを完全にスキップします。
- **実行環境**：すべてのコマンドはプラグインディレクトリを作業ディレクトリとして `/bin/sh -c` で非同期・ノンブロッキング実行されます（`~/.local/bin`、`~/.nix-profile/bin`、`/etc/profiles/per-user/$USER/bin` が自動的に `PATH` へ追加されます）。

---

### 2. プラグインが提供できる 6 種類の機能（Contributions）

1 つのプラグインディレクトリで以下の機能を単独または組み合わせて宣言できます：

1. **バーアプレット（Bar Applet）**：バーの左・中央・右エリアにアイコン/文字・バッジ・アクセント色を表示し、左クリック・右クリック・ホイール上下・動的メニュー（最大 6 項目 + アクションボタン 2 個）を処理。`zone = "off"` にすると画面表示なしのバックグラウンド連携プラグイン（`ghostty` など）として動作します。
2. **ドロップダウン端末ウィンドウ（Dropdown Window）**：`window` コマンドを指定すると、バークリック時にボタン直下へシェル配色・透明度連動のフローティング端末（`ghostty` / `kitty` / `foot`）を展開し、再クリックで収納します（`qqtui` など）。
3. **デスクトップウィジェット（Desktop Widget）**：プライマリデスクトップ上にすりガラスカード（タイトル・サブタイトル・詳細・0〜100 進捗バー・アクションボタン 2 個）を描画。編集モード（`calico-shell edit`）で移動・リサイズ可能です。
4. **ライブ壁紙プロバイダ（Wallpaper Provider）**：`wallpaper.*` キーによりデスクトップ背面の動画／アニメーション壁紙を制御（`liuguang` など）。状態ファイル更新時にシェルが `wallpaper.media` を呼んで動的アクセントカラーを自動再生成します。
5. **専用ワークスペース予約（Reserved Workspace）**：`workspace.*` キーにより特定ウィンドウ `class` を `1..16` 番ワークスペースへ固定（`looking-glass` など）。対象ウィンドウを自動移動し、別アプリのウィンドウを退避させます。
6. **コンポジタドライバ（Compositor Driver）**：ネイティブ Zig モジュールとして新規 Wayland コンポジタのワークスペース・ウィンドウ・サムネイル・レイアウト・設定画面を統合します。

---

### 3. `plugin.toml` マニフェスト API 一覧

`plugin.toml` は 1 行 1 項目 `key = value` 形式です（`#` はコメント、文字列値は `"` で囲みます）。

#### 基本・共通キー

| キー | 型 / 値 | 既定値 | 説明 |
|---|---|---|---|
| `name` | 文字列 | プラグイン ID | バーメニューと設定画面に表示される名前 |
| `description` | 文字列 | `""` | 設定画面に表示される 1 行説明 |
| `kind` | `"applet"` \| `"widget"` \| `"both"` \| `"compositor"` | `"both"` | プラグイン種別 |
| `enabled` | `true` \| `false` | `true` | 初期有効状態（設定画面から切替可能） |
| `exec` | コマンド文字列 | `""` | 状態取得コマンド（標準出力を下記プロトコルで解析） |
| `interval_ms` | 整数（ミリ秒） | `5000` | `exec` の更新間隔。`0` は起動時・操作時のみ実行。0 以外は最小 `250` ms |
| `on_settings` | コマンド文字列 | `""` | 設定画面で任意の `option` を変更した直後に実行される同期コマンド |
| `option` | オプション定義 | — | カスタム設定項目の宣言（複数行可・最大 **8 項目**、第 4 節参照） |

#### バーアプレット・ドロップダウン端末キー

| キー | 型 / 値 | 既定値 | 説明 |
|---|---|---|---|
| `zone` | `"left"` \| `"center"` \| `"right"` \| `"off"` | `"right"` | バー上の配置エリア。`"off"` はボタン非表示のまま `exec` のみ実行 |
| `icon` | アイコン名またはファイル名 | `""` | 内蔵シンボリックアイコン名（`"sparkle"`, `"image"`, `"monitor"`, `"window"` 等）またはプラグインフォルダ内画像（`"qq.svg"` 等） |
| `icon_only` | `true` \| `false` | `false` | `true` の場合、バー上にアイコンのみ表示 |
| `on_click` / `on_right_click` | コマンド文字列 | `""` | 左クリック／右クリック時コマンド（実行直後に `exec` を再実行して即時更新） |
| `on_scroll_up` / `on_scroll_down` | コマンド文字列 | `""` | ホイール上／下スクロール時コマンド（同じく `exec` を即時更新） |
| `window` | コマンド文字列 | `""` | クリック時にドロップダウン端末内で起動・収納するコマンド |
| `terminal` | `"ghostty"` \| `"kitty"` \| `"foot"` | `"ghostty"` | ドロップダウンウィンドウで使用する端末 |
| `window_w` / `window_h` | 整数（`0..4000`） | `0` | ドロップダウンウィンドウの既定幅・高さ（px） |

> **ドロップダウンウィンドウ連動オプション**：プラグインが `key` 名に `terminal`、`window_size`（`980x640` 形式）、または `background`（`shell` でシェル配色連動 / `terminal` で端末既定色維持）を持つ `option` を宣言すると、設定画面でのユーザー選択が自動的にドロップダウンウィンドウへ反映されます。

#### デスクトップウィジェットキー

| キー | 型 / 範囲 | 既定値 | 説明 |
|---|---|---|---|
| `x` / `y` | 整数（px） | `24` / `80` | プライマリデスクトップ上の左上座標（編集モードでドラッグ変更可） |
| `w` / `h` | 整数（`w: 140..800`, `h: 80..600`） | `260` / `132` | カード幅・高さ（編集モードでリサイズ可） |

#### ライブ壁紙プロバイダ（`wallpaper.*`）・専用ワークスペース（`workspace.*`）キー

| キー | 説明 |
|---|---|
| `wallpaper.start` / `wallpaper.stop` | ライブ壁紙バックエンドを起動／無効化時に停止してサーフェスを削除 |
| `wallpaper.ready` | 準備完了ファイルまたはソケットパス（起動時は最大約 3 秒待機。`start` と `ready` の両方を宣言すると有効） |
| `wallpaper.apply` / `wallpaper.resume` | `$1` に渡されたメディアを表示／メディア未指定時に前回の表示を再開 |
| `wallpaper.media` / `wallpaper.state` | `media` は表示中メディアのパスを 1 行出力。`state` の親ディレクトリを監視し、変更時に `media` を読んで動的テーマ色を更新 |
| `workspace.class` | 専用ワークスペースを割り当てる対象アプリのウィンドウ `class`（例：`"looking-glass-client"`） |
| `workspace.name` | バーに表示するワークスペース名（ユーザー未設定時に使用、例：`"LG"`） |
| `workspace.id` | 予約するワークスペース番号 `"1"`〜`"16"`（`key` が `workspace` の `option` がある場合は設定値を優先） |

> `wallpaper.ready` と `wallpaper.state` は `~/`、`$XDG_RUNTIME_DIR`、`$XDG_STATE_HOME`、`$XDG_CONFIG_HOME`、`$XDG_CACHE_HOME`、`$XDG_DATA_HOME`、`$HOME` 展開に対応しています（未設定の XDG 変数は標準既定値を使用）。相対パスはプラグインディレクトリ基準です。

---

### 4. カスタム設定項目（`option`）の書式

1 プラグインあたり最大 **8 個**の設定項目（`choice` は最大 **8 選択肢**）を宣言できます。`calico-shell settings` が自動でトグルや選択肢 UI を描画し、`opt.<key> = "<value>"` として保存します：

```toml
# トグル（toggle）：key|表示ラベル|toggle|既定値（true または false）
option = "mute|ミュート再生|toggle|true"

# 選択式（choice）：key|表示ラベル|choice|値1=ラベル1,値2=ラベル2（先頭項目が既定値）
option = "fps|フレームレート上限|choice|30=30 fps,60=60 fps,120=120 fps"
```

ユーザーが設定を変更すると、新しい値が `CALICO_OPT_<KEY>` に反映され、`on_settings` が定義されていれば即時実行されます。

---

### 5. 実行時環境変数と `exec` 標準出力プロトコル

#### 注入される環境変数（すべてのプラグインコマンドから参照可能）

| 環境変数 | 内容 |
|---|---|
| `CALICO_PLUGIN_ID` | プラグイン ID（ディレクトリ名） |
| `CALICO_PLUGIN_DIR` | プラグインディレクトリの絶対パス |
| `CALICO_OPT_<KEY>` | 各 `option` の現在値（`<KEY>` は大文字化され英数字以外は `_` へ変換。例：`pause_fullscreen` → `CALICO_OPT_PAUSE_FULLSCREEN`） |
| `CALICO_THEME_BG` | シェル背景色（`#rrggbb`） |
| `CALICO_THEME_FG` | シェル文字色（`#rrggbb`） |
| `CALICO_THEME_ACCENT` | シェルアクセント色（`#rrggbb`、壁紙動的配色を含む） |
| `CALICO_THEME_OPACITY` | ウィンドウ背景の不透明度（`0.00`〜`1.00`） |
| `CALICO_GLASS_OPACITY` | 外観設定のすりガラス不透明度スライダー値（`0.20`〜`1.00`） |
| `CALICO_PANEL_OPACITY` | IME 候補窓などガラスパネルの不透明度（`0.00`〜`1.00`） |
| `CALICO_THEME_LIGHT` | ライトテーマなら `1`、ダークテーマなら `0` |

#### `exec` 標準出力（stdout）レンダリングプロトコル

1 行ごとに `key=value` 形式で出力します。前回と出力ハッシュが同一の場合は無駄な再描画を行いません。認識可能な `key=` 行が 1 つもない場合は、最初の非空行がそのまま `text` として表示されます：

| 出力キー | 対象 UI | 説明 |
|---|---|---|
| `text` | バー / ウィジェット | メインテキスト（バー表示＆カード見出し） |
| `sub` | ポップアップ / ウィジェット | サブタイトル（2 行目） |
| `detail` | ポップアップ / ウィジェット | 詳細テキスト（3 行目・展開表示） |
| `badge` | バーボタン | ボタン上の短いバッジ表示 |
| `icon` | バー / ウィジェット | 表示アイコン名またはファイル名を動的に上書き |
| `accent` | バー / ウィジェット | 動的アクセント色（`#rrggbb`） |
| `progress` | ウィジェット / ポップアップ | プログレスバー値（`0`〜`100` の整数） |
| `action1_label` / `action1_cmd` | ウィジェット / ポップアップ | 1 つ目のアクションボタン名と実行コマンド |
| `action2_label` / `action2_cmd` | ウィジェット / ポップアップ | 2 つ目のアクションボタン名と実行コマンド |
| `menu` | バードロップダウン | メニュー項目：`表示名\|実行コマンド`（複数行可・最大 **6 項目**） |

---

### 6. 1 分で始めるプラグイン開発・デバッグ・GitHub 公開

#### ひな形の自動生成

以下の 1 行で `~/.config/calico-shell/plugins/demo/` に動作するテンプレートを生成し、即座にホットリロードします：

```bash
calicoctl plugins scaffold demo both
```

最小構成例（`~/.config/calico-shell/plugins/my-pomodoro/plugin.toml`）：

```toml
name = "ポモドーロ"
description = "バー＋デスクトップカード作成例"
kind = "both"
zone = "right"
enabled = true
interval_ms = 5000
icon = "sparkle"
exec = "./status.sh"
on_click = "./status.sh toggle"
on_settings = "./status.sh sync"
option = "focus_min|集中時間|choice|25=25 分,45=45 分"
option = "notify|終了通知|toggle|true"
```

実行スクリプト（`chmod +x status.sh`）：

```sh
#!/bin/sh
echo "text=集中 ${CALICO_OPT_FOCUS_MIN}m"
echo "sub=テーマ色 $CALICO_THEME_ACCENT"
echo "badge=ON"
echo "progress=60"
echo "action1_label=リセット"
echo "action1_cmd=./status.sh reset"
echo "menu=開始|./status.sh start"
echo "menu=一時停止|./status.sh pause"
```

#### `calicoctl plugins` 管理・デバッグコマンド一覧

| コマンド | 内容 |
|---|---|
| `calicoctl plugins list` | 読み込み済みプラグイン一覧（種別・位置・座標・現在テキスト） |
| `calicoctl plugins reload` | プラグインディレクトリを再スキャンしてホットリロード |
| `calicoctl plugins scaffold <id> [applet\|widget\|both]` | ユーザープラグインディレクトリにひな形を作成して即座に読み込み |
| `calicoctl plugins enable <id>` / `disable <id>` | プラグインを有効化／無効化（コンポジタドライバの動的切替にも対応） |
| `calicoctl plugins zone <id> <left\|center\|right\|off>` | バー上の配置エリアを変更 |
| `calicoctl plugins move <id> <x> <y>` | デスクトップウィジェットの座標を変更 |
| `calicoctl plugins resize <id> <w> <h>` | デスクトップウィジェットのサイズを変更（有効範囲に自動クランプ） |
| `calicoctl plugins trigger <id> [click\|right\|up\|down\|action1\|action2\|window]` | 各種アクションやドロップダウンウィンドウを CLI からテスト発火 |
| `calicoctl plugins install <OWNER/REPO \| https://...>` | `git clone --depth 1` でリモートプラグインをインストール |
| `calicoctl plugins remove <id>` | ユーザー導入プラグインを削除（同梱パッケージ側には影響なし） |

#### GitHub 公開ルール（ワンクリック導入対応）

リポジトリ直下に `plugin.toml` とスクリプトを配置する（または `calico-plugin/plugin.toml` サブディレクトリに置く）だけで、ユーザーは **Settings → Plugins** に `OWNER/REPO`（または `https://...` Git URL）を入力するか `calicoctl plugins install OWNER/REPO` を実行するだけで `~/.config/calico-shell/plugins/<小文字リポジトリ名>/` へ自動導入できます。

---

### 7. コンポジタドライバプラグイン SDK（新規 Wayland コンポジタ対応）

Sway、River、Labwc など別の Wayland コンポジタをネイティブ統合したい場合は、`plugins/<id>/` に Zig のコンポジタドライバモジュールを作成します。ドライバは `const sdk = @import("shell").sdk;` のみを通じてシェルと連携し、シェル本体や設定アプリへコンポジタ固有コードを混ぜない設計になっています。

#### 必須の設計・リソース制約

- **スレッド追加禁止・ポーリング禁止**：コンポジタの IPC ソケットや Wayland fd はシェルのメイン `epoll` ループ（`loop.add(fd, ...)`）へ登録するか、`sdk.host.display`（`wl_display`）および `sdk.host.bus`（Session D-Bus）を共有利用してください。**独自スレッドの生成、定期ポーリングタイマー、再接続ビジーループは禁止です。**
- **反復起動・停止への対応**：ユーザーが実行中に `calicoctl plugins disable/enable <id>` で切り替えられるため、`start()` と `deinit()` はリークなく何度でも再実行できる必要があります。

#### コア契約（`plugins/<id>/driver.zig`）

1. **必須エクスポート**：
   - `pub const Driver = ...;`
   - `pub fn start(self: *Driver, head: *sdk.Header, gpa: std.mem.Allocator, loop: *sdk.loop_mod.Loop) void`：環境変数からコンポジタへ接続し、`head.available = true` と初期スナップショットを設定。
   - `pub fn deinit(self: *Driver) void`：fd 登録解除・クローズおよびメモリ解放。
2. **共有状態 `sdk.Header` の更新**：
   - `head.snapshot`：`workspaces`、`monitors`、`clients`、`active`（最大 32 バイトの不透明ウィンドウ ID `address`）、`serial`。最小化ウィンドウのワークスペース名は `sdk.minimized_ws`（`"special:minimized"`）、その他の特殊ワークスペース名は接頭辞 `sdk.special_ws`（`"special:"`）を使用。
   - 変更フラグ：`head.changed`、`head.title_changed`、`head.focus_changed`、`head.focus_class`、`head.opened`、`head.ime_cursor`。
   - **ライブサムネイル（任意）**：`pub fn toplevelHandle(self: *Driver, address: []const u8) ?*sdk.ToplevelHandle` を実装すると、シェル内蔵の `ext-image-copy-capture-v1` サムネイル取得パイプラインに自動接続されます。
3. **アクションメソッド（`sdk.Verb`）**：対象コンポジタが対応する同名 `pub fn` のみを実装します（未実装の Verb は安全に no-op となります。戻り値は `overviewActive` のみ `bool`、それ以外はすべて `void`）：

| カテゴリ | `sdk.Verb` メソッド一覧 |
|---|---|
| **ウィンドウ操作** | `refresh()`, `focusWindow(addr)`, `closeWindow(addr)`, `moveWindow(addr, ws_name)`, `setMinimized(addr, on, ws_id)`, `toggleMaximize(addr)`, `toggleFloat()`, `moveInstant(addr, on, ws_id, animations)`, `placeFloating(app_id, rect, edge)`, `onOpened(mode, ws_modes, launched)` |
| **ワークスペース・レイアウト** | `focusWorkspace(id)`, `showDesktop(ws_id, on, windows)`, `closeWorkspace(id, dest)`, `reserve(moves)`, `setLayoutMode(mode, hcfg)`, `setWorkspaceLayout(ws_id, mode, hcfg)` |
| **オーバービュー・入力・セッション** | `overviewActive() bool`, `overviewToggle()`, `queryCaret()`, `keyboardLayouts(out)`, `setCursor(theme, size)`, `applyConfig(cfg, force)`, `exit()` |

4. **設定画面・ウィンドウルールの任意フック**：
   - `pub const rules`（`file_name`、`caps: sdk.RuleCaps`、`render(list, writer)`）を公開すると、設定アプリの「Window Rules」ページが自動的に有効になります。
   - `pub const settings`（`@import("shell").settings` を利用）で `start`、`refresh`、`apply`、`rulesWritten`、`monitors`、`clients`、`drawExtra`、`keys` / `drawShortcuts` を任意実装できます。`caps.outputs_config = true` かつ `monitors` 未実装の場合は、汎用の `wlr-output-management` によるディスプレイ設定へ自動フォールバックします。

#### 新規コンポジタ追加の 5 ステップ

1. `plugins/<id>/plugin.toml`（`kind = "compositor"`、`compositor.driver = "<id>"`）と `plugins/<id>/driver.zig` を作成。
2. `shell/src/compositor/api.zig` の `DriverId`、`Module()`、`detect()`（環境変数検出）、`caps()`（`Caps` と `AppearanceKeys` の宣言）に `<id>` を登録。
3. `shell/build.zig` の `Driver` 列挙型（および必要に応じた専用 Wayland XML プロトコル）に `<id>` を追加（`-Dcompositors=<id>` による選択ビルド対応）。
4. `zig build test` を実行——`api.zig` 内のコンパイル時テストが `start`/`deinit` と全 `Verb` の戻り値型を自動検証します。
5. 既存実装 [`plugins/niri/`](plugins/niri/)、[`plugins/cosmic/`](plugins/cosmic/)、[`plugins/umbriel/`](plugins/umbriel/) および詳細仕様 [`docs/compositors.md`](docs/compositors.md) を参照してください。

---

## 主なショートカットキー

公式セッションの既定（および推奨）キーバインドです。`calico-shell settings` または各コンポジタの設定ファイルで自由に変更できます（Hyprland フル設定例は [`config/calico.lua`](config/calico.lua)）：

| キー | 動作 |
|---|---|
| `Super`（単押し）/ `Super+R` / `Super+/` | アプリランチャーを開閉 |
| `Alt+Tab` / `Alt+Shift+Tab` | ウィンドウ切替（Flip 3D / グリッド / Cover Flow） |
| `Super+Tab` / `Super+A` | ワークスペース一覧（Hyprland では hymission、niri ではネイティブ一覧） |
| `Super+L` | 画面ロック |
| `Super+V` | クリップボード履歴 |
| `Super+M` | アクティブウィンドウを最小化（ジニーアニメーション付き） |
| `Super+,` | `calico-shell settings` 設定ウィンドウを開く |
| `Print` / `Super+Print` | 全画面 / 範囲スクリーンショット（ファイル保存＋クリップボード） |

---

## Nix Flake とフルセッションスタック

`calico-shell` 単体導入に加え、本リポジトリの Nix Flake では任意のフル Wayland セッションスタック **`calico-suite`**（`nix/calico-session.nix` および `nix/calico-sessions.nix`）も提供しています。4 種類の `wayland-sessions` エントリ（`Calico (Hyprland)`、`Calico (niri)`、`Calico (COSMIC)`、`Calico (umbriel)`）と、純 Wayland パッチ済み Hyprland、`hyprbars`、`hymission`、`fcitx5-calico`、`fcitx5-calico-grid`、`neoline-icons`、半透明 Materia GTK テーマ、スクリーンショット補助、`calico-login1-shim` を一式まとめられます。

### Flake 出力

| 出力 | 内容 |
|---|---|
| `packages.x86_64-linux.default` | `calico-shell`（`calicoctl` と同梱プラグインを含む）。 |
| `packages.x86_64-linux.calico-suite` | フルセッションスタック（Hyprland / niri / COSMIC / umbriel の 4 セッションと関連ツール）。 |
| `packages.x86_64-linux.*` | `hyprland-calico`、`niri`、`cosmic-comp`、`umbriel`、`hypr-ime-cursor`、`fcitx5-calico`、`fcitx5-calico-grid`、`neoline-icons`、`materia-dark-trans-compact-wal`、`cutefish-icons`、`calico-plugin-qqtui`、`cosmic-files`、`cosmic-settings` も個別提供。 |
| `overlays.default` | 上記パッケージおよび COSMIC パッチ overlay（`cosmic-text-scale`、`cosmic-files-desktop`）をまとめた overlay。 |
| `lib.mkCalicoSession { pkgs; }` | 利用者自身の `pkgs` でセッションスタックを構築し、`calicoSuite`、`hyprlandCalico`、`hyprbarsCalico`、`hymissionCalico`、`calicoSessions`、`calicoLogin1Shim` 等を返却。 |

### NixOS Flake でのフルセッション利用例

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, calico, ... }:
    let
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        overlays = [ calico.overlays.default ];
      };
      session = calico.lib.mkCalicoSession { inherit pkgs; };
    in {
      # シェル単体のみ利用：pkgs.calico-shell を environment.systemPackages へ追加
      # フルセッションスタック利用：session.calicoSuite も併せて追加
    };
}
```

### ローカル個別ビルド

```bash
nix build .#calico-shell
nix build .#calico-suite
```

---

## ディレクトリ構成

```text
flake.nix                    Nix Flake：packages、overlays、lib.mkCalicoSession
install.sh                   OS・ソフト・WM 自動判定インストーラ／標準キーバインド設定・バックアップ復元スクリプト
shell/                       calico-shell および calicoctl ソース（Zig + zui）
plugins/                     コンポジタドライバ（hyprland / niri / cosmic / umbriel）と公式プラグイン
addons/
  fcitx5-calico-grid/        Fcitx5 Tab 3x3 グリッド候補アドオン
  hypr-ime-cursor/           Hyprland ネイティブ Wayland 入力カーソルプラグイン
nix/                         Nix パッケージ定義とセッションスタック（calico-session.nix / calico-sessions.nix）
patches/                     アップストリーム向け任意パッチ（Hyprland / hyprbars / hymission / COSMIC）
config/                      公式セッション既定設定（calico.lua 等）
src/                         calico-login1-shim（logind/elogind なしの seatd 向け任意 login1 シム）
icons/                       NeoLine シンボリックアイコン、アプリアイコン、トレイ置換アイコン（icons/README.md 参照）
tools/                       自動テストハーネス・受け入れテスト
docs/                        3 言語インストールガイド（install*.md）、plugins.md、compositors.md、memory.md 等
```

---

## FAQ

### X11 に対応していますか？

**No。**

`calico-shell` は純粋なネイティブ Wayland デスクトップシェルであり、`wlr-layer-shell`、`ext-session-lock-v1`、`linux-dmabuf-v1` などの Wayland プロトコルのみで構築されています。X11 ライブラリは一切リンクしておらず、X11 / Xorg セッションには対応しません。

### XWayland に対応できますか？

**No。**

Calico は X11 の歴史的負債から完全に離れた純粋な Wayland 環境を目指しており（公式 Nix セッションスタックも XWayland 無効でビルド）、シェル・公式設定ともに XWayland への対応や最適化は行いません。

### 〇〇コンポジタに対応できますか？

**自作プラグイン（コンポジタドライバ）を作成することで対応可能です。**

- 現在、**Hyprland**、**niri**、**COSMIC（`cosmic-comp`）**、**umbriel** の 4 つのコンポジタドライバを標準内蔵しています。その他の `wlr-layer-shell` 対応 Wayland コンポジタ（Sway、River、Labwc など）でも、バー・ランチャー・コントロールセンター・通知・OSD・ロック画面といった基本サーフェスはそのまま動作します。
- 別コンポジタでワークスペース切替・ウィンドウ一覧・レイアウト制御・設定連携まで統合したい場合は、[`docs/compositors.md`](docs/compositors.md) と [`docs/plugins.md`](docs/plugins.md) のドライバ契約に従い、`plugins/<id>/` 配下に `driver.zig` と `plugin.toml`（`kind = "compositor"`）を作成して拡張できます。

### プラグインは別途ダウンロードする必要がありますか？

**`liuguang` と内蔵コンポジタドライバ（`hyprland`、`niri`、`cosmic`、`umbriel`）はパッケージに標準同梱されています**（`<プレフィックス>/share/calico-shell/plugins/`）。その他の任意プラグインやサードパーティのスクリプトプラグインは既定では同梱されないため、必要に応じて `~/.config/calico-shell/plugins/<id>/` に配置するか、**Settings → Plugins** で GitHub の `OWNER/REPO`（または Git URL）を入力して導入してください。

### Fcitx5 で Calico のすりガラス候補ウィンドウを使うには？

`calico-shell` には Kimpanel D-Bus サービスが内蔵されています。通常の `fcitx5` を起動し、`fcitx5-configtool` のアドオン設定で **Kimpanel** を有効にするだけで自動的に描画を引き継ぎます。`Tab` キーによる 3×3 グリッド展開を使いたい場合は `addons/fcitx5-calico-grid/` を併用してください（詳細は [`docs/ime-kimpanel.md`](docs/ime-kimpanel.md)）。

---

## コントリビュートと PR ガイドライン

本プロジェクトはコード品質・設計の簡潔さ・リソース効率に厳しい基準を設けています。実装や Pull Request 作成前に必ず以下をご確認ください：

1. **まずは Issue での相談を推奨（すべての PR のマージは保証しません）**
   - 本プロジェクトは **すべての PR がマージされることを保証しません**。
   - 新機能の追加、構造変更、大規模なリファクタリングに着手する前に、**まず Issue を立てて目的と設計方針を相談する**ことを強く推奨します。
2. **PR 提出前に必ず全テストと Lint チェックを通過させてください**
   - 提出前に `shell/` ディレクトリで組み込みチェックを実行してください（オフライン環境では `-Dlint=false` を付け、`zig build i18n` を別途実行）：

     ```bash
     cd shell
     zig build check
     ```

   - チェック内容：全ユニットテスト、1 コードファイル 2000 行以内、追加・変更した Zig コード行 100 UTF-8 コードポイント以内、ゼロコピー（Zero-Copy）AST＆`zlinter` チェック、i18n チェック（`shell/src/locales/` 外へのハードコードされた CJK リテラル禁止）、`git diff --check` 空白チェック、およびファーストパーティコードの純増行数・関数数チェック。
3. **AI を用いてコードを書く場合の厳守事項**
   - **コードの再利用を徹底すること**：AI ツールの活用自体は問題ありませんが、提出前に必ず人間が精査し、既存モジュール（`shell/src/core/`、`shell/src/ui/`、コンポジタ SDK 等）を再利用してください。AI によるコピペ的な重複実装、似たヘルパー関数の量産、不要なラッパー層の追加は禁止です。
   - **リソース消費 Gate を悪化させないこと**：[`docs/memory.md`](docs/memory.md) および [`docs/compositors.md`](docs/compositors.md) の `Resource gates` に定められた基準を必ず守ってください。不要な常駐スレッド・定期ポーリングタイマー・再接続ビジーループ・常駐子プロセス・fd リークを増やしてはならず、`shell/tools/measure.sh` / `shell/tools/soak.sh` で計測される PSS / RSS / VRAM・アイドル起床回数・コードサイズ予算を悪化させないことが必須です。

---

## ライセンス

本リポジトリは **三毛猫ライセンス（Calico License、SPDX: `LicenseRef-Calico`）** を採用しています。全文は [`LICENSE`](LICENSE) をご覧ください：

- **条件**：「三毛猫には白、茶（オレンジ）、黒の三色がある。」（*"A calico cat has three colors: white, orange, and black."* / 「三花猫猫有白，橘，黑三种颜色。」）という文言に同意すること。
- **許諾**：上記に同意する場合、**MIT**（[`LICENSE-MIT`](LICENSE-MIT)）または **Apache-2.0**（[`LICENSE-APACHE`](LICENSE-APACHE)）のいずれかを選択して利用・改変・配布できます。
- この付加条件があるため、形式上は標準の MIT や Apache-2.0 ではなくカスタムライセンスとなります。

以下は三毛猫ライセンスの対象外です：

- `patches/`：サードパーティプロジェクトへのパッチは、対象アップストリームのライセンスに従います（COSMIC アプリ向けは GPL-3.0 など）。
- NeoLine アイコン：MIT ライセンス（[`icons/LICENSE-NeoLine`](icons/LICENSE-NeoLine) 参照）。
- `icons/tray/comm-qq.svg` および `plugins/qqtui/qq.svg`：サードパーティのロゴ素材。

プラグインは外部プログラムを起動・制御するのみで、外部プログラム本体は含みません：

- `plugins/qqtui` は [qqtui](https://github.com/bintis/qqtui)（MPL-2.0）を起動します。
- `plugins/liuguang` は [liuguang](https://github.com/suluoMISS/liuguang)（MIT）を制御します。
