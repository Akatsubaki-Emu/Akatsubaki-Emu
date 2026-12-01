# Akatsubaki Emu — 香港粵語版

> [English](README.md) · [日本語](README_JP.md) · [官方網站](https://akatsubaki-emu.github.io/?region=auto)

[![License: GPL-2.0-only](https://img.shields.io/badge/License-GPL--2.0--only-blue.svg)](https://spdx.org/licenses/GPL-2.0-only.html)
[![Build and release](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml)
[![Core-only iOS build](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml)

<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="140" alt="Akatsubaki Emu app icon">
  <p><strong>为 Apple 装置开发紧凑型客体软件模拟环境。</strong></p>
</div>

呢份系用香港粤语写嘅项目介绍同使用指南。呢个系同一个 Akatsubaki Emu 项目，唔系独立嘅香港版 App，亦唔代表香港地区有专用功能或者额外兼容性。

## 项目简介

**Akatsubaki Emu** 系一个为 iOS／iPadOS 开发中嘅实验性模拟器项目，亦有早期 tvOS 同 visionOS 开发目标。项目想喺 Apple 装置上运行其他平台嘅客体软件；现阶段重点系建立可靠嘅 x86-64 客体执行基础。

项目仍然开发紧，未可以当成完整 PC 模拟器使用。下载、签署或者安装到 IPA，唔等于客体系统、应用程式或者游戏已经可以运行。

## 目前开发进度

<kbd>PARTIALLY VERIFIED</kbd> <sub>状态记录：2026 年 12 月 1 日</sub>

而家项目已经连通一条有限度嘅静态 x86-64 ELF 客体执行流程。解译器、客体记忆体、ELF Loader、程序启动环境、系统调用处理同文字主控台会一齐开发同测试。

- **x86-64 Interpreter：** 支援一部分整数、位元操作同 SSE2 指令；未支援嘅指令仍然要继续补齐。
- **ARM64 AOT：** 可以将符合条件嘅部分客体指令区块翻译成 ARM64 原生代码；呢条路径仍然有限制，Interpreter 继续负责后备执行。
- **客体记忆体同 ELF Loader：** 正喺完善地址空间、载入权限、程序堆栈同资源清理。
- **Linux ABI：** 已有一部分诊断用途系统调用、标准输入输出同沙盒档案操作；未实现完整 Linux 用户空间。
- **文字主控台：** 有基本输出、输入、暂停、继续同停止流程；唔代表已经有完整桌面环境。

**目前未有证据确认客体软件已经喺实体 iPad 成功启动。** 主机测试、模拟器测试、成功编译或者 IPA 打包，都唔可以代替实体装置执行测试。

## Kenran Butō 混合执行架构

**Kenran Butō（絢爛舞踏）** 系 Akatsubaki Emu 入面负责客体执行嘅混合架构。佢将客体载入器、x86-64 解译器、可选 ARM64 AOT 翻译路径，同 Linux 风格系统调用层整合埋一齐。

```text
导入客体执行档
      |
      v
ELF 格式检查及载入
      |
      v
客体记忆体、堆栈及程序状态
      |
      v
x86-64 指令分派
   /          \
  v            v
AOT 翻译     Interpreter
  \            /
   v          v
客体系统调用及 Runtime ABI
          |
          v
主控台、输入及沙盒档案
```

AOT 只系优化选项，唔系执行嘅必要条件。遇到唔支援嘅指令或者唔符合翻译条件嘅区块，就要交返畀 Interpreter 处理。iOS 诊断执行流程嘅设计目标系唔依赖无法取得嘅 JIT entitlement。

## 支援范围同限制

| 项目 | 目前情况 |
| --- | --- |
| 静态 x86-64 Linux ELF | 有限度执行路径正在开发及测试；未确认实体 iPad 执行 |
| 一般 Linux 发行版 | 未支援；动态连结、系统调用同程序语义仍然未完整 |
| Windows PE 程式 | 目前以检查及中继资料为主；未有 Windows 执行环境 |
| Wine／Proton | 未整合成可用嘅 Windows Runtime |
| QEMU 全系统虚拟机 | 独立开发路径；发布前仍要完成第三方授权及依赖审查 |
| FEXCore | 有构建 iOS ARM64 SDK 输入，但未成为 App 入面可用嘅执行后端 |
| Box64 | 有桥接接口，但未有经过验证并随 App 启用嘅 Runtime |
| 图像、声音及控制器 | 未确认有完整客体图像／声音转换或者输入支援 |
| iOS／iPadOS | 主要开发目标，仍属实验阶段 |
| tvOS／visionOS | 实验性开发目标，未建立客体执行能力 |

项目第一阶段嘅目标系喺实体 iPad 上启动一个已知可靠嘅静态 ELF 测试程式，确认主控台输入输出、正常退出同重复启动时嘅沙盒档案状态。未完成呢啲验收之前，唔会声称可以运行一般 PC 游戏。

## 下载

请只用官方项目渠道：

- [GitHub 项目主页](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu)
- [所有 Releases](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases)
- [Main 正式发布渠道](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/main)
- [Nightly 开发版本](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/nightly)
- [Core-only iOS 诊断构建](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml)
- [官方 AltStore Source](https://akatsubaki-emu.github.io/AltSource.json)

<a href="https://altdirect.app/?url=https://akatsubaki-emu.github.io/AltSource.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" width="190" alt="Add Akatsubaki Emu source"></a>

| 渠道 | 用途 |
| --- | --- |
| Main | 指定嘅主要发布渠道 |
| Nightly | 最新开发快照，可能唔稳定 |
| Core-only | 用嚟测试有限度 ELF 执行流程嘅诊断版本 |

IPA 如果冇特别注明，通常系未签署套件。下载到 IPA 唔代表可以直接安装或者成功运行；请按自己装置同签署工具嘅要求处理。

## 喺 iPhone／iPad 安装

1. 去官方 Releases 或成功完成嘅 GitHub Actions 发布工作，下载 iOS IPA。
2. 如果发布页面有 SHA-256 checksum，可以下载对应档案核对 IPA。
3. 准备支援该 IPA 嘅签署／侧载工具，例如 [SideStore](https://sidestore.io/)。
4. 跟返 [SideStore 官方文件](https://docs.sidestore.io/)完成配对、签署同安装。
5. 如果安装或者刷新失败，先检查工具显示嘅错误，再去 GitHub Issues 提交资料。

IPA 系未签署测试套件嘅话，单纯放入「档案」App 并唔会自动安装。签署资格、有效期、entitlements、记忆体限制同 JIT 能力会受 Apple 帐户、装置、系统版本同安装方法影响。香港地区或者香港 Apple 帐户唔会自动解除呢啲限制。

## 香港用户要留意

- 而家冇独立嘅香港版 IPA；呢份文件只系香港粤语使用指南。
- 唔需要为咗跟呢份指南而更改 Apple 帐户国家／地区。
- 网络供应商、DNS、学校或者公司网络可能影响下载；项目冇因此承诺提供香港专用镜像。
- JIT、可执行记忆体权限同后台执行能力，取决于 iOS 版本、装置、签署方式、entitlements 同相关工具，唔系改地区设定就可以开启。
- 请只导入自己有合法使用权嘅 BIOS、韧体、作业系统映像、游戏同其他档案。唔好分享未经授权嘅游戏或者系统映像。
- 呢份指南唔系法律意见，亦唔代表 Apple 对任何侧载方法提供支援。

## 测试诊断版本

[Core-only iOS 测试指南](docs/CORE_ONLY_IOS_TEST_BUILD.md)介绍点样使用唔包含 QEMU 嘅诊断构建，同埋执行测试套件入面嘅客体程式。现有测试重点包括：

- x86-64 指令执行同 Interpreter 后备路径；
- Linux `uname` 同主控台文字输出；
- 标准输入、回显同互动流程；
- 客体建立档案，以及第二次启动后档案内容仍然存在。

测试档案持久性时，要用同一个已导入嘅档案连续启动两次。重新导入会建立新嘅游戏沙盒，咁就唔可以用嚟验证旧沙盒嘅持久性。

主机测试、原生测试程式、模拟器构建同 IPA 打包都系有用证据，但唔可以代替实体 iPad 测试。

## 回报问题

提交 Issue 时，尽量提供：

- iPhone／iPad 型号同 iOS／iPadOS 版本；
- Akatsubaki Emu 版本、commit 或 Release 连结；
- 安装／签署工具同版本；
- 重现步骤、预期结果同实际结果；
- 完整错误讯息、相关 Build Log 或 Crash Log。

公开日志之前，记得遮盖 Apple ID、验证码、Access Token、私人网址、证书、私钥同其他个人资料。

## 开发及项目文件

- [官方文件网站](https://akatsubaki-emu.github.io/docs/)
- [首次可用 iOS 版本验收清单](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Core-only iOS 构建及测试指南](docs/CORE_ONLY_IOS_TEST_BUILD.md)
- [Kenran Butō 架构说明](docs/HYBRID_RUNTIME_ARCHITECTURE.md)
- [贡献指南](CONTRIBUTING.md)
- [问题追踪](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [第三方软件及授权声明](THIRD_PARTY_NOTICES.md)

## 第三方项目及致谢

Akatsubaki Emu 会使用、构建或者研究多个独立开源项目。以下项目嘅角色唔一样，唔代表每个项目都已经成为可用嘅 App 后端：

- **QEMU：** 用于独立嘅全系统模拟器整合路径；完整依赖及链接对象授权审查未完成。
- **UTM：** QEMU 构建及整合相关来源。UTM 自身的构建输入和补丁继续按 Apache-2.0 等原有许可处理；App 内原生桥接已改为 Akatsubaki 独立编写，并分类为 GPL-2.0-only。
- **FEXCore：** MIT 授权上游项目；有独立 iOS ARM64 SDK 构建，但未整合成可用后端。
- **Box64：** MIT 授权上游项目；目前系架构参考，未有已启用嘅 Box64 Runtime。
- **DroidDeck：** Apache-2.0 项目，作为功能及架构参考。
- **MeloNX：** 只作概念及架构参考；冇复制或者整合其源代码。
- **a32rt：** Apache-2.0 ARM32 Runtime 候选项目／参考。
- **Wine 同 Proton：** Windows API 同游戏 Runtime 研究参考，未整合成完整 Windows 执行环境。
- **StikDebug 同 LocalDevVPN：** 外部 JIT 启动整合工具；唔会因为提及佢哋就代表 App 已经可以喺所有装置使用 JIT。

以上致谢唔代表上游项目认可、合作或者授权 Akatsubaki Emu 使用其商标。具体版本、来源同授权范围请睇 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 授权及品牌

项目原创软件、构建／测试代码、CI 配置、项目配置和文档，除 `.reuse/dep5` 另行分类的第三方素材外，均按 **GNU GPL-2.0-only** 授权。App 内原生桥接现为独立编写的 GPL-2.0-only 代码；QEMU Runtime 仍须审核 UTM 来源的构建／补丁输入、链接依赖和整合发布模式，未获批准前不可发布。

GPL-2.0-only 并唔代表软件禁止商业发布；分发者必须遵守授权条款，包括适用作品嘅对应源代码义务。请睇 [LICENSE](LICENSE)、[.reuse/dep5](.reuse/dep5) 同 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

**Akatsubaki Emu 名称、标志、图示、截图同 artwork 保留所有权利，唔包括喺 GPL 授权入面。** Fork 可以按 GPL 条款修改同分发软件，但必须使用其他项目名称同自己嘅品牌素材；要使用 Akatsubaki Emu 名称或者作品，就要另外取得书面许可。

Akatsubaki Emu 系独立项目，唔隶属于、唔代表亦唔获 Valve Corporation 认可或赞助。Steam 系 Valve Corporation 嘅商标。项目唔保证任何特定游戏、服务或者反作弊系统可以兼容。

---

<div align="center">
  <sub>由 Akatsubaki Emu 社群公开开发。</sub>
</div>
