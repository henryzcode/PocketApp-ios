import Combine
import Foundation

@MainActor
final class PocketOrchestrator: ObservableObject, PocketLinkDelegate {
    let settings = SettingsStore()
    let memory = ConversationMemory()
    let toolExecutor = PhoneToolExecutor()
    let aiEngine: CloudAiEngine
    let linkClient: PocketLinkClient

    @Published var activityStatus: String = "待机中"
    @Published var envSyncStatus: String = "连接后请查看小智屏幕上的 6 位配对码"
    @Published var wifiSyncStatus: String = "未修改"
    @Published var linkStatus = LinkStatus()

    private var activeTurnTask: Task<Void, Never>?
    private var narrationTask: Task<Void, Never>?
    private var lastNarrationTime: Date = .distantPast
    private var cancellables = Set<AnyCancellable>()

    init() {
        self.aiEngine = CloudAiEngine(toolExecutor: toolExecutor)
        let store = self.settings
        self.linkClient = PocketLinkClient(configProvider: { store.config })
        self.linkClient.delegate = self

        linkClient.$status
            .receive(on: DispatchQueue.main)
            .assign(to: &$linkStatus)
    }

    func start() {
        linkClient.start()
    }

    func stop() {
        activeTurnTask?.cancel()
        linkClient.stop()
    }

    func sendManualText(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        activeTurnTask?.cancel()
        activeTurnTask = Task {
            await handleTextTurn(clean)
        }
    }

    // MARK: - PocketLinkDelegate

    nonisolated func pocketLinkDidWake(word: String, source: String) {
        Task { @MainActor in
            self.activityStatus = "已唤醒 (\(word))"
        }
    }

    nonisolated func pocketLinkDidBargeIn(word: String) {
        Task { @MainActor in
            self.narrationTask?.cancel()
            self.activeTurnTask?.cancel()
            self.linkClient.sendTtsCancel()
            self.activityStatus = "已打断，聆听中..."
        }
    }

    nonisolated func pocketLinkConnectionChanged(_ connected: Bool) {
        Task { @MainActor in
            self.activityStatus = connected ? "ESP32 已接入（手机接管）" : "等待 ESP32 连接"
            if connected {
                self.envSyncStatus = "小智屏幕已显示 6 位配对码，请输入后同步"
            }
        }
    }

    nonisolated func pocketLinkDidReceiveWifiSetAck(ok: Bool, ssid: String, message: String) {
        Task { @MainActor in
            self.wifiSyncStatus = ok ? "成功：\(message)" : "失败：\(message)"
        }
    }

    func requestShowPinOnEsp32() {
        guard linkStatus.connected else {
            envSyncStatus = "ESP32 未连接"
            return
        }
        linkClient.sendShowPin()
        envSyncStatus = "已唤醒小智屏幕显示 6 位配对码"
    }

    func updateEsp32Wifi(ssid: String, password: String) {
        let cleanSsid = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSsid.isEmpty else {
            wifiSyncStatus = "请输入新的 Wi-Fi 名称"
            return
        }
        guard linkStatus.connected, !linkStatus.esp32Mac.isEmpty else {
            wifiSyncStatus = "ESP32 未连接（请先连接后再修改 Wi-Fi）"
            return
        }
        let pin = settings.config.pairPin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pin.count == 6 else {
            wifiSyncStatus = "请先输入小智屏幕上显示的 6 位数字配对码"
            return
        }
        let payloadDict: [String: String] = ["WIFI_SSID": cleanSsid, "WIFI_PASSWORD": password]
        guard let data = try? JSONSerialization.data(withJSONObject: payloadDict),
              let jsonStr = String(data: data, encoding: .utf8),
              let pkt = EnvCrypto.encrypt(pin: pin, macLower: linkStatus.esp32Mac, plaintext: jsonStr) else {
            wifiSyncStatus = "加密失败"
            return
        }
        wifiSyncStatus = "正在加密下发 Wi-Fi（\(cleanSsid)）..."
        linkClient.sendWifiSet(pkt)
    }

    nonisolated func pocketLinkDidReceiveEnvPushAck(ok: Bool, message: String) {
        Task { @MainActor in
            self.envSyncStatus = ok ? "推送成功：\(message)" : "推送失败：\(message)"
        }
    }

