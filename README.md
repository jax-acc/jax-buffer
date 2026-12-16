# Jax Buffer

> macOS 原生 Swift 60fps 2.5D 奶蛙互动桌宠 × 多模态工作流暂存插件台｜纯本地离线、非商用开源

**Jax Buffer V2** 是使用纯原生 **Swift 6 + SwiftUI + AppKit** 从零重构的 macOS 桌面陪伴与效率工作台（零 Flutter / Electron 运行时）。启动即在桌面以透明置顶浮窗站稳一只 60fps 透明独立帧 2.5D 奶蛙，支持自然神态演绎、互动喂食、无损音画同步舞蹈与可扩展的桌宠插件生态。

---

## 下载与安装（推荐普通用户）

请前往右侧 **[Releases](https://github.com/jax-acc/jax-buffer/releases)** 下载最新正式版 `.dmg` 安装包（已通过 **Apple Developer ID 签名与 Apple 官方公证**，下载后可直接拖入「应用程序」打开，无 Gatekeeper“已损坏 / 无法验证开发者”拦截）：

| 安装包文件名 | 适用机型 | 系统要求 |
| --- | --- | --- |
| `JaxBuffer-v2.1.0-macos-universal.dmg` | **Apple Silicon（M1–M4）与 Intel Mac 通用** | macOS 14.0 (Sonoma) 及以上 |

1. **安装**：双击下载好的 `.dmg`，将 **`Jax Buffer.app`** 拖入右侧 **`Applications`（应用程序）** 文件夹，随后打开即可（顶部菜单栏会出现奶蛙图标）。
2. **完整性校验（可选）**：下载同版本的 `SHA256SUMS.txt` 后，在终端执行：
   ```sh
   shasum -a 256 -c SHA256SUMS.txt
   ```
3. **跨应用拖拽自动补填「辅助功能」授权（仅使用 Buffer 充能混合投递时按需开启）**：
   - 打开 **系统设置 → 隐私与安全性 → 辅助功能**，开启 **`Jax Buffer`**；
   - 未授权时也能完整使用桌宠与 Buffer 暂存功能，拖出含文字的混合卡片时正文会自动复制到剪贴板，按 `⌘V` 粘贴即可。

---

## 核心特性

### 1. 60fps 2.5D 活体奶蛙桌宠（默认「搭话模式」）
- **全套 60fps 透明独立帧动画与分层性能引擎**：支持顺滑待机眨眼、窗沿停靠托腮、犯困打盹、巡街散步、拎起拖拽弹性落地、防抽风交互反馈及 12 组经典网友神态姿态（托腮、挑衅、抱臂、功夫出拳、高踢腿等）自动衔接；内置有界帧缓存、按需解码与内存压力自适应调度，安装包体积减半的同时保持无损透明通道与流畅 60fps。
- **跨端共享资产与声明式目录底座**：运行时素材、JSON 清单、行为编排与 Schema 统一收敛于顶层 `assets/` 单一真源（支持 macOS 与后续 Windows 客户端直接复用），配备空间避让布局求解器，减少桌宠与常驻面板互相遮挡。
- **7 支无损音画同步舞蹈**：48 kHz 双声道 Apple Lossless 原声驱动画面精确同步播放，动作与音频一体化调度，右键菜单或菜单栏可随时点舞。
- **6 款风味零食投喂**：燕麦饼、热牛奶、活力果饮、跳跳糖、奶油糖与神秘辣椒，不同食物触发对应进食动画与后续连招反应。
- **专注防打扰与模式切换**：支持「搭话」「安静陪伴」「打盹」三档模式，全屏演示/观影时自动静默守护。

### 2. 常驻右键快控面板与可扩展插件
右键点击奶蛙即可呼出柔陶手账风格常驻面板（记忆上次停留页面与二级插件面板，双击空白处收起），首页横向插件栏一键启用并体验：
- **Buffer 充能（多模态暂存缓冲区）**：支持文字、连续 `⌘V` 粘贴截图/图片、拖入音视频或任意文件、快速预览（Quick Look）、双击行内编辑、跨应用拖入外部 AI 输入框自动投递，以及奶蛙吞吐特效与摇晃吐回互动。
- **健康提醒**：可自定义喝水与久坐提醒，触发时奶蛙递水演出并弹出柔陶卡片。
- **寻蛙小游戏**：在画面中寻找流泪的奶蛙，配备放大镜与奶蛙多轮吐槽/帮找互动。
- **AI 慢脑对话（默认关闭，可选启用）**：支持 OpenAI 官方、DeepSeek、自定义 OpenAI 兼容网关及本机 MLX / Ollama / 自建服务；**无内置密钥**，用户自带的 API Key 仅安全存于本机 macOS 钥匙串（Keychain）。

---

## 从源码编译与测试

前置要求：**macOS 14.0+**、**Xcode 16+ / Swift 6.0+**、**Python 3**（打包前校验仅使用标准库）。开发和测试可设置 `JAX_BUFFER_ASSETS_DIR` 指向完整资产目录。路径无效会直接报错。组装后的应用只使用包内资源。

```sh
# 1. 校验内置与插件运行时资源清单（零缺图 / 零多余文件）
python3 scripts/check_runtime_assets.py

# 2. 运行纯逻辑桌宠内核单测（PetCore）
swift test --package-path Packages/PetCore

# 3. 运行应用层、Buffer 领域与体验集成单测
swift test

# 4. 本地编译、ad-hoc 签名并直接启动 Jax Buffer.app
./scripts/run_dev_macos.sh

# 仅编译打包不启动（输出位于 build/release/Jax Buffer.app）
./scripts/run_dev_macos.sh --release --build-only
```

> 如需构建 **Universal（arm64 + x86_64）Apple 公证版 DMG**，可参考 [scripts/release_macos.sh](scripts/release_macos.sh)（需本机钥匙串已安装 `Developer ID Application` 证书与 `xcrun notarytool` 凭据，脚本不含任何硬编码密钥；外部贡献者可用 `--dry-run` 执行双架构构建、临时签名和免挂载镜像校验，跳过 Developer ID 签名和公证）。

---

## 工程架构概览

```text
.
├── Package.swift                 # SwiftPM 工程入口（零第三方依赖）
├── assets/                       # 跨端运行时清单、内置包、插件、图标及 Schema
├── Packages/PetCore/             # 纯逻辑桌宠内核（状态机、策略门控、认知/AI 适配契约、单测）
├── Sources/
│   ├── BufferDomain/             # Buffer 暂存领域模型、持久化存储与附件仓库
│   ├── SettingsDomain/           # 响应式设置中心（零密钥明文落盘）
│   ├── PetScenarios/             # 场景编排与自动化验收夹具
│   └── JaxBufferApp/             # macOS 原生宿主、Clay UI 组件库和插件模块
├── Tests/BufferDomainTests/      # 应用层与全链路集成测试
└── scripts/                      # 资源校验、本地构建与正式公证打包脚本
```

### 分支说明
- **`main` 分支**：最新纯原生 Swift 开源版（当前 `v2.1.0`，含跨端共享 `assets/` 底座与性能优化架构）。
- **`v1` 分支 / `v1.0.0` Tag**：初代发布归档（仅保留 V1 公开说明与历史 Releases 安装包）。

---

## 隐私与安全承诺

- **纯本地离线优先**：全部暂存条目、附件与设置仅保存在本机 `~/Library/Application Support/top.jaxcn.buffer/`，无账号登录、无云端同步、无遥测埋点。
- **密钥隔离**：可选 AI 功能的 API Key 仅通过 macOS `Security.framework` 写入系统钥匙串，绝不写入 JSON 配置、日志文件或仓库代码；默认开启隐私脱敏，不向外部模型发送真实窗口标题。

---

## 非商用开源协议与版权声明

- **代码许可（严禁商用）**：本项目源代码采用 **[PolyForm Noncommercial License 1.0.0](LICENSE)** 发布。你可以免费用于个人学习、研究、体验与非商业二创分享，**严格禁止任何形式的商业用途、付费打包分发、转售或商业服务集成**。
- **角色形象与音频版权声明**：内置的奶蛙二创动画与舞曲音频仅供个人学习与非商业桌面陪伴体验，相关原角色形象与音乐版权均归各自原作者及版权方所有，严禁用于任何商业场景。
- **侵权快速下架通道**：如本仓库或安装包内任何形象、音频或其他素材涉及版权侵权，请联系 **`jaxops@163.com`**，确认后第一时间下架处理。
