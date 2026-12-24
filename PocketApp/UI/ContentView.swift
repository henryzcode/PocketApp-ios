import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var orchestrator: PocketOrchestrator

    var body: some View {
        TabView {
            ChatTabView(orchestrator: orchestrator)
                .tabItem {
                    Label("对话", systemImage: "bubble.left.and.bubble.right.fill")
                }

            ControlTabView(orchestrator: orchestrator)
                .tabItem {
                    Label("快捷控制", systemImage: "wand.and.stars")
                }

            SettingsTabView(orchestrator: orchestrator)
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
        }
        .tint(Color(red: 0.22, green: 0.74, blue: 0.97))
    }
}

private struct ChatTabView: View {
    @ObservedObject var orchestrator: PocketOrchestrator
    @ObservedObject var memory: ConversationMemory
    @State private var inputText = ""

    init(orchestrator: PocketOrchestrator) {
        self.orchestrator = orchestrator
        self.memory = orchestrator.memory
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(orchestrator.linkStatus.connected ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(orchestrator.linkStatus.connected
                         ? "\(orchestrator.linkStatus.statusText) · \(orchestrator.activityStatus)"
                         : orchestrator.linkStatus.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground))

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            if memory.entries.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("无缝协同已就绪")
                                        .font(.headline)
                                    Text("1. 打开 iPhone 个人热点或与 ESP32 连在同一 Wi-Fi，App 会自动发现并无缝接管小智。\n2. 喊出「你好小智 / 小智小智」语音对话，或在下方直接输入文字。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                                .background(Color(.secondarySystemBackground))
                                .cornerRadius(12)
                            }
                            ForEach(memory.entries) { entry in
                                ChatBubbleView(entry: entry)
                                    .id(entry.id)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: memory.entries.count) { _ in
                        if let last = memory.entries.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("发消息给小智（如：帮我导航去火车站）", text: $inputText)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        let t = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !t.isEmpty else { return }
                        inputText = ""
                        orchestrator.sendManualText(t)
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .padding(10)
                            .background(Color.accentColor)
                            .foregroundStyle(.black)
                            .clipShape(Circle())
                    }
                }
                .padding(10)
                .background(Color(.secondarySystemBackground))
            }
            .navigationTitle("PocketApp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { orchestrator.linkClient.reconnectNow() } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    Button(role: .destructive) { orchestrator.memory.clear() } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
    }
}

private struct ChatBubbleView: View {
    let entry: ChatEntry

