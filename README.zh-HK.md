# Akatsubaki Emu — 香港粵語版

> [English](README.md) · **繁體中文（香港粵語）** · [日本語](README.ja.md) · [官方網站](https://akatsubaki-emu.github.io/?region=auto)

[![License: GPL-2.0-only](https://img.shields.io/badge/License-GPL--2.0--only-blue.svg)](https://spdx.org/licenses/GPL-2.0-only.html)
[![Build and release](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml)
[![Core-only iOS build](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml)

<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="140" alt="Akatsubaki Emu app icon">
  <p><strong>為 Apple 装置開發紧凑型客體軟件模拟环境。</strong></p>
</div>

呢份係用香港粤語寫嘅項目介绍同使用指南。呢個係同一個 Akatsubaki Emu 項目，唔係独立嘅香港版 App，亦唔代表香港地区有專用功能或者额外兼容性。

## 項目简介

**Akatsubaki Emu** 係一個為 iOS／iPadOS 開發中嘅實驗性模拟器項目，亦有早期 tvOS 同 visionOS 開發目標。項目想喺 Apple 装置上運行其他平臺嘅客體軟件；現阶段重点係建立可靠嘅 x86-64 客體执行基础。

項目仍然開發紧，未可以當成完整 PC 模拟器使用。下載、签署或者安装到 IPA，唔等于客體係統、應用程式或者游戏已经可以運行。

## 目前開發進度

<kbd>PARTIALLY VERIFIED</kbd> <sub>狀態記錄：2026 年 12 月 8 日</sub>

最新完整 repository validation checkpoint 係 [run #48086092289](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48086092289)，基於 source 118f03c9：workflow/config 檢查、663 個 Python tests 同 production Swift/C++ guest-memory integration 通過；board 更新時 Swift guest-runtime tests 仲進行緊。呢個唔係目前 documentation head 嘅完整 suite pass。

Hosted ARM64 AOT validation [#48136281988](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48136281988) 喺上一個 docs base 3337d864 通過，執行咗 production guest-memory C ABI、W^X provider、translator/cache tests、真實 static x86-64 ELF interpreter/AOT smoke，同 GuestMachine stop/pause-resume 測試。之後 current-main AOT run [#48139174719](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48139174719) 喺更新呢段狀態時仍然排隊。以上都係 hosted ARM64 證據，唔係實體 iPad 執行。

最新 Core-only IPA 嘗試 [#48085401051](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48085401051) 因 nested-signal stdout 順序 assertion 失敗。最後一個已知成功嘅 unsigned diagnostic IPA 0.1.711 係舊 run [#47906987527](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527) 產物，唔係 current-main build。未有 current-main IPA 驗證。

QEMU Build & Release [#48084281474](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/48084281474) 喺 UTM dependency build 失敗；未有 QEMU JIT/TCI runtime artifact 或 full-system guest boot。Pinned FEXCore iOS archive 因包含 GPL-3.0-or-later 修改，同 App GPL-2.0-only licence 有衝突，仍然只供私人研究、不可 link/ship；16 KiB host-page/W^X runtime adapter 亦未完成。

**未有實體 iPad guest execution 驗證。** Host tests、hosted ARM64 execution、simulator build 同 IPA packaging 都唔可以代替實機驗收。

## 完整架構計劃

完整嘅逐個元件架構、連接流程同開發里程碑已整理喺[延伸架構計劃](docs/ARCHITECTURE_PLAN.md)。內容包括 Kenran Butō 執行路由、翻譯快取、AOT／Interpreter、CPU backend、Linux／Windows guest、圖像轉換、QEMU／UTM 全系統模擬、輸入／聲音／網絡／儲存、Apple 記憶體限制同 licence 邊界。計劃中嘅元件唔代表已經整合，亦唔代表已經喺實體 iPad 成功執行 guest。 完整上游元件及授權分流見[元件／授權清單](docs/GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md)；GPL-3.x 同 Apache-2.0 候選項目只會喺獨立嘅 [Akatsubaki Plus](https://github.com/Akatsubaki-Emu/akatsubaki-plus) 評估，唔會直接放入 GPL-2.0-only 主程式。

## Kenran Butō 混合执行架構

**Kenran Butō（絢爛舞踏）** 係 Akatsubaki Emu 入面负責客體执行嘅混合架構。佢将客體載入器、x86-64 解譯器、可選 ARM64 AOT 翻譯路径，同 Linux 风格係統調用層整合埋一齐。

```text
導入客體执行檔
      |
      v
ELF 格式檢查及載入
      |
      v
客體記憶體、堆栈及程序狀态
      |
      v
x86-64 指令分派
   /          \
  v            v
AOT 翻譯     Interpreter
  \            /
   v          v
客體係統調用及 Runtime ABI
          |
          v
主控臺、輸入及沙盒檔案
```

AOT 只係优化選項，唔係执行嘅必要条件。遇到唔支援嘅指令或者唔符合翻譯条件嘅区块，就要交返畀 Interpreter 處理。iOS 诊断执行流程嘅設計目標係唔依赖無法取得嘅 JIT entitlement。

## 計劃中嘅 Linux／Windows 執行架構

目標唔係喺 iOS 入面模擬完整 ARM64 Linux kernel，亦唔係開機載入 ARM64 Linux guest。iOS 本身已經係 ARM64/Darwin host。Kenran Butō 只會提供 FEXCore 同 x86-64 rootfs 所需嘅最基本 x86-64 Linux user-mode ABI 同 host adapter：

```text
Windows x86-64 app → Wine → 部分 Proton components
                         ↓
              FEXCore（x86-64 → ARM64）
                         ↓
        Darwin 上嘅 Kenran Butō Linux personality
                         ↓
                    iOS／Metal
```

Linux personality 只按 workload 實際需要提供 dynamic ELF loader、memory、syscalls、process/thread、TLS、signals/futex、filesystem、clock、event、socket 同 IPC；佢唔係 Linux kernel。先令 dynamic Linux console app 經 FEXCore 運行，再加入 Wine，之後先加入部分 Proton components。

| DirectX | 計劃圖像路徑 | 目前狀態 |
|---|---|---|
| D3D8–D3D11 | DXVK → Vulkan → MoltenVK → Metal | 未整合；要先通過 iOS Vulkan feature 同 licence 檢查 |
| D3D12 | 只有喺 Vulkan features 足夠時先用 VKD3D-Proton → Vulkan → MoltenVK；否則要自訂 D3D12-to-Metal RHI | 未整合；屬後期高風險目標。Apple Metal Shader Converter 只轉換 shader IR，唔係 D3D12 API runtime。 |

Pinned FEXCore 有 GPL-3.0-or-later provenance blocker，唔符合 App GPL-2.0-only licence；MoltenVK Apache-2.0 亦有獨立 combined-work licence gate。呢個係計劃，唔係已實現功能；P0 實體裝置 guest execution 仍然優先。詳情見[完整計劃](docs/IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md)，以及 [GPL-2.0-only 相容上游元件清單](docs/GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md)。
## 支援范围同限製

| 項目 | 目前情况 |
| --- | --- |
| 静态 x86-64 Linux ELF | 有限度执行路径正在開發及测試；未确認實體 iPad 执行 |
| 一般 Linux 發行版 | 未支援；動态連結、係統調用同程序語義仍然未完整 |
| Windows PE 程式 | 目前以檢查及中继資料為主；未有 Windows 执行环境 |
| Wine／Proton | 未整合成可用嘅 Windows Runtime |
| QEMU 全係統虚拟機 | 獨立 no-JIT TCI 路徑；目前 build run 正在編譯 UTM dependencies，未有 runtime artifact 或 guest boot |
| FEXCore | iOS ARM64 static artifact 同 consumer link probe 通過，但 pinned core 有 GPL-3.0-or-later 修改，與 App GPL-2.0-only 不相容；private research only，唔可以 link/ship，16 KiB/W^X integration 未完成 |
| Box64 | 有桥接接口，但未有经過驗證并随 App 啟用嘅 Runtime |
| 圖像、聲音及控製器 | 未确認有完整客體圖像／聲音转换或者輸入支援 |
| iOS／iPadOS | 主要開發目標，仍属實驗阶段 |
| tvOS／visionOS | 實驗性開發目標，未建立客體执行能力 |

項目第一阶段嘅目標係喺實體 iPad 上啟動一個已知可靠嘅静态 ELF 测試程式，确認主控臺輸入輸出、正常退出同重復啟動時嘅沙盒檔案狀态。未完成呢啲驗收之前，唔会聲称可以運行一般 PC 游戏。

## 下載

请只用官方項目渠道：

- [GitHub 項目主頁](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu)
- [所有 Releases](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases)
- [Main 正式發佈渠道](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/main)
- [Nightly 開發版本](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/nightly)
- [Core-only iOS 0.1.711 Actions artifact](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859) · [Build workflow](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml)
- [官方 AltStore Source](https://akatsubaki-emu.github.io/AltSource.json)

<a href="https://altdirect.app/?url=https://akatsubaki-emu.github.io/AltSource.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" width="190" alt="Add Akatsubaki Emu source"></a>

| 渠道 | 用途 |
| --- | --- |
| Main | 指定嘅主要發佈渠道 |
| Nightly | 最新開發快照，可能唔稳定 |
| Core-only | QEMU-free 診斷版本；[0.1.711 Actions artifact](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859) |

IPA 如果冇特別注明，通常係未签署套件。下載到 IPA 唔代表可以直接安装或者成功運行；请按自己装置同签署工具嘅要求處理。

## 喺 iPhone／iPad 安装

1. 去官方 Releases 或成功完成嘅 GitHub Actions 發佈工作，下載 iOS IPA。
2. 如果發佈頁面有 SHA-256 checksum，可以下載對應檔案核對 IPA。
3. 準備支援該 IPA 嘅签署／侧載工具，例如 [SideStore](https://sidestore.io/)。
4. 跟返 [SideStore 官方文件](https://docs.sidestore.io/)完成配對、签署同安装。
5. 如果安装或者刷新失败，先檢查工具显示嘅錯誤，再去 GitHub Issues 提交資料。

IPA 係未签署测試套件嘅话，单纯放入「檔案」App 并唔会自動安装。签署資格、有效期、entitlements、記憶體限製同 JIT 能力会受 Apple 帐户、装置、係統版本同安装方法影响。香港地区或者香港 Apple 帐户唔会自動解除呢啲限製。

## 香港用户要留意

- 而家冇独立嘅香港版 IPA；呢份文件只係香港粤語使用指南。
- 唔需要為咗跟呢份指南而更改 Apple 帐户国家／地区。
- 網絡供應商、DNS、学校或者公司網絡可能影响下載；項目冇因此承诺提供香港專用镜像。
- JIT、可执行記憶體權限同后臺执行能力，取决于 iOS 版本、装置、签署方式、entitlements 同相關工具，唔係改地区設定就可以開啟。
- 请只導入自己有合法使用權嘅 BIOS、韧體、作業係統映像、游戏同其他檔案。唔好分享未经授權嘅游戏或者係統映像。
- 呢份指南唔係法律意见，亦唔代表 Apple 對任何侧載方法提供支援。

## 测試诊断版本

[Core-only iOS 测試指南](docs/CORE_ONLY_IOS_TEST_BUILD.md)介绍点样使用唔包含 QEMU 嘅诊断構建，同埋执行测試套件入面嘅客體程式。現有测試重点包括：

- x86-64 指令执行同 Interpreter 后備路径；
- Linux `uname` 同主控臺文字輸出；
- 標準輸入、回显同互動流程；
- 客體建立檔案，以及第二次啟動后檔案内容仍然存在。

测試檔案持久性時，要用同一個已導入嘅檔案連續啟動两次。重新導入会建立新嘅游戏沙盒，咁就唔可以用嚟驗證旧沙盒嘅持久性。

主機测試、原生测試程式、模拟器構建同 IPA 打包都係有用證據，但唔可以代替實體 iPad 测試。

## 回报問题

提交 Issue 時，尽量提供：

- iPhone／iPad 型號同 iOS／iPadOS 版本；
- Akatsubaki Emu 版本、commit 或 Release 連結；
- 安装／签署工具同版本；
- 重現步骤、預期結果同實際結果；
- 完整錯誤訊息、相關 Build Log 或 Crash Log。

公開日志之前，記得遮盖 Apple ID、驗證碼、Access Token、私人網址、證书、私钥同其他個人資料。

## 開發及項目文件

- [官方文件網站](https://akatsubaki-emu.github.io/docs/)
- [首次可用 iOS 版本驗收清单](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Core-only iOS 構建及测試指南](docs/CORE_ONLY_IOS_TEST_BUILD.md)
- [Kenran Butō 架構說明](docs/HYBRID_RUNTIME_ARCHITECTURE.md)
- [贡献指南](CONTRIBUTING.md)
- [問题追踪](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [第三方軟件及授權聲明](THIRD_PARTY_NOTICES.md)

## 第三方項目及致谢

Akatsubaki Emu 会使用、構建或者研究多個独立開源項目。以下項目嘅角色唔一样，唔代表每個項目都已经成為可用嘅 App 后端：

- **QEMU：** 用于独立嘅全係統模拟器整合路径；完整依赖及链接對象授權審查未完成。
- **UTM：** QEMU 構建及整合相關來源。UTM 自身的構建輸入及補丁仍按 Apache-2.0 等原有授權處理；App 內的原生橋接已改為 Akatsubaki 獨立編寫，並分類為 GPL-2.0-only。
- **FEXCore：** 上游 baseline 係 MIT，但 pinned FEXCore 內有 GPL-3.0-or-later 修改；run 17 static artifact 同 consumer link probe 已通過，但同 App GPL-2.0-only 不相容。只可作私人研究，唔可以 link/ship。
- **Box64：** MIT 授權上游項目；目前係架構參考，未有已啟用嘅 Box64 Runtime。
- **DroidDeck：** 上游 Repository 採用 GPL-3.0-only，只作功能及架構參考；冇複製或整合其源代碼。
- **MeloNX：** 只作概念及架構參考；冇復製或者整合其源代碼。
- **a32rt：** Apache-2.0 ARM32 Runtime 候選項目／參考。
- **Wine 同 Proton：** Windows API 同游戏 Runtime 研究參考，未整合成完整 Windows 执行环境。
- **StikDebug 同 LocalDevVPN：** 外部 JIT 啟動整合工具；唔会因為提及佢哋就代表 App 已经可以喺所有装置使用 JIT。

以上致谢唔代表上游項目認可、合作或者授權 Akatsubaki Emu 使用其商標。具體版本、来源同授權范围请睇 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 授權及品牌

項目原創軟件、建置／測試程式碼、CI 設定、項目設定及文件，除 `.reuse/dep5` 另行分類的第三方素材外，均按 **GNU GPL-2.0-only** 授權。App 內原生橋接現為獨立編寫的 GPL-2.0-only 程式碼；QEMU Runtime 仍須審核 UTM 來源的建置／補丁輸入、連結依賴及整合發佈模式，未獲批准前不可發佈。

GPL-2.0-only 并唔代表軟件禁止商業發佈；分發者必须遵守授權条款，包括适用作品嘅對應源代碼義务。请睇 [LICENSE](LICENSE)、[.reuse/dep5](.reuse/dep5) 同 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

**Akatsubaki Emu 名称、標志、圖示、截圖同 artwork 保留所有權利，唔包括喺 GPL 授權入面。** Fork 可以按 GPL 条款修改同分發軟件，但必须使用其他項目名称同自己嘅品牌素材；要使用 Akatsubaki Emu 名称或者作品，就要另外取得书面許可。

Akatsubaki Emu 係独立項目，唔隶属于、唔代表亦唔获 Valve Corporation 認可或赞助。Steam 係 Valve Corporation 嘅商標。項目唔保證任何特定游戏、服务或者反作弊係統可以兼容。

---

<div align="center">
  <sub>由 Akatsubaki Emu 社群公開開發。</sub>
</div>
