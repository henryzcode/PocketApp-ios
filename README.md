# PocketApp-ios

**PocketAI (ESP32-S3) 的 iPhone / iOS 手机端协同大脑**（纯原生 SwiftUI，零第三方依赖）。

将云端 API 与网络、STT 语音识别、TTS 语音合成、持久化多轮对话记忆以及 iOS 原生手机控制工具调用全部迁移至 iPhone；当 ESP32-S3 连上 iPhone 个人热点或同一局域网 Wi-Fi 时自动发现并无缝接管，断开时 ESP32 自动回退独立模式。

## 核心能力
- **零配置自动发现与无缝衔接（PocketLink v1）**：同时使用 Apple `Network.framework` Bonjour（`_pocketai._tcp`）与 UDP 信标（`:8766`）自动发现 ESP32，并通过 `URLSessionWebSocketTask` 建立低延迟双向语音流，支持即时打断（Barge-in）。
- **多云端 AI 通道 + iOS 离线语音兜底**：
  - **STT**：火山引擎豆包语音 Flash ASR / Groq Whisper / OpenAI Whisper。
  - **LLM（原生 Function Calling 多轮工具循环）**：火山方舟 Ark / Google Gemini / OpenAI 兼容接口。
  - **TTS（输出 16 kHz PCM 流回 ESP32 扬声器并同步字幕）**：火山引擎 TTS V3 & V1 / Gemini TTS / OpenAI TTS / iOS 原生 `AVSpeechSynthesizer` 离线 PCM 合成自动兜底。
- **持久化对话记忆**：保存在 App 文档目录 `pocket_memory.json`，支持查看对话与工具调用记录并一键清空。
- **Apple 官方合规 iPhone 控制工具（11 个内置工具）**：
  - `run_shortcut`（直接运行 iPhone「快捷指令」任意自动化）、`open_app`、`open_url`、`open_maps_navigation`、`call_phone`、`compose_sms`、`set_clipboard`、`get_clipboard`、`create_calendar_event`、`create_reminder`、`get_device_status`。

## 在 macOS / Xcode 中构建运行
1. 安装 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`），在项目根目录执行：
   ```bash
   xcodegen generate
   open PocketApp.xcodeproj
   ```
2. 在 Xcode 的 **Signing & Capabilities** 选择你的 Apple ID / Team，将 App 安装到 iPhone（iOS 16.0+）。
3. 首次打开时允许「本地网络」权限；在 **设置** 中填入火山引擎 / Gemini / Groq / OpenAI 密钥（TTS 留空则自动用 iOS 本地语音合成）。
4. 打开 iPhone 个人热点（或与刷入最新 `dev` 固件的 [PocketAI](https://github.com/henryzcode/PocketAI) 连入同一 2.4 GHz Wi-Fi），顶部绿灯亮起即完成无缝衔接。

## 协议文档
详见 [docs/POCKETLINK_PROTOCOL.md](docs/POCKETLINK_PROTOCOL.md)。
