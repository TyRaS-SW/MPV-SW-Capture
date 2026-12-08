# MPV‑SW‑Capture

**あなたのコンソール。あなたのモニター。ほぼゼロ遅延。テレビと同じ感覚。**

Windows向けの、MPVを搭載した完全ですぐ使えるアプリケーション。実質どんなキャプチャカードでも、低遅延のコンソールゲーミング体験に変換 — シェーダー、ベゼル、クロップ、テーマ、ツール、無限のカスタマイズ付き。

![MPV‑SW‑Capture ロゴ](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/msc_menu_jp.jpg)

> 🎮 **あらゆるHDMIコンソール**で動作 · 🖥️ **あらゆるキャプチャカード**で動作 — USBでもPCIでも、入門機でもハイエンドでも

> **MPV‑SW‑Captureとは？**  
> MPV上に構築された完全なアプリケーションであり、単なる設定ファイルではありません。Luaスクリプト、インタラクティブメニュー、外部ツール、インストーラー、シェーダー、ベゼルが、単なる`mpv.exe`を完全なコンソールキャプチャステーションに変えます。

---

## ✨ MPV‑SW‑Captureを選ぶ理由

- **最小遅延** — コンソールをTVに直接接続した場合とほぼ同じ滑らかさで再生。
- **ポータブル** — フォルダーをどこにでもコピー。インストール不要、レジストリ不要、残骸なし。
- **無限のカスタマイズ** — シェーダー、シェイプ、ベゼル、クロップ、テーマ、解像度スケーリングなど。
- **2つのオーディオバックエンド** — 環境に最適なものを選択: **WASAPI**（ネイティブ、OBS対応）または**FFplay**（従来のフォールバック）。
- **Smart‑TV風メニュー** — 右クリックまたは`ESC`で、モダンでテーマ化されたキーボード操作しやすいインターフェースを開く。
- **活発にメンテナンス** — 7つのメジャーバージョン、毎週の改善、成長する機能セット。

---

## 📋 機能

### 🎨 ビジュアル
- **シェーダー** — CRT、VHS、Arcade、Sharpen、Anti‑Aliasing、NSO RPMSC5xなど。
- **シェイプ** — CRT曲面、キーストーン、傾き、その他のジオメトリ効果。任意のシェーダーと自由に組み合わせ可能。
- **ベゼル** — NSO、CRT、携帯機、または独自のカスタムベゼル。**Fit Full 16:9 to Bezel**付き。
- **クロップ** — NSOシステム（GBA、NES、SNES、N64…）向けのピクセルパーフェクトプリセット。**Fit Full 16:9 to Crop**付き。
- **入力解像度** — CPUまたはGPU経由で最大4Kまでキャプチャ＆スケール。リソース使用量は非常に低い。
- **色精度** — 自動ICCプロファイル、フルRGB、SDRからHDRへの変換、BT.601 / BT.709の自動補正。

### 🔊 オーディオ
- **2つのバックエンド** — WASAPIオーディオプラグイン（デフォルト）またはFFplay Low Latency（フォールバック）。
- **オーディオブースト** — キャプチャ音声を100%から400%まで増幅。クリッピングリスクインジケーター付き。
- **ホバー音量サイドバー** — すばやくオンザフライ調整できるフローティングオーディオレール。
- **WASAPIチューニング** — Setupからピリオドモード、バッファサイズ、低レベルパラメーターを調整。

### 📸 キャプチャ
- **スクリーンショット** — オーバーレイあり/なし（専用の**Take Window Screenshot**）。
- **ビデオ録画** — 30 / 60 / 90 / 120秒クリップ、リアルタイムカウンター、中断された録画の自動復旧。
- **完全なショートカットセット** — `CTRL+0` → `CTRL+3`でClean All、Screenshot、Window Screenshot、Record。

### 🖥️ インターフェース
- **9テーマ** — Halloween、Christmas、New Yearの自動テーマを含む。
- **多言語メニュー** — 英語、スペイン語、日本語（`.dat`ファイルで拡張可能）。
- **永続設定** — オーディオ、ICC、スケーリングモードなどが再起動後も保持。
- **TV風ナビゲーション** — メニューが最後のセクションとタブを記憶。
- **ストリーマーモード** — OSDメッセージを非表示にしてクリーンな配信を実現。

### 🧰 ツール
- **Setup** — デバイス選択、言語、自動起動、WASAPIパラメーター。
- **インストーラー** — インストール、更新、Clean Install、追加ツール、スマートファイル復旧。
- **Bezel Manager** — ベゼルの作成、インポート、管理。
- **Video Manager** — 設定ファイルを編集せずに高度なビデオオプションを利用。
- **FFPlay Stream Helper** — FFplayバックエンド向けのワンクリックOBS連携。
- **Stream Menu** — ストリーマー向け外部コントロールパネル。
- **Capture Card Check** — 詳細診断とカスタマイズされた推奨事項。
- **Capture Card Rescue** — スタックしたUSBキャプチャカードの緊急復旧。

---

## ⚙️ 仕組み — 最小遅延、2つのオーディオバックエンド

MPV単体では、キャプチャカードの音声と映像の両方を扱う際に無視できない遅延が生じることがあります。MPV‑SW‑Captureには**2つのオーディオバックエンド**が含まれており、いつでも切り替えられます。

