# Calico Shell インストールガイド

[English](install.md) | [简体中文](install.zh-CN.md) | **日本語** · [← README に戻る](../README.ja.md)

`calico-shell` は、軽量なすりガラス風の Wayland デスクトップシェルです。パッケージを 1 つインストールするだけで、必要なデスクトップ画面が一式そろいます：

- **デスクトップ画面**：トップ／ボトムバー、ドック、デスクトップ壁紙＆デスクトップアイコン、デスクトップウィジェット、アプリランチャー（検索・電卓付き）、コントロールセンター（メディア・カレンダー・天気・システム監視）、3D ウィンドウ切替（`Alt+Tab`）、ロック画面、通知、音量／輝度 OSD、クリップボード履歴（`Super+V`）、IME 候補ウィンドウ。
- **付属ツール**：グラフィカル設定アプリ（`calico-shell settings`）と軽量 CLI ツール（`calicoctl`）。
- **最小構成の標準プラグイン**：既定で同梱されるのは **`liuguang`**（低リソース消費の動的デスクトップ壁紙プラグイン）と内蔵コンポジタドライバ（**`hyprland`** 等）のみで、その他の任意プラグインは必要に応じて設定画面から導入できます。

---

## 1. インストール前に確認する 2 つのポイント

1. **Wayland デスクトップ／コンポジタを使用していること**（従来の X11 / Xorg セッションには非対応です）
   - **ネイティブ完全対応（ドライバ内蔵・自動検出）**：**Hyprland**（0.57+）、**niri**、**COSMIC**（`cosmic-comp`）、**umbriel**。
   - その他の `wlr-layer-shell` 対応 Wayland コンポジタ（Sway、River、Labwc など）でもバー・ランチャー・通知・ロック画面は動作します（ワークスペースやウィンドウ一覧との連携は行われません）。
   - **初心者向けヒント**：ログイン画面でパスワードを入力する前に、画面隅のセッション選択メニューから Wayland セッション（Hyprland、niri、COSMIC など）が選ばれているか確認してください。
2. **64 ビット Linux（`x86_64`）かつ Vulkan 対応 GPU ドライバがあること**
   - `calico-shell` は Vulkan でハードウェア描画を行います。過去 10 年以内の Intel / AMD / NVIDIA グラフィックスであればほぼ対応しています。

---

## 2. 自分に合ったインストール方法を選ぶ

以下のいずれかの方法でインストールしてください：