    nonisolated func pocketLinkDidReceiveEnvPullResp(ok: Bool, saltB64: String, ivB64: String, dataB64: String, message: String) {
        Task { @MainActor in
            guard ok else {
                self.envSyncStatus = "拉取失败：\(message.isEmpty ? "配对密码错误" : message)"
                return
            }
            let mac = self.linkStatus.esp32Mac
            let pin = self.settings.config.pairPin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let plaintext = EnvCrypto.decrypt(pin: pin, macLower: mac, saltB64: saltB64, ivB64: ivB64, dataB64: dataB64) else {
                self.envSyncStatus = "解密失败：请检查配对密码是否与 ESP32 一致"
                return
            }
            let (nextCfg, count) = EnvCrypto.applyEnvJson(plaintext, to: self.settings.config)
            self.settings.config = nextCfg
            self.envSyncStatus = "已从 ESP32 硬件 AES-256-GCM 解密并导入 \(count) 项配置"
        }
    }

    func pushEncryptedEnvToEsp32(wifiSsid: String = "", wifiPassword: String = "") {
        guard linkStatus.connected, !linkStatus.esp32Mac.isEmpty else {
            envSyncStatus = "ESP32 未连接（请先连接后再加密推送）"
            return
        }
        let pin = settings.config.pairPin.trimmingCharacters(in: .whitespacesAndNewlines)
        let json = EnvCrypto.buildEnvJson(cfg: settings.config, wifiSsid: wifiSsid, wifiPassword: wifiPassword)
        guard let pkt = EnvCrypto.encrypt(pin: pin, macLower: linkStatus.esp32Mac, plaintext: json) else {
            envSyncStatus = "加密失败"
            return
        }
        envSyncStatus = "正在 AES-256-GCM 加密推送配置..."
        linkClient.sendEnvPush(pkt)
    }

    func pullEncryptedEnvFromEsp32() {
        guard linkStatus.connected, !linkStatus.esp32Mac.isEmpty else {
            envSyncStatus = "ESP32 未连接（请先连接后再拉取）"
            return
        }
        let pin = settings.config.pairPin.trimmingCharacters(in: .whitespacesAndNewlines)
        let challenge = "{\"op\":\"pull\",\"ts\":\(Int(Date().timeIntervalSince1970))}"
        guard let pkt = EnvCrypto.encrypt(pin: pin, macLower: linkStatus.esp32Mac, plaintext: challenge) else {
            envSyncStatus = "加密认证请求失败"
            return
        }
        envSyncStatus = "正在向 ESP32 发起加密拉取认证..."
        linkClient.sendEnvPull(pkt)
    }

    nonisolated func pocketLinkDidReceiveAudio(pcm16: Data, sampleRate: Int, durationMs: Int) {
        Task { @MainActor in
            self.activeTurnTask?.cancel()
            self.activeTurnTask = Task {
                await self.handleVoiceTurn(pcm: pcm16, sampleRate: sampleRate)
            }
        }
    }

    // MARK: - Turn Pipeline

    private func handleVoiceTurn(pcm: Data, sampleRate: Int) async {
        let cfg = settings.config
        activityStatus = "正在语音识别..."
        linkClient.sendState(face: "thinking", statusText: "识别中...")

        let stt = await aiEngine.transcribe(pcm16Mono: pcm, sampleRate: sampleRate, cfg: cfg)
        if Task.isCancelled { return }

        switch stt {
        case .failure(let err):
            let msg = err.localizedDescription
            activityStatus = msg
            linkClient.sendError(msg, speak: true)
        case .success(let transcript):
            if transcript.isEmpty {
                activityStatus = "未识别到有效语音"
                linkClient.sendState(face: "neutral", statusText: "手机已连")
                linkClient.sendTtsCancel()
                return
            }
            linkClient.sendSubtitle(transcript)
            await handleTextTurn(transcript)
        }
    }

