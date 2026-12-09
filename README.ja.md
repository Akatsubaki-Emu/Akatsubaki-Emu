# Akatsubaki Emu — 日本語 README

> [English](README.md) · [繁體中文（香港粵語）](README.zh-HK.md) · **日本語** · [公式サイト](https://akatsubaki-emu.github.io/?region=auto)

[![License: GPL-2.0-only](https://img.shields.io/badge/License-GPL--2.0--only-blue.svg)](https://spdx.org/licenses/GPL-2.0-only.html)
[![Build and release](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml)
[![Core-only iOS build](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml)

<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="140" alt="Akatsubaki Emu app icon">
  <p><strong>Appleデバイス向けの実験的なゲストソフトウェア実行環境。</strong></p>
</div>

このREADMEは、日本語でプロジェクトの目的、開発状況、入手方法、テスト方法を説明するものです。日本専用のアプリや機能を提供するという意味ではありません。Akatsubaki Emuは全地域で同じプロジェクトとして開発されています。

## プロジェクト概要

**Akatsubaki Emu**は、iOS／iPadOSを主な対象として開発している実験的なエミュレーター・プロジェクトです。tvOSとvisionOSにも初期段階の開発ターゲットがあります。Appleデバイス上で別のプラットフォーム向けソフトウェアを実行することを長期目標とし、現在はx86-64ゲスト実行の基盤整備を優先しています。

現時点では、一般的なPCエミュレーターとして利用できる段階ではありません。IPAのダウンロード、署名、インストールに成功しても、ゲストOS、アプリ、ゲームが実行できることを意味しません。

## 現在の開発状況

<kbd>PARTIALLY VERIFIED</kbd> <sub>確認日：2026年12月8日</sub>

最新の完全なリポジトリ検証チェックポイントは、source 118f03c9 の [run #48086092289](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48086092289) です。workflow/config 検証、663件の Python tests、production Swift/C++ guest-memory integration は成功しました。board 更新時点では Swift guest-runtime tests は実行中でした。これは現在の documentation head に対する完全な suite pass ではありません。

Hosted ARM64 AOT validation [#48136281988](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48136281988) は、直前の docs base 3337d864 で成功しました。production guest-memory C ABI、W^X provider、translator/cache tests、実際の static x86-64 ELF による interpreter/AOT smoke、GuestMachine の stop/pause-resume tests を実行しています。その後の current-main AOT run [#48139174719](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48139174719) は、この状況更新時点で queued でした。いずれも hosted ARM64 の証拠であり、実機 iPad での実行ではありません。

最新の Core-only IPA 試行 [#48085401051](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48085401051) は nested-signal stdout 順序 assertion で失敗しました。最後に成功した unsigned diagnostic IPA 0.1.711 は以前の run [#47906987527](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527) の成果物であり、current-main build ではありません。current-main IPA は未検証です。

QEMU Build & Release [#48084281474](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48084281474) は UTM dependency build で失敗しました。QEMU JIT/TCI runtime artifact と full-system guest boot は未確認です。pinned FEXCore iOS archive には GPL-3.0-or-later の変更が含まれ、App の GPL-2.0-only licence と互換性がないため、private research only であり link/ship できません。16 KiB host-page/W^X runtime adapter も未完成です。

**実機 iPad での guest execution は未検証です。** Host tests、hosted ARM64 execution、simulator builds、IPA packaging は実機受け入れ試験の代わりになりません。

## 拡張アーキテクチャ計画

コンポーネント別の構成、接続フロー、実装マイルストーンを[拡張アーキテクチャ計画](docs/ARCHITECTURE_PLAN.md)にまとめています。Kenran Butōの実行ルーター、翻訳キャッシュ、AOT／インタープリター、CPUバックエンド、Linux／Windowsゲスト、graphics、QEMU／UTMフルシステムエミュレーション、入力／音声／ネットワーク／ストレージ、Appleのメモリ制約、ライセンス境界を扱います。計画中のコンポーネントは統合済み機能を意味せず、実機iPadでのguest executionを証明するものでもありません。 上流コンポーネントとライセンスの振り分けは[コンポーネント／ライセンス一覧](docs/GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md)を参照してください。GPL-3.xおよびApache-2.0の候補は独立した[Akatsubaki Plus](https://github.com/Akatsubaki-Emu/akatsubaki-plus)で評価し、GPL-2.0-onlyの本体には直接組み込みません。

## Kenran Butō ハイブリッド実行アーキテクチャ

**Kenran Butō（絢爛舞踏）**は、Akatsubaki Emu内部のゲスト実行アーキテクチャです。ゲストローダー、x86-64インタープリター、任意のARM64 AOT変換経路、Linux互換システムコール層を組み合わせています。

```text
ゲスト実行ファイルの読み込み
          |
          v
 ELF形式の検証とロード
          |
          v
 ゲストアドレス空間・スタック・プロセス状態
          |
          v
 x86-64命令ディスパッチ
       /          \
      v            v
 AOT変換       インタープリター
      \            /
       v          v
 ゲストシステムコール／Runtime ABI
              |
              v
 コンソール・入力・サンドボックスファイル
```

AOTは最適化手段であり、実行に必須ではありません。未対応命令や変換条件を満たさないブロックはインタープリターへフォールバックします。iOS向け診断経路は、利用できないJIT entitlementに依存しない設計を目指しています。

## Linux／Windows 実行アーキテクチャの計画

目標は、iOS 上で完全な ARM64 Linux kernel をエミュレートしたり、ARM64 Linux guest を起動したりすることではありません。iOS 自体が ARM64/Darwin host です。Kenran Butō は FEXCore と x86-64 rootfs に必要な最小限の x86-64 Linux user-mode ABI と host adapter のみを実装します。

```text
Windows x86-64 app → Wine → 選択した Proton components
                         ↓
              FEXCore（x86-64 → ARM64）
                         ↓
        Darwin 上の Kenran Butō Linux personality
                         ↓
                    iOS／Metal
```

Linux personality は workload に必要な dynamic ELF loader、memory、syscalls、process/thread、TLS、signals/futex、filesystem、clock、event、socket、IPC を提供する範囲に限定します。Linux kernel 全体ではありません。まず FEXCore で dynamic Linux console app を動かし、その後 Wine、さらに選択した Proton components を追加します。

| DirectX | 計画中の graphics path | 現在の状態 |
|---|---|---|
| D3D8–D3D11 | DXVK → Vulkan → MoltenVK → Metal | 未統合。iOS Vulkan feature と licence の確認が必要 |
| D3D12 | 必要な Vulkan features がすべて存在する場合のみ VKD3D-Proton → Vulkan → MoltenVK。それ以外は custom D3D12-to-Metal RHI | 未統合。後期の高リスク目標。Apple Metal Shader Converter は shader IR を変換するもので、D3D12 API runtime ではありません。 |

pinned FEXCore は GPL-3.0-or-later provenance blocker があり、App の GPL-2.0-only licence と互換性がありません。MoltenVK の Apache-2.0 にも別の combined-work licence gate があります。これは計画であり、実装済み機能ではありません。P0 の実機 guest execution を引き続き優先します。詳細は[完全な計画](docs/IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md)と [GPL-2.0-only 互換 upstream コンポーネント一覧](docs/GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md)を参照してください。
## 対応範囲と制限

| 項目 | 現在の状況 |
| --- | --- |
| 静的x86-64 Linux ELF | 限定的な実行経路を開発・検証中。実機iPadでの実行は未確認 |
| 一般的なLinuxディストリビューション | 未対応。動的リンク、システムコール、プロセス動作が未完成 |
| Windows PE実行ファイル | メタデータ検査などが中心。Windows実行環境は未実装 |
| Wine／Proton | 動作するWindows Runtimeとしては未統合 |
| QEMUフルシステム仮想マシン | 別系統のno-JIT TCI経路。現在のbuild runはUTM dependenciesをビルド中で、runtime artifact/guest bootは未確認 |
| FEXCore | iOS ARM64 static artifactとconsumer link probeは成功。ただしpinned core内のGPL-3.0-or-later変更はAppのGPL-2.0-onlyと非互換。private research onlyでlink/ship禁止。16 KiB/W^X integrationも未完成 |
| Box64 | ブリッジは存在するが、検証済みの有効なRuntimeは未提供 |
| グラフィックス・音声・コントローラー | 完全なゲスト描画／音声変換や入力対応は未確認 |
| iOS／iPadOS | 主な開発対象。実験段階 |
| tvOS／visionOS | 実験的な開発ターゲット。ゲスト実行は未確立 |

最初の実機対応マイルストーンは、既知の正常な静的ELFプログラムを物理iPad上で起動し、コンソール入出力、正常終了、サンドボックス内ファイルの保持、再起動後の状態を確認することです。これらの受け入れ条件を満たすまでは、一般的なPCゲームを実行できるとは説明しません。

## ダウンロード

公式プロジェクトの配布先を利用してください。

- [GitHubリポジトリ](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu)
- [すべてのリリース](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases)
- [Mainリリース](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/main)
- [Nightly開発ビルド](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/nightly)
- [Core-only iOS 0.1.711 Actions artifact](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859) · [Build workflow](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml)
- [公式AltStoreソース](https://akatsubaki-emu.github.io/AltSource.json)

<a href="https://altdirect.app/?url=https://akatsubaki-emu.github.io/AltSource.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" width="190" alt="Add Akatsubaki Emu source"></a>

| 配布チャンネル | 用途 |
| --- | --- |
| Main | 指定されたメインのリリースチャンネル |
| Nightly | 最新の開発スナップショット。不安定な場合があります |
| Core-only | QEMU-free診断ビルド。[0.1.711 Actions artifact](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859) |

特に明記されていない限り、IPAは未署名です。IPAを入手しただけではインストールやゲスト実行が保証されません。利用する端末と署名ツールの要件を確認してください。

## iPhone／iPadへのインストール

1. 公式Releases、または正常に完了したGitHub ActionsのリリースワークフローからiOS用IPAを取得します。
2. SHA-256チェックサムが公開されている場合は、対応するファイルでIPAの整合性を確認します。
3. [SideStore](https://sidestore.io/)など、対象IPAに対応した署名・サイドロードツールを用意します。
4. [SideStore公式ドキュメント](https://docs.sidestore.io/)に従って、ペアリング、署名、インストールを行います。
5. インストールや更新に失敗した場合は、まずツールのエラーと公式トラブルシューティングを確認し、その後GitHub Issuesへ報告してください。

IPAは未署名のテスト用パッケージです。「ファイル」アプリに保存しただけではインストールされません。署名資格、有効期間、entitlements、メモリ制限、JITの可否は、Appleアカウント、端末、OSバージョン、インストール方法によって異なります。日本のAppleアカウントを使用しても、iOSの署名制限やJIT制限が自動的に解除されるわけではありません。

## 日本の利用者向けの注意事項

- インストール方法は基本的に他地域と同じです。現在、日本専用IPAはありません。
- このガイドを理由にAppleアカウントの国／地域を変更する必要はありません。
- 通信事業者、DNS、学校・職場のネットワークなどによってダウンロードに影響が出る場合があります。日本専用ミラーの提供を意味するものではありません。
- JIT、実行可能メモリの権限、バックグラウンド実行は、iOSバージョン、端末、署名方法、entitlements、対応ツールに左右されます。地域設定だけで有効になるものではありません。
- BIOS、ファームウェア、OSイメージ、ゲームなどは、利用する権利を持つファイルだけを読み込んでください。許可のないゲームやシステムイメージを共有しないでください。
- この文書は法律上の助言ではなく、Appleによるサイドロード方法のサポートを意味するものでもありません。

## 診断ビルドのテスト

[Core-only iOSテストガイド](docs/CORE_ONLY_IOS_TEST_BUILD.md)では、QEMUを含まない診断ビルドとテスト用ゲストプログラムの使い方を説明しています。現在のテスト項目には次のものがあります。

- x86-64命令の実行とインタープリターフォールバック；
- Linux `uname` とコンソール出力；
- 標準入力、エコー、対話処理；
- ゲストによるファイル作成と、2回目の起動後も内容が保持されること。

ファイルの永続性を確認するときは、同じインポート済みファイルを削除・再インポートせずに2回起動してください。再インポートするとゲームごとのサンドボックスが新しく作成され、以前の保存状態を検証できなくなります。

ホスト側テスト、ネイティブテストハーネス、シミュレーターのビルド、IPAのパッケージ作成は有用な証拠ですが、実機iPadでのテストの代わりにはなりません。

## 不具合の報告

Issueを作成する際は、可能な範囲で次の情報を添えてください。

- iPhone／iPadの機種とiOS／iPadOSのバージョン；
- Akatsubaki Emuのバージョン、commit、またはRelease URL；
- インストール／署名ツールとそのバージョン；
- 再現手順、期待した結果、実際の結果；
- エラーメッセージ、関連するBuild Log、Crash Log。

ログを公開する前に、Apple ID、確認コード、Access Token、非公開URL、証明書、秘密鍵、その他の個人情報を必ず削除してください。

## 開発資料と関連リンク

- [公式ドキュメントサイト](https://akatsubaki-emu.github.io/docs/)
- [最初の実機iOS対応に関する受け入れ基準](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Core-only iOSビルド・テストガイド](docs/CORE_ONLY_IOS_TEST_BUILD.md)
- [Kenran Butōアーキテクチャ](docs/HYBRID_RUNTIME_ARCHITECTURE.md)
- [コントリビューションガイド](CONTRIBUTING.md)
- [Issueトラッカー](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [サードパーティライセンス表示](THIRD_PARTY_NOTICES.md)

## サードパーティプロジェクトと謝辞

Akatsubaki Emuは複数の独立したオープンソースプロジェクトを利用、ビルド、または調査しています。各プロジェクトの役割は異なり、すべてが動作するアプリ内バックエンドとして統合済みという意味ではありません。

- **QEMU：** 別系統のフルシステムエミュレーター統合経路で使用。依存関係とリンク対象全体のライセンス審査は未完了です。
- **UTM：** QEMUのビルド・統合関連ソース。UTM自身のビルド入力やパッチにはApache-2.0等の元のライセンスが適用されます。アプリ側ネイティブブリッジはAkatsubaki独自実装に置き換えられ、GPL-2.0-onlyに分類されています。
- **FEXCore：** upstream baselineはMITですが、pinned FEXCore内部にはGPL-3.0-or-later変更があります。run 17 static artifactとconsumer link probeは成功しましたが、AppのGPL-2.0-onlyと非互換です。private research onlyでAppへのlink/shipは禁止です。
- **Box64：** MITライセンスの上流プロジェクト。現在はアーキテクチャ上の参考であり、有効化されたBox64 Runtimeはありません。
- **DroidDeck：** 上流リポジトリはGPL-3.0-onlyです。機能・アーキテクチャの参考のみで、ソースコードは複製・統合していません。
- **MeloNX：** 概念・アーキテクチャ上の参考のみ。ソースコードの複製・統合は行っていません。
- **a32rt：** Apache-2.0のARM32 Runtime候補／参考プロジェクト。
- **Wine／Proton：** Windows APIとゲームRuntimeの調査対象。完全なWindows実行環境としては統合されていません。
- **StikDebug／LocalDevVPN：** 外部のJIT有効化関連ツール。記載があることは、すべての端末でJITが利用できることを意味しません。

これらの謝辞は、上流プロジェクトによる承認、提携、商標利用許可を意味しません。正確なバージョン、由来、ライセンス範囲は[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)を確認してください。

## ライセンスとプロジェクトの名称

プロジェクトが作成したソフトウェア、ビルド／テストコード、CI設定、プロジェクト設定およびドキュメントは、個別に記録された第三者素材を除き**GNU GPL-2.0-only**でライセンスされています。アプリ側ネイティブブリッジは独自実装のGPL-2.0-onlyです。QEMU Runtimeの配布には、UTM由来のビルド／パッチ入力、リンク依存関係および統合配布形態の専門的な審査が引き続き必要です。

GPL-2.0-onlyは商用配布や複製物への課金を禁止するライセンスではありません。配布者は、対象となる作品の対応ソースコード提供義務を含むライセンス条件を遵守する必要があります。詳細は[LICENSE](LICENSE)、[.reuse/dep5](.reuse/dep5)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)を参照してください。

**「Akatsubaki Emu」の名称、ロゴ、アイコン、スクリーンショット、アートワークはAll Rights Reservedであり、GPLの対象外です。** ForkはGPLの条件に従ってソフトウェアを変更・再配布できますが、別の名称と独自のブランド素材を使用してください。Akatsubaki Emuの名称や作品を使用するには、別途書面による許可が必要です。

Akatsubaki Emuは独立したプロジェクトであり、Valve Corporationに所属せず、同社の承認やスポンサーを受けていません。SteamはValve Corporationの商標です。特定のゲーム、サービス、アンチチートシステムとの互換性は保証されません。

---

<div align="center">
  <sub>Akatsubaki Emuコミュニティによるオープンな開発。</sub>
</div>