| お使いのシステム | おすすめの方法 |
|---|---|
| NixOS、または Nix パッケージマネージャ導入済み環境 | [方法 1: NixOS と Nix (Flake)](#方法-1-nixos-と-nix-flake) |
| Arch Linux / EndeavourOS / Manjaro など | [方法 2: Arch Linux (GitHub Actions ビルド済みパッケージ)](#方法-2-arch-linux-github-actions-ビルド済みパッケージ) |
| Ubuntu 26.04 LTS 以降 / 26.04 ベースの Pop!_OS など | [方法 3: Ubuntu と Debian (.deb パッケージ)](#方法-3-ubuntu-と-debian-deb-パッケージ) |
| Fedora / openSUSE / Gentoo / `sudo` 権限のない環境 | [方法 4: 汎用 Linux バイナリアーカイブ (解凍してすぐ使える)](#方法-4-汎用-linux-バイナリアーカイブ-解凍してすぐ使える) |

---

## 3. インストール手順

### 方法 1: NixOS と Nix (Flake)

NixOS や Nix を使っている場合、リポジトリの Flake からそのままインストールでき、依存ライブラリを手動で整える必要はありません。

#### 事前準備：Flake を有効化（すでに有効ならスキップ）

- **通常の Nix ユーザー**（Ubuntu / Arch / Fedora 等に Nix を入れている場合）：

  ```bash
  mkdir -p ~/.config/nix
  echo "experimental-features = nix-command flakes" >> ~/.config/nix/nix.conf
  ```

- **NixOS ユーザー**：`/etc/nixos/configuration.nix` に次が含まれていることを確認してください：

  ```nix
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  ```

#### パターン A：インストールせずに 1 行でお試し起動

現在の Wayland デスクトップ内の端末で以下を実行します：

```bash
nix run github:bintis/calico#calico-shell
```

#### パターン B：ユーザー環境へインストール（通常 Nix 向け）

```bash
nix profile add github:bintis/calico#calico-shell
```

> **ヒント**：古いバージョンの Nix で `add` サブコマンドがないと表示される場合は、代わりに次を実行してください：
> `nix profile install github:bintis/calico#calico-shell`

- **アップデート**：`nix profile upgrade calico-shell`
- **アンインストール**：`nix profile remove calico-shell`

> **Arch・Ubuntu・Fedora などで単体 Nix を使う場合**：Nix ビルドの `calico-shell` は、ディストリビューションの GPU ドライバーを使えません。ドライバーがないと、シェルは `zui canvas is not available for calico-bar` を出力し、バー・Dock・デスクトップを表示しません。[nixGL](https://github.com/nix-community/nixGL) 経由でシェルを起動してください。コンポジターの自動起動コマンドにも同じプレフィックスを付けます：
>
> ```bash
> nix run --impure github:nix-community/nixGL#nixGLIntel -- calico-shell   # Mesa ドライバー（Intel、AMD）
> ```
>
> NixOS 以外では、Nix ビルドは画面をロックできません（[FAQ 4](#4-ロック画面のパスワード認証はどう動いていますか) を参照）。ロック画面が必要な場合は、ディストリビューションのパッケージまたは tarball を使ってください。

#### パターン C：NixOS の `flake.nix` に組み込む（NixOS 長期利用向け推奨）

NixOS の `flake.nix` を開き、`calico` を `inputs` に追加して `environment.systemPackages` へ `calico-shell` を加えます：

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    calico = {
      url = "github:bintis/calico";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, calico, ... }: {
    nixosConfigurations.my-pc = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        ({ pkgs, ... }: {
          environment.systemPackages = [
            calico.packages.${pkgs.stdenv.hostPlatform.system}.calico-shell
            # 任意：端末 QQ プラグインと qqtui 本体も一緒に入れる場合は次の行のコメントを外す
            # calico.packages.${pkgs.stdenv.hostPlatform.system}.calico-plugin-qqtui
          ];
        })
      ];
    };
  };
}
```

保存後、システム設定を反映します：

```bash
sudo nixos-rebuild switch
```

---

### 方法 2: Arch Linux (GitHub Actions ビルド済みパッケージ)

GitHub Actions で自動ビルドされたネイティブ Arch パッケージ（`.pkg.tar.zst`）には、`calico-shell`、`calicoctl`、デスクトップエントリ、アイコン、4 つのコンポジタドライバ、`liuguang` プラグインが同梱されています（[第 4 章](#4-同梱プラグインと管理方法)を参照）。

#### ステップ 1：パッケージをダウンロード

[GitHub Releases ページ](https://github.com/bintis/calico/releases)（または該当バージョンの GitHub Actions 成果物）から最新の Arch パッケージを取得します（ファイル名例）：

```text
calico-shell-*-x86_64.pkg.tar.zst
```

#### ステップ 2：`pacman` で一括インストール

端末を開いてダウンロード先（通常は `~/Downloads`）へ移動し、次を実行します：

```bash
cd ~/Downloads
sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst
```

必要なランタイム依存関係（Wayland、Vulkan Loader、フォント・画像ライブラリなど）は `pacman` が公式リポジトリから自動で補完します。確認が出たら `Y` を押してください。

> **最小構成 Arch 向けヒント（Vulkan GPU ドライバ）**
>
> 最小構成で導入したばかりの Arch では、お使いの GPU に合った Vulkan ドライバが入っているか確認してください（該当する 1 つをインストール）：
> - Intel 内蔵／外部 GPU：`sudo pacman -S vulkan-intel`
> - AMD GPU：`sudo pacman -S vulkan-radeon`
> - NVIDIA プロプライエタリドライバ：`sudo pacman -S nvidia-utils`

#### アップデートとアンインストール

- **アップデート**：新しい `.pkg.tar.zst` をダウンロードして再度 `sudo pacman -U ./calico-shell-*-x86_64.pkg.tar.zst` を実行します。
- **アンインストール**：`sudo pacman -R calico-shell`

---

### 方法 3: Ubuntu と Debian (.deb パッケージ)

**Ubuntu 26.04 LTS** 以降と、それをベースにしたディストリビューション向けです。パッケージは Ubuntu 26.04 でビルドされます。calico-shell は libwayland 1.23+ と新しい Vulkan ヘッダーを必要とするため、Ubuntu 24.04 / 25.x と Debian 13 では動作しません（Nix Flake を使ってください）。`.deb` にも `calico-shell`、`calicoctl`、アイコン、4 つのコンポジタドライバ、`liuguang` プラグインが含まれています。

#### ステップ 1：`.deb` パッケージをダウンロード

[GitHub Releases ページ](https://github.com/bintis/calico/releases)から `.deb` ファイルを取得します（ファイル名例）：

```text
calico-shell_*_amd64.deb
```

#### ステップ 2：`apt` でインストール（依存関係を自動解決）

端末でダウンロード先フォルダに移動し、次を実行します：

```bash
cd ~/Downloads
sudo apt update
sudo apt install ./calico-shell_*_amd64.deb
```

> **重要**：ファイル名の先頭の `./` は **省略しないでください**。`sudo apt install ./ファイル名.deb` を使うことで不足ライブラリも自動で導入され、`dpkg -i` で依存エラーに悩むのを防げます。
> ファイルマネージャで `.deb` を右クリックし「ソフトウェアのインストールで開く」から GUI インストールすることも可能です。

#### アップデートとアンインストール

- **アップデート**：新しい `.deb` を取得して再度 `sudo apt install ./calico-shell_*_amd64.deb` を実行します。
- **アンインストール**：`sudo apt remove calico-shell`

---

### 方法 4: 汎用 Linux バイナリアーカイブ (解凍してすぐ使える)

**Fedora、openSUSE、Gentoo、Void Linux** などのディストリビューションや、`sudo`（管理者）権限のない環境に適しています。

#### アーカイブの中身

解凍すると 2 つのフォルダが入っています：

- `bin/`：本体 `calico-shell` と CLI ツール `calicoctl`。
- `share/`：同梱プラグイン（4 つのコンポジタドライバと `liuguang`、`share/calico-shell/plugins/`）、トレイ置換アイコン（`share/calico-shell/tray-icons/`）、設定アプリの `.desktop` エントリ、アイコン、ライセンスファイル。

> **重要**：`calico-shell` は自身の実行ファイル位置から `../share/calico-shell/plugins` を自動で探します。配置時は必ず **`bin` と `share` を同じプレフィックス配下に並べて配置**（例：どちらも `~/.local` 内、またはどちらも `/usr/local` 内）してください。これだけで追加の環境変数なしにプラグインとアイコンが自動認識されます。

#### ステップ 1：バイナリアーカイブをダウンロード

[GitHub Releases ページ](https://github.com/bintis/calico/releases)から汎用 Linux 圧縮ファイル（例：`calico-shell-*-x86_64-linux.tar.gz` または `.tar.zst`）を取得します。

#### ステップ 2：解凍して配置

**案 A：`~/.local` へ配置（おすすめ・`sudo` 不要）**

```bash
cd ~/Downloads
mkdir -p calico-unpack ~/.local
tar -xf calico-shell-*linux*.tar.* -C calico-unpack

if [ -d calico-unpack/bin ]; then
  cp -r calico-unpack/bin calico-unpack/share ~/.local/
else
  cp -r calico-unpack/*/bin calico-unpack/*/share ~/.local/
fi
rm -rf calico-unpack
```

`~/.local/bin` が `PATH` に含まれているか確認し、未登録なら `~/.bashrc` に追記します：

```bash
echo "$PATH" | grep -q "$HOME/.local/bin" || echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
export PATH="$HOME/.local/bin:$PATH"
```

*(シェルに `zsh` や `fish` を使っている場合は、`~/.zshrc` への追記または `fish_add_path ~/.local/bin` を実行してください。)*

**案 B：システム全体 `/usr/local` へ配置（全ユーザー・ログインマネージャから利用可能）**

```bash
cd ~/Downloads
mkdir -p calico-unpack
tar -xf calico-shell-*linux*.tar.* -C calico-unpack

if [ -d calico-unpack/bin ]; then
  sudo cp -r calico-unpack/bin calico-unpack/share /usr/local/
else
  sudo cp -r calico-unpack/*/bin calico-unpack/*/share /usr/local/
fi
rm -rf calico-unpack
```

#### 共有ライブラリの自己チェック（起動時に `.so` 不足エラーが出た場合のみ）

汎用パッケージはデスクトップ Linux で一般的な基礎ライブラリ（Wayland、Vulkan Loader、FreeType、HarfBuzz、Fontconfig、`libxkbcommon`、`libpng`、`libjpeg-turbo`、`libwebp`、PAM。plutosvg は静的リンク済み）を利用します。

もし起動時に共有ライブラリ不足エラーが出た場合は、次を実行して不足しているライブラリを確認し、お使いのディストリビューションのパッケージマネージャで追加してください：

```bash
ldd "$(command -v calico-shell)" | grep "not found"
```

#### アンインストール

`~/.local` に入れた場合：

```bash
rm -f ~/.local/bin/calico-shell ~/.local/bin/calicoctl \
      ~/.local/share/applications/com.calico.Settings.desktop \
      ~/.local/share/icons/hicolor/scalable/apps/calico-shell.svg \
      ~/.local/share/pixmaps/calico-shell.svg
rm -rf ~/.local/share/calico-shell ~/.local/share/licenses/calico-shell
```

`/usr/local` に入れた場合は `~/.local` を `/usr/local` に置き換えて先頭に `sudo` を付けて実行してください。

---

## 4. 同梱プラグインと管理方法

**`calico-shell` に既定で同梱・有効化されるのは `liuguang`（低リソース消費の動的デスクトップ壁紙）と内蔵コンポジタドライバ（`hyprland`、`niri`、`cosmic`、`umbriel`）のみです**（`<プレフィックス>/share/calico-shell/plugins/` に配置）。該当セッション以外のコンポジタドライバは休止してメモリを消費せず、その他の拡張プラグイン（`ghostty`、`looking-glass`、`qqtui`）は**既定では同梱されない**ため、必要なものだけ後から導入できます。

Nix パッケージには `taskmgr` も同梱されています。v0.1.0 の Arch・`.deb`・tarball パッケージには含まれません。

### 公式プラグイン一覧

| プラグイン | 既定の配布状態 | 役割 |
|---|---|---|
| **Hyprland サポート**（`hyprland`） | **標準同梱・有効** | ワークスペース・ウィンドウ一覧・レイアウト・ライブサムネイル・設定連携を担う Hyprland ネイティブドライバ。 |
| **流光ライブ壁紙**（`liuguang`） | **標準同梱・有効** | 低リソース消費の動画／画像ライブ壁紙プロバイダ＋バーメニュー（外部アプリ [liuguang](https://github.com/suluoMISS/liuguang) 導入後に動作）。 |
| **他コンポジタドライバ**（`niri`、`cosmic`、`umbriel`） | 標準同梱（WM 自動判定） | 該当コンポジタ以外では読み込まれずメモリ消費ゼロ。niri / COSMIC / umbriel 実行時に自動で有効化。 |
| **Ghostty テーマ同期**（`ghostty`） | 任意導入（既定では非同梱） | Ghostty 端末の背景色・文字色・すりガラス不透明度をシェルと自動同期。 |
| **Looking Glass**（`looking-glass`） | 任意導入（既定では非同梱） | 仮想マシン画面クライアント（`looking-glass-client`）専用に `LG` ワークスペースを確保。 |
| **端末 QQ**（`qqtui`） | 任意導入（既定では非同梱） | バーのボタンから端末 QQ をドロップダウン表示・収納（`qqtui` と `ghostty` / `kitty` / `foot` が必要。Nix では別パッケージ `calico-plugin-qqtui`）。 |
| **タスクマネージャー**（`taskmgr`） | Nix パッケージのみ同梱・有効 | バー、Dock、デスクトップの空いている場所を右クリックし、**タスクマネージャー**を選択する。ウィンドウの内容：プロセス、パフォーマンス、アプリの履歴、スタートアップ、ユーザー、詳細、サービス。 |

### プラグインのオン／オフとサードパーティプラグイン導入

#### GUI での操作（おすすめ・簡単）

1. 設定を開く：端末で `calico-shell settings` を実行するか、アプリランチャーで **Calico Settings** を検索します。
2. 左メニューの **Plugins**（插件）を開きます。
3. **同梱プラグインの切替と調整**：スイッチで有効／無効を切り替えたり、下部オプションを調整できます（状態は `~/.config/calico-shell/plugin-state/` に保存されるため、アップデートしても消えません）。
4. **サードパーティプラグインの導入**：**Install plugin** 欄に GitHub の `OWNER/REPO`（または Git URL）を入力して Enter を押すと、`git` で `~/.config/calico-shell/plugins/` に自動インストールされます。
5. **サードパーティプラグインの削除**：**Remove** ボタンを 2 回クリックして削除します（同梱プラグインは削除不可なので不要時はオフにしてください）。

#### CLI での操作（任意）

```bash
calicoctl plugins list              # プラグイン一覧と状態を確認
calicoctl plugins disable liuguang  # 指定プラグインを無効化
calicoctl plugins enable liuguang   # 指定プラグインを有効化
```

---

## 5. インストール後の最初のステップ：起動とショートカット設定

### 1. まず端末からテスト起動して表示を確認

Wayland デスクトップ上で端末を開き、次を実行します：

```bash
calico-shell
```

1 秒もかからず画面上部にすりガラスバー、下部にドックが表示されます。

> **ヒント**：
> - すでに `waybar`、`dunst`、`mako`、`swaync` など他のバーや通知デーモンが動いている場合は、重なりを防ぐため先に終了してください。
> - 別の通知サービスが動作中の場合は `calico-shell --replace-notifications` を付けて起動すると通知を引き継げます。
> - 別の端末から `calico-shell settings` を開けば、外観・バー形状・ウィジェット・プラグインをすぐにカスタマイズできます。

### 2. 自動起動とよく使うショートカットを設定

テスト起動がうまくいったら、お使いのコンポジタの設定ファイルへ自動起動とショートカットを追記します。

#### Hyprland の場合

Hyprland 0.57 は Lua 設定 `~/.config/hypr/hyprland.lua` だけを読みます。旧 `hyprland.conf` 形式は読みません。3 つのケースがあります：

- **新規インストール**：Hyprland は初回起動時に既定の `hyprland.lua` を書き込みます。`calico-shell` は初回起動時にこの既定ファイルを見つけます。ファイルを `hyprland.lua.calico-backup` にコピーしてから、Calico のキーをファイル末尾に追加します。他のバインドはそのまま残ります。ファイルがない場合は、Calico のキーを含む新しいファイルを書き込みます。手動編集は不要です。
- **既存の設定がある場合**：`calico-shell` はファイルを読むだけで、変更しません。オンボーディングガイドに実際のバインドと競合を表示します。キーを追加するには、ガイドの **Write recommended keys** をクリックします（先に同じバックアップを作ります）。または次のスニペットを追加します。waybar の自動起動があれば先に削除してください。
- **Hyprland を `-c <ファイル>` で起動した場合**：ガイドはそのファイルを読むだけで、書き込みません。スニペットをそのファイルに追加してください。

```lua
-- ログイン時に calico-shell を自動起動（Lua に exec-once はないため hyprland.start イベントを使う）
hl.on("hyprland.start", function ()
    hl.exec_cmd("calico-shell")
end)

-- よく使うショートカット（オンボーディングガイドの共通キーテーブルと同じ）。
-- Hyprland は同じキーのバインドをすべて実行する。pcall(hl.unbind, ...) で先に古いバインドを削除する。
pcall(hl.unbind, "SUPER + R")
hl.bind("SUPER + R",      hl.dsp.exec_cmd("calico-shell launcher toggle"))
pcall(hl.unbind, "SUPER + Return")
hl.bind("SUPER + Return", hl.dsp.exec_cmd("ghostty || kitty || foot || alacritty"))
pcall(hl.unbind, "SUPER + V")
hl.bind("SUPER + V",      hl.dsp.exec_cmd("calico-shell clipboard toggle"))
pcall(hl.unbind, "SUPER + I")
hl.bind("SUPER + I",      hl.dsp.exec_cmd("calico-shell settings"))
pcall(hl.unbind, "SUPER + E")
hl.bind("SUPER + E",      hl.dsp.exec_cmd("calico-shell edit toggle"))
pcall(hl.unbind, "SUPER + Q")
hl.bind("SUPER + Q",      hl.dsp.window.close())
pcall(hl.unbind, "ALT + Tab")
hl.bind("ALT + Tab",      hl.dsp.exec_cmd("calico-shell switcher next"))
pcall(hl.unbind, "ALT + SHIFT + Tab")
hl.bind("ALT + SHIFT + Tab", hl.dsp.exec_cmd("calico-shell switcher prev"))

-- オーバービュー：Hyprland にはネイティブのオーバービューがない。このキーには hymission プラグインが必要。
if hl.plugin and hl.plugin.hymission then
    pcall(hl.unbind, "SUPER + S")
    hl.bind("SUPER + S", function () hl.plugin.hymission.toggle("forceall") end)
end

-- 音量キー（画面 OSD 表示付き）
pcall(hl.unbind, "XF86AudioRaiseVolume")
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("calico-shell volume up"),   { locked = true, repeating = true })
pcall(hl.unbind, "XF86AudioLowerVolume")
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("calico-shell volume down"), { locked = true, repeating = true })
pcall(hl.unbind, "XF86AudioMute")
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("calico-shell volume mute"), { locked = true })
```

- ファイルに `hl.config({ autogenerated = true })` の行があれば削除してください。この行があると Hyprland は警告を表示します。
- hymission がない場合、ガイドは **Layout / Overview** カードを "Not bound" と表示します。
- `Hyprland --verify-config` でファイルを確認してください。

> **設定センターの変更を再起動後も反映するには**：`~/.config/hypr/hyprland.lua` の末尾に次を追加してください：
>
> ```lua
> local cfgDir = (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/calico-shell"
> pcall(dofile, cfgDir .. "/hyprland.lua")
> pcall(dofile, cfgDir .. "/binds.lua")
> pcall(dofile, cfgDir .. "/window-rules.lua")
> ```

#### niri の場合

設定ファイルは `~/.config/niri/config.kdl` です。2 つのケースがあります：

- **新規インストール**：niri は初回起動時に既定の `config.kdl` を書き込みます。`calico-shell` は初回起動時にこの既定ファイルを見つけます。ファイルを `config.kdl.calico-backup` にコピーしてから、Calico のキーを追加し、既定の waybar 自動起動をコメントアウトします。他のバインドはそのまま残ります。ファイルがない場合は、Calico のキーを含む新しいファイルを書き込みます。
- **既存の設定がある場合**：`calico-shell` はファイルを読むだけで、変更しません。オンボーディングガイドの **Write recommended keys** をクリックするか（先に同じバックアップを作ります）、次の手順で手動設定してください。

niri の 1 つのファイルには `binds` ブロックを 1 つだけ書けます。1 つのキーも 1 つのファイルで 1 回だけバインドできます。既定ファイルは `Mod+Q`、`Mod+R`、`Mod+V`、`Mod+I` を別のアクションにバインドしています。include したファイルのバインドは、`config.kdl` の同じキーのバインドを置き換えます。そのため Calico のキーは別ファイルに書きます：

1. ファイル `~/.config/niri/calico-binds.kdl` を作成します：

   ```kdl
   binds {
       Mod+R { spawn "calico-shell" "launcher" "toggle"; }
       Mod+Return { spawn "sh" "-c" "ghostty || kitty || foot || alacritty"; }
       Mod+V { spawn "calico-shell" "clipboard" "toggle"; }
       Mod+I { spawn "calico-shell" "settings"; }
       Mod+E { spawn "calico-shell" "edit" "toggle"; }
       Mod+Q { close-window; }
       Mod+S { toggle-overview; }
       Alt+Tab { spawn "calico-shell" "switcher" "next"; }
       Alt+Shift+Tab { spawn "calico-shell" "switcher" "prev"; }
   }
   ```

2. `~/.config/niri/config.kdl` に `spawn-at-startup "waybar"` があれば、`//` でコメントアウトします。次にファイル末尾へ次の行を追加します：

   ```kdl
   // ログイン時に calico-shell を自動起動
   spawn-at-startup "calico-shell"
   // Calico のキー（上の同じキーのバインドを置き換える）
   include "calico-binds.kdl"
   // 設定アプリで変更した外観を永続反映（ファイル末尾に配置）
   include optional=true "~/.config/calico-shell/appearance.kdl"
   ```

3. `niri validate` で設定を確認します。

注意：`include` は niri 25.11 以上が必要で、`optional=true` は niri 26.04 以上が必要です。これより古い niri では `optional=true` を外し、空のファイル `~/.config/calico-shell/appearance.kdl` を手動で作成してください。

#### COSMIC の場合

- ログイン画面で COSMIC セッションを選択します。コマンド `cosmic-comp calico-shell` は cosmic-comp をキオスクモードで起動します。このモードではそのプログラムだけが動き、COSMIC のショートカットも `XDG_CURRENT_DESKTOP` もありません。そのため Calico はコンポジタを検出できません。
- セッションと一緒に shell を起動するには、ファイル `~/.config/autostart/calico-shell.desktop` を作成します：

  ```ini
  [Desktop Entry]
  Type=Application
  Name=Calico Shell
  Exec=calico-shell
  ```

- COSMIC のシステムショートカットを shell に接続するには、ファイル `~/.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/system_actions` を作成します（ファイル名に拡張子はありません）。このファイルがあると、Super でランチャー、Alt+Tab でウィンドウスイッチャーが開きます：

  ```ron
  {
      Launcher: "calico-shell launcher toggle",
      AppLibrary: "calico-shell launcher toggle",
      WindowSwitcher: "calico-shell switcher next",
      WindowSwitcherPrevious: "calico-shell switcher prev",
      LockScreen: "calico-shell lock",
      LogOut: "calico-shell power logout",
  }
  ```

- 別のセッションのウィンドウ内で短くテストするには、`XDG_CURRENT_DESKTOP=COSMIC cosmic-comp` を実行し、その中で `calico-shell` を起動します。

#### umbriel の場合

umbriel は最初に見つけた設定ファイルだけを読みます。`~/.config/umbriel/config.toml` があると、パッケージ同梱の設定は読みません。umbriel 0.1.0 では、`[keybinds]` テーブルのないファイルにはキーバインドが 1 つもありません。キーボードでプログラムを起動することも、umbriel を終了することもできません。そのため、先にパッケージ同梱の設定を include します。umbriel は include する側のファイルを最後に適用します。テーブルはキーごとにマージされるので、あなたのファイルのキーはパッケージ設定の同じキーを置き換えます。

`~/.config/umbriel/config.toml` に次を書きます：

```toml
# パッケージ同梱の設定とキーバインドを残す。このファイルは最後に適用される。
[include]
files = ["/usr/share/umbriel/config.toml"]

[general]
autostart = ["calico-shell"]

[keybinds]
"Mod+R" = { action = "spawn calico-shell launcher toggle", repeat = false }
"Mod+Return" = { action = "spawn ghostty || kitty || foot || alacritty", repeat = false }
"Mod+V" = { action = "spawn calico-shell clipboard toggle", repeat = false }
"Mod+I" = { action = "spawn calico-shell settings", repeat = false }
"Mod+E" = { action = "spawn calico-shell edit toggle", repeat = false }
"Mod+S" = { action = "overview-toggle", repeat = false }
"Mod+Q" = { action = "window-close", repeat = false }
"Alt+Tab" = { action = "spawn calico-shell switcher next", repeat = false }
"Alt+Shift+Tab" = { action = "spawn calico-shell switcher prev", repeat = false }
"XF86AudioRaiseVolume" = { action = "spawn calico-shell volume up", allow_when_locked = true }
"XF86AudioLowerVolume" = { action = "spawn calico-shell volume down", allow_when_locked = true }
"XF86AudioMute" = { action = "spawn calico-shell volume mute", allow_when_locked = true, repeat = false }
```

- パス `/usr/share/umbriel/config.toml` は Arch（AUR `umbriel-git`）と Debian/Ubuntu のパッケージで正しいパスです。
- Nix では、このファイルを Nix で生成し、`${pkgs.umbriel}/share/umbriel/config.toml` を使ってください（Calico の overlay が `pkgs.umbriel` を提供します）。`/nix/store/...` のパスを直接書くと、更新後に使えなくなります。
- パッケージ設定の `Mod+R` は列幅を変更します。このファイルはそれをランチャーに置き換えます。パッケージ設定は `Mod` 単独と、メディアキーと輝度キーも Noctalia のコマンドにバインドしています。Noctalia がない場合、これらのキーは何もしません。
- `umbriel config validate` でファイルを確認してください。ファイルを保存すると umbriel は再読み込みします。`umbriel msg config-reload` でも再読み込みできます。

---

## 6. よくある質問（トラブルシューティング）

### 1. `calico-shell` 実行時に `cannot start` と出る場合は？

次の 2 点を順に確認してください：

1. **Wayland グラフィカルセッション内か確認**：`echo "$XDG_SESSION_TYPE"` が `wayland` を返す必要があります。X11 セッション、SSH、またはコンポジタを起動していない素の TTY 上では直接起動できません。
2. **Vulkan ドライバが正常か確認**：`vulkaninfo --summary`（`vulkan-tools` パッケージ）を実行し、GPU 名が表示されるか確認してください。エラーが出る場合は GPU に対応する Vulkan ドライバを導入してください。

### 2. Fcitx5 で Calico のすりガラス候補ウィンドウを使うには？

`calico-shell` は Kimpanel D-Bus プロトコルに標準対応しています：

1. 通常の `fcitx5` がインストール・起動されていることを確認します。
2. `fcitx5-configtool` → **アドオン** で **Kimpanel** が有効になっていることを確認します。
3. （任意）`Tab` で候補をグリッド表示するには、`calico-fcitx5-grid` アドオンを入れます。Arch は `calico-fcitx5-grid-*-x86_64.pkg.tar.zst`、Ubuntu/Debian は `calico-fcitx5-grid_*_amd64.deb`（どちらも [GitHub Releases](https://github.com/bintis/calico/releases)）、Nix は `pkgs.fcitx5-calico-grid`（[IME ドキュメント](ime-kimpanel.md)）を使います。インストール後に Fcitx5 を再起動します。

これだけで変換候補が自動的に Calico のすりガラス表示になります。

### 3. 通知が表示されない、または既存の通知ソフトと競合する

デスクトップ通知（`org.freedesktop.Notifications`）を同時に担当できるのは 1 つのアプリだけです。既存の `dunst`、`mako`、`swaync` を停止するか、次のオプション付きで起動してください：

```bash
calico-shell --replace-notifications
```

### 4. ロック画面のパスワード認証はどう動いていますか？

`calico-shell` は Linux の PAM でログインパスワードを確認します。`/etc/pam.d/calico-lock` または `/etc/pam.d/calico-shell` があればそれを使います。どちらもなければ `/etc/pam.d/login` を使います。

`pam_unix` モジュールは、パスワードハッシュを読むためにヘルパープログラム `unix_chkpwd` を必要とします。shell は、使えるヘルパーがある場合だけ画面をロックします。ヘルパーがないとロック解除できなくなるため、`calico-shell lock` はロックを拒否します。ヘルパーは次のとおりです：

- Arch：`/usr/bin/unix_chkpwd`（setuid root）。
- Ubuntu と Debian：`/usr/sbin/unix_chkpwd`（setgid、グループ `shadow`）。
- NixOS：ラッパー `/run/wrappers/bin/unix_chkpwd`。

NixOS 以外のシステムでは、Nix でビルドした `calico-shell` は Nix の PAM ライブラリを使います。このライブラリは NixOS のラッパーを必要とするため、ロック画面は使えません。このようなシステムでは、Arch や Ubuntu のパッケージ、または汎用バイナリアーカイブを使ってください。

注意：v0.1.0 は NixOS のラッパーだけを確認します。Arch と Ubuntu では、v0.1.0 はロックを拒否します。v0.1.0 より後のビルドは Arch と Ubuntu のヘルパーも見つけます。

### 5. 設定ファイルはどこにありますか？初期化するには？

ユーザー設定はすべて `~/.config/calico-shell/` に保存されています：

- `~/.config/calico-shell/shell.toml`：メイン設定ファイル（外観、バー、ドック、壁紙、ウィジェットなど）。
- `~/.config/calico-shell/plugin-state/`：同梱プラグインの有効状態とオプション値。
- `~/.config/calico-shell/plugins/`：自作または GitHub から導入したプラグイン。

初期状態へ戻したい場合は `~/.config/calico-shell/shell.toml` を削除して `calico-shell` を再起動してください。