### 🔊 WASAPIオーディオプラグイン（デフォルト）
- プロセス内ネイティブオーディオ — MPVが映像と音声の両方を処理。
- **OBS、Discordなどのツールでネイティブにキャプチャ可能** — サードパーティプラグイン不要。
- FFplayよりCPUとRAMの使用量が少ない。
- Windows 10 / 11で、ほとんどの最新キャプチャカードに対応。

### 🎞️ FFplay Low Latency（フォールバック）
- 分割プロセス: MPVが映像、`ffplay`が音声を処理。
- 両方はサイレントに実行され、同期を維持。
- OBSには`win-capture-audio`プラグインが必要。
- WASAPIが非対応または問題がある場合にのみ使用。

切り替えは**AUDIO → AUDIO OUTPUT MODE**メニュー、またはSetupツールからいつでも可能です。

---

## 📦 要件

- **Windows PC**（Windows 10または11推奨）。
- **キャプチャカード** — USBまたはPCI、入門機またはハイエンド。**どんなキャプチャカードでも動作。**
  - 最高の体験には: USB 3.0、1080p60対応、ループスルー。
  - 最も安価なカードでもMPV‑SW‑Captureを最大限活用可能。
- **HDMI対応のコンソール。**
- **`mpv`**と**`ffmpeg` / `ffplay`** — 付属インストーラーが自動ダウンロード＆インストール。

> **✨ 依存関係について:**  
> ライセンスとサイズの都合上、`mpv`と`ffmpeg`は同梱されていません。インストーラーが正しいバージョンをダウンロードします。  
> 手動でインストールしたい場合:
> - [mpv（zhongflyビルド）](https://github.com/zhongfly/mpv-winbuild/releases)
> - [ffmpeg（gyan.dev Essentials）](https://www.gyan.dev/ffmpeg/builds/)

---

## 🛠️ インストール

**最速の方法:** ステップバイステップガイドに従ってください。

👉 **[インストールガイド](https://tyras-sw.github.io/MPV-SW-Capture/?lang=jp&view=install)**

ガイドではすべてを説明: リリースのダウンロード、`1_INSTALLER_MSC_First-Usage.cmd`の実行、Setupツールでのアプリ設定、MPV‑SW‑Captureの初回起動。

---

## 🖼️ スクリーンショット / 例

| カスタムメニュー | シェーダー + シェイプの例 |
|-------------|------------------------|
| ![カスタムメニュー](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/msc_menu_jp.jpg) | ![シェーダーの例](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture3.jpg) |
| *右クリック / ESCメニュー。シェーダー、ベゼル、クロップ、ウィンドウ、キャプチャオプション付き。* | *MPV‑SW‑Captureで適用したCRT風シェーダー + CRT曲面シェイプの例。* |

| ベゼルの例 | クロップの例 |
|---------------|--------------|
| ![ベゼルの例](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture4.jpg) | ![クロップの例](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture5.jpg) |
| *キャプチャ画像の周囲にベゼルを適用し、より本格的な見た目にした例。* | *クロッププリセットを使い、NSOのGB解像度に合わせてウィンドウをクロップした例。通常の黒帯が不要な場合に最適。* |

| ウィンドウストレッチの例 | 組み合わせの例 |
|------------------------|---------------------|
| ![ウィンドウストレッチの例](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture6.jpg) | ![組み合わせの例](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture7.jpg) |
| *キャプチャを表示したまま画面をより広く埋めるためにStretch Windowを有効にした例。* | *Shader + Crop（4:3）+ Stretchの組み合わせ例。CropはBezelと併用できません。* |

> このプロジェクトに含まれるベゼル画像は、汎用的なCRT/携帯機風フレーム（このプロジェクト用に作成/編集）であり、任何のコンソールやゲームの公式アセットではありません。装飾用オーバーレイのみです。

---

## 💖 スポンサー

MPV‑SW‑Captureが役に立つなら、[GitHub Sponsors](https://github.com/sponsors/TyRaS-SW)で開発を支援してください。  
スポンサーはプロジェクトの維持と新機能の実現を支えます。

Ko‑fiでも支援できます:  
[![Ko-fiで支援](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/tyras_sw)

---

## 📄 ライセンス

このプロジェクト（TyRaS‑SWが作成したLuaスクリプト、バッチファイル、ベゼル、ドキュメント、オリジナルシェーダー）は**MIT License**でライセンスされています — `LICENSE`ファイルを参照。

このリポジトリには、独自のライセンスの下でサードパーティシェーダーも同梱されています（BSD系の許諾ライセンス、GNU Lesser General Public License (LGPL)、AMD FidelityFX SDKライセンスなどのベンダー固有ライセンス、その他のアップストリーム条件）。  
詳細は`NOTICE.md`および各シェーダーファイルのヘッダーを参照。

このリポジトリのMIT Licenseは、TyRaS‑SWが作成したオリジナルコードに**のみ**適用されます。サードパーティシェーダーや外部バイナリ（mpv、ffmpegなど）の条件を再ライセンスしたり上書きしたりするものではありません。それらはそれぞれのアップストリームライセンスの下に残ります。

---

## 🏷️ 商標に関する免責事項

Nintendo SwitchおよびNintendo Switch 2はNintendo Co., Ltd.の商標です。  
このプロジェクトはNintendoと提携、承認、スポンサーされていません。