    var body: some View {
        HStack {
            if entry.role == "user" { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 6) {
                if entry.role == "tool", let name = entry.toolName {
                    Text("工具 · \(name)")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
                Text(entry.content)
                    .font(.subheadline)
                if let path = entry.imagePath, let uiImg = UIImage(contentsOfFile: path) {
                    Image(uiImage: uiImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 220, height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(bubbleColor)
            .cornerRadius(14)
            if entry.role != "user" { Spacer(minLength: 40) }
        }
    }

    private var bubbleColor: Color {
        switch entry.role {
        case "user": return Color(red: 0.02, green: 0.41, blue: 0.63)
        case "tool": return Color(red: 0.12, green: 0.16, blue: 0.24)
        default: return Color(.secondarySystemBackground)
        }
    }
}

private struct ControlTabView: View {
    @ObservedObject var orchestrator: PocketOrchestrator
    @State private var shortcutName = ""
    @State private var lastOutput = "尚未测试"

    var body: some View {
        NavigationStack {
            Form {
                Section("iOS 原生控制说明") {
                    Text("iOS 不允许第三方 App 直接模拟全局触控，PocketApp 使用 Apple 官方合规方案：\n• 快捷指令（Shortcuts）：AI 可直接按名称触发你的任意自动化\n• 系统能力：打开 App、苹果地图导航、日历日程、提醒事项、剪贴板、拨号/短信草稿")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("快捷指令测试") {
                    TextField("输入 iPhone 快捷指令名称", text: $shortcutName)
                    Button("运行快捷指令") {
                        Task {
                            let res = await orchestrator.toolExecutor.execute(
                                name: "run_shortcut",
                                argsJson: "{\"name\":\"\(shortcutName)\"}"
                            )
                            lastOutput = res.summary
                        }
                    }
                    .disabled(shortcutName.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section("内置工具快捷测试") {
                    Button("查询设备电量与时间") {
                        Task {
                            let res = await orchestrator.toolExecutor.execute(name: "get_device_status", argsJson: "{}")
                            lastOutput = "\(res.summary)\n\(res.payloadJson)"
                        }
                    }
                    Button("打开微信") {
                        Task {
                            let res = await orchestrator.toolExecutor.execute(name: "open_app", argsJson: "{\"app_name\":\"微信\"}")
                            lastOutput = res.summary
                        }
                    }
                    Button("创建 10 分钟后测试提醒") {
                        Task {
                            let res = await orchestrator.toolExecutor.execute(
                                name: "create_reminder",
                                argsJson: "{\"title\":\"小智测试提醒\",\"minutes_from_now\":10}"
                            )
                            lastOutput = res.summary
                        }
                    }
                    Button("测试画一幅日落海边画") {
                        orchestrator.sendManualText("帮我画一幅可爱的日落海边帆船画")
                        lastOutput = "已发送画画指令，请切回「对话」页和小智屏幕查看画作"
                    }
                }

                Section("执行结果") {
                    Text(lastOutput)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("快捷控制")
        }
    }
}

private struct SettingsTabView: View {
    @ObservedObject var orchestrator: PocketOrchestrator
    @ObservedObject var store: SettingsStore
    @State private var wifiSsid = ""
    @State private var wifiPassword = ""

    init(orchestrator: PocketOrchestrator) {
        self.orchestrator = orchestrator
        self.store = orchestrator.settings
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("屏幕 6 位配对码 & 加密 .env 同步") {
                    Text("小智连上手机后会在屏幕上自动显示 6 位随机数字配对码，输入后即可用硬件 AES-256-GCM 加密互传 .env 与修改 Wi-Fi。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("输入屏幕 6 位数字配对码", text: Binding(
                            get: { store.config.pairPin },
                            set: { store.config.pairPin = String($0.filter(\.isNumber).prefix(6)) }
                        ))
                        .keyboardType(.numberPad)
                        Button("重显配对码") {
                            orchestrator.requestShowPinOnEsp32()
                        }
                        .buttonStyle(.bordered)
                    }
                    Button("从 ESP32 加密拉取 .env") {
                        orchestrator.pullEncryptedEnvFromEsp32()
                    }
                    Button("加密推送 .env 到 ESP32") {
                        orchestrator.pushEncryptedEnvToEsp32()
                    }
                    Text("同步状态：\(orchestrator.envSyncStatus)")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                Section("修改 ESP32 Wi-Fi 配置") {
                    if orchestrator.linkStatus.connected {
                        Text(orchestrator.linkStatus.esp32WifiSsid.isEmpty
                             ? "ESP32 已连接（\(orchestrator.linkStatus.esp32Ip)）"
                             : "ESP32 当前 Wi-Fi：\(orchestrator.linkStatus.esp32WifiSsid)（\(orchestrator.linkStatus.esp32Ip)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("ESP32 尚未连接（连上后即可远程修改其 Wi-Fi）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    TextField("新的 2.4GHz Wi-Fi 名称 (SSID)", text: $wifiSsid)
                    SecureField("新的 Wi-Fi 密码", text: $wifiPassword)
                    Button("加密下发并立即切换 ESP32 Wi-Fi") {
                        orchestrator.updateEsp32Wifi(ssid: wifiSsid, password: wifiPassword)
                    }
                    Text("Wi-Fi 状态：\(orchestrator.wifiSyncStatus)")
                        .font(.caption)
                        .foregroundStyle(.cyan)
                }

                Section("通道选择") {
                    Picker("LLM", selection: $store.config.llmProvider) {
                        ForEach(["auto", "volcengine", "gemini", "openai"], id: \.self) { Text($0) }
                    }
                    Picker("STT", selection: $store.config.sttProvider) {
                        ForEach(["auto", "volcengine", "groq", "openai"], id: \.self) { Text($0) }
                    }
                    Picker("TTS", selection: $store.config.ttsProvider) {
                        ForEach(["auto", "volcengine", "gemini", "openai", "system"], id: \.self) { Text($0) }
                    }
                    VStack(alignment: .leading) {
                        Text(String(format: "语速：%.2fx", store.config.speechSpeed))
                            .font(.caption)
                        Slider(value: $store.config.speechSpeed, in: 0.6...1.8, step: 0.05)
                    }
                    Toggle("操作手机/画画时实时语音播报进度", isOn: $store.config.voiceNarrateTools)
                }

                Section("小智人设与写作风格提示词") {
                    TextEditor(text: $store.config.systemPrompt)
                        .frame(minHeight: 110)
                        .font(.caption)
                    Button("恢复推荐高质量人设/写作提示词") {
                        store.config.systemPrompt = AppConfig.defaultSystemPrompt
                    }
                }

                Section("火山引擎（方舟 LLM + 豆包语音 + 绘画）") {
                    SecureField("VOLC_LLM_API_KEY", text: $store.config.volcLlmApiKey)
                    TextField("VOLC_LLM_MODEL", text: $store.config.volcLlmModel)
                    TextField("火山绘画模型 (如 doubao-seedream-3-0-t2i-250415)", text: $store.config.volcImageModel)
                    TextField("VOLC_APP_ID", text: $store.config.volcAppId)
                    SecureField("VOLC_ACCESS_TOKEN", text: $store.config.volcAccessToken)
                    TextField("VOLC_TTS_VOICE", text: $store.config.volcTtsVoice)
                }

                Section("Google Gemini / Groq / OpenAI") {
                    SecureField("Gemini API Key", text: $store.config.geminiApiKey)
                    TextField("Gemini Model", text: $store.config.geminiModel)
                    SecureField("Groq API Key (Whisper)", text: $store.config.groqApiKey)
                    TextField("OpenAI Base URL", text: $store.config.openaiBaseUrl)
                    SecureField("OpenAI API Key", text: $store.config.openaiApiKey)
                }

                Section("ESP32 连接（留空则自动发现）") {
                    TextField("手动指定 ESP32 IP（可选）", text: $store.config.manualEsp32Ip)
                        .keyboardType(.decimalPad)
                    Button("立即重新连接 ESP32") {
                        orchestrator.linkClient.reconnectNow()
                    }
                }
            }
            .navigationTitle("API 与设置")
        }
    }
}