    private func handleTextTurn(_ userText: String) async {
        let cfg = settings.config
        let historyBefore = memory.recentDialogueForLlm(maxTurns: cfg.maxHistoryTurns)
        memory.addUser(userText, maxTurns: cfg.maxHistoryTurns)

        activityStatus = "思考中..."
        linkClient.sendState(face: "thinking", statusText: "思考中...")

        narrationTask?.cancel()
        narrationTask = nil
        lastNarrationTime = .distantPast

        let llmRes = await aiEngine.chatWithTools(userText: userText, history: historyBefore, cfg: cfg) { [weak self] tool, status, statusLabel, spoken, artwork in
            guard let self else { return }
            await MainActor.run {
                if !statusLabel.isEmpty {
                    self.activityStatus = statusLabel
                    self.linkClient.sendToolStatus(tool: tool, status: status, summary: statusLabel)
                }
                if cfg.voiceNarrateTools && !spoken.isEmpty && self.linkClient.isConnected {
                    let now = Date()
                    if self.narrationTask == nil && now.timeIntervalSince(self.lastNarrationTime) >= 4.5 {
                        self.lastNarrationTime = now
                        self.narrationTask = Task { [weak self] in
                            guard let self else { return }
                            if let audio = await self.aiEngine.synthesizeFastLocalNarration(text: spoken, cfg: cfg),
                               !audio.pcm16Mono.isEmpty {
                                await self.streamAudioAndTextSynced(reply: spoken, pcm: audio.pcm16Mono, sampleRate: audio.sampleRate, keepTurn: true)
                            }
                            self.narrationTask = nil
                        }
                    }
                }
            }
            if status != "running" {
                await MainActor.run {
                    self.memory.addToolLog(toolName: tool, summary: statusLabel, maxTurns: cfg.maxHistoryTurns, imagePath: artwork?.localPngPath)
                }
                let connected = await MainActor.run { self.linkClient.isConnected }
                if let art = artwork, connected {
                    await self.linkClient.sendArtworkRgb565(art.esp32Rgb565, width: art.previewWidth, height: art.previewHeight, caption: art.title)
                }
            }
        }
        if let pendingNarration = narrationTask {
            await pendingNarration.value
        }
        if Task.isCancelled { return }

        let reply: String
        switch llmRes {
        case .failure(let err):
            let msg = err.localizedDescription
            activityStatus = msg
            memory.addAssistant("错误：\(msg)", maxTurns: cfg.maxHistoryTurns)
            linkClient.sendError(msg, speak: true)
            return
        case .success(let turn):
            reply = turn.replyText
        }

        memory.addAssistant(reply, maxTurns: cfg.maxHistoryTurns)

        guard linkClient.isConnected else {
            activityStatus = "完成（ESP32 未连接）"
            return
        }

        activityStatus = "合成语音中..."
        linkClient.sendState(face: "thinking", statusText: "合成语音...")

        guard let audio = await aiEngine.synthesizeSpeechPcm16k(text: reply, cfg: cfg),
              !audio.pcm16Mono.isEmpty else {
            linkClient.sendTtsStart(sampleRate: 16000, initialText: reply)
            linkClient.sendTtsEnd(face: "happy", statusText: "手机已连", keepTurn: false)
            activityStatus = "已发送文本回复"
            return
        }
        if Task.isCancelled {
            linkClient.sendTtsCancel()
            return
        }

        await streamAudioAndTextSynced(reply: reply, pcm: audio.pcm16Mono, sampleRate: audio.sampleRate, keepTurn: false)
        if !Task.isCancelled {
            activityStatus = "待机中"
        }
    }

    private func streamAudioAndTextSynced(reply: String, pcm: Data, sampleRate: Int, keepTurn: Bool = false) async {
        activityStatus = keepTurn ? reply : "播报中..."
        linkClient.sendTtsStart(sampleRate: sampleRate)

        let chunkBytes = 2048 // 64 ms @ 16 kHz 16-bit mono
        let totalChunks = (pcm.count + chunkBytes - 1) / chunkBytes
        let chars = Array(reply)
        var charCursor = 0

        let startTime = Date()
        let bytesPerSec = Double(sampleRate * 2)

        for idx in 0..<totalChunks {
            if Task.isCancelled {
                linkClient.sendTtsCancel()
                return
            }
            let offset = idx * chunkBytes
            let end = min(offset + chunkBytes, pcm.count)
            let isLast = (idx == totalChunks - 1)

            let progress = min(1.0, max(0.0, Double(end) / Double(pcm.count)))
            let targetChars = isLast ? chars.count : min(chars.count, Int(Double(chars.count) * progress))
            if targetChars > charCursor {
                let delta = String(chars[charCursor..<targetChars])
                charCursor = targetChars
                linkClient.sendTextDelta(delta)
            }

            await linkClient.sendTtsPcmChunk(pcm.subdata(in: offset..<end), isFinal: isLast)

            let targetElapsedSec = (Double(end) / bytesPerSec) - 0.50
            let actualElapsedSec = Date().timeIntervalSince(startTime)
            if targetElapsedSec > actualElapsedSec {
                let sleepNs = UInt64((targetElapsedSec - actualElapsedSec) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }

        if charCursor < chars.count {
            linkClient.sendTextDelta(String(chars[charCursor..<chars.count]))
        }
        if keepTurn {
            let totalAudioSec = Double(pcm.count) / bytesPerSec
            let remainSec = max(0.0, min(1.2, totalAudioSec - Date().timeIntervalSince(startTime)))
            if remainSec > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainSec * 1_000_000_000))
            }
            linkClient.sendTtsEnd(face: "thinking", statusText: "执行中...", keepTurn: true)
        } else {
            linkClient.sendTtsEnd(face: "happy", statusText: "手机已连", keepTurn: false)
        }
    }
}
