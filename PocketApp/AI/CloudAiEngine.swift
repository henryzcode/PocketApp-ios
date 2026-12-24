import Foundation

struct LlmTurnResult {
    let replyText: String
    let toolsUsed: [String]
}

private struct LlmEndpoint {
    let provider: String
    let url: String
    let apiKey: String
    let model: String
    var key: String { "\(provider):\(model)" }
    var isGemini: Bool { provider == "gemini" }
}

final class CloudAiEngine {
    private let toolExecutor: PhoneToolExecutor
    private let systemTts = SystemTtsSynthesizer()
    private let session: URLSession
    private let stateLock = NSLock()
    private var endpointCooldownUntil: [String: Date] = [:]
    private var lastLlmCallAt: Date = .distantPast

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    init(toolExecutor: PhoneToolExecutor) {
        self.toolExecutor = toolExecutor
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - 1. Speech-to-Text (STT)

    func transcribe(pcm16Mono: Data, sampleRate: Int, cfg: AppConfig) async -> Result<String, Error> {
        let wav = AudioHelper.wrapPcmAsWav(pcm16Mono, sampleRate: sampleRate)
        let useVolc: Bool = {
            switch cfg.sttProvider {
            case "volcengine": return true
            case "groq", "openai": return false
            default: return cfg.hasVolcSpeech
            }
        }()

        if useVolc && cfg.hasVolcSpeech {
            var res = await transcribeVolcengine(wav: wav, cfg: cfg)
            if case .success = res { return res }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            res = await transcribeVolcengine(wav: wav, cfg: cfg)
            if case .success = res { return res }
            if cfg.hasGroq || cfg.hasOpenAi {
                let alt = await transcribeWhisper(wav: wav, cfg: cfg)
                if case .success = alt { return alt }
            }
            return res
        }

        if cfg.hasGroq || cfg.hasOpenAi {
            var res = await transcribeWhisper(wav: wav, cfg: cfg)
            if case .success = res { return res }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            res = await transcribeWhisper(wav: wav, cfg: cfg)
            if case .success = res { return res }
            if cfg.hasVolcSpeech {
                let alt = await transcribeVolcengine(wav: wav, cfg: cfg)
                if case .success = alt { return alt }
            }
            return res
        }

        return .failure(NSError(domain: "PocketApp", code: -1, userInfo: [
            NSLocalizedDescriptionKey: "请先在设置页配置火山引擎、Groq 或 OpenAI 语音识别密钥"
        ]))
    }

    private func transcribeVolcengine(wav: Data, cfg: AppConfig) async -> Result<String, Error> {
        guard let url = URL(string: cfg.volcSttUrl) else {
            return .failure(NSError(domain: "PocketApp", code: -2, userInfo: [NSLocalizedDescriptionKey: "火山 STT URL 无效"]))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(cfg.volcAppId, forHTTPHeaderField: "X-Api-App-Key")
        req.setValue(cfg.volcAccessToken, forHTTPHeaderField: "X-Api-Access-Key")
        req.setValue(cfg.volcSttResourceId, forHTTPHeaderField: "X-Api-Resource-Id")
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        req.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")

        let payload: [String: Any] = [
            "user": ["uid": "pocketapp_ios"],
            "audio": ["data": wav.base64EncodedString()],
            "request": [
                "model_name": "bigmodel",
                "enable_itn": true,
                "enable_punc": true
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            let apiCode = http?.value(forHTTPHeaderField: "X-Api-Status-Code")
            guard let status = http?.statusCode, (200..<300).contains(status),
                  (apiCode == nil || apiCode == "20000000") else {
                return .failure(NSError(domain: "PocketApp", code: http?.statusCode ?? -1, userInfo: [
                    NSLocalizedDescriptionKey: "火山 STT 失败 (\(http?.statusCode ?? -1)/\(apiCode ?? ""))"
                ]))
            }
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let resultObj = obj?["result"] as? [String: Any]
            let text = (resultObj?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(text)
        } catch {
            return .failure(error)
        }
    }

    private func transcribeWhisper(wav: Data, cfg: AppConfig) async -> Result<String, Error> {
        let useGroq = cfg.sttProvider == "groq" || (cfg.sttProvider == "auto" && cfg.hasGroq)
        let urlStr = useGroq ? cfg.groqSttUrl : "\(cfg.openaiBaseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/audio/transcriptions"
        let apiKey = useGroq ? cfg.groqApiKey : cfg.openaiApiKey
        let model = useGroq ? cfg.groqSttModel : "whisper-1"

        guard let url = URL(string: urlStr) else {
            return .failure(NSError(domain: "PocketApp", code: -2, userInfo: [NSLocalizedDescriptionKey: "STT URL 无效"]))
        }
        let boundary = "PocketAppBoundary-\(UUID().uuidString)"
        var body = Data()
        func addField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        addField("model", model)
        addField("language", "zh")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else {
                return .failure(NSError(domain: "PocketApp", code: code, userInfo: [
                    NSLocalizedDescriptionKey: "STT 失败 HTTP \(code)"
                ]))
            }
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let text = (obj?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(text)
        } catch {
            return .failure(error)
        }
    }

    // MARK: - 2. LLM + Native Tool-Calling Loop

    func chatWithTools(
        userText: String,
        history: [ChatEntry],
        cfg: AppConfig,
        onToolEvent: @escaping (String, String, String, String, RenderedArtwork?) async -> Void
    ) async -> Result<LlmTurnResult, Error> {
        if resolveLlmCandidates(cfg).isEmpty {
            return .failure(NSError(domain: "PocketApp", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "请先在设置页配置火山方舟 / Gemini / OpenAI 密钥"
            ]))
        }

        toolExecutor.cloudImageGenerator = { [weak self] prompt, title in
            await self?.generateCloudImage(prompt: prompt, title: title, cfg: cfg)
        }

        let initBuilt = buildInitialMessages(
            baseSystemPrompt: cfg.systemPrompt,
            history: history,
            userText: userText
        )
        var messages = initBuilt.0
        var currentUserIdx = initBuilt.1
        let olderSummary = initBuilt.2
        var collapsedSteps: [String] = []

        let tools = toolExecutor.toolDefinitions()
        var toolsUsed: [String] = []

        for round in 0..<20 {
            compactMessagesForRound(
                messages: &messages,
                currentUserIdx: &currentUserIdx,
                baseSystemPrompt: cfg.systemPrompt,
                olderHistorySummary: olderSummary,
                collapsedSteps: &collapsedSteps,
                round: round
            )
            let candidates = resolveLlmCandidates(cfg)
            if round > 0 {
                let paceSec: TimeInterval = (candidates.first?.isGemini == true) ? 0.95 : 0.45
                let elapsed = withStateLock { Date().timeIntervalSince(lastLlmCallAt) }
                if elapsed >= 0 && elapsed < paceSec {
                    try? await Task.sleep(nanoseconds: UInt64((paceSec - elapsed) * 1_000_000_000))
                }
            }

            let respRes = await callLlmWithFailover(
                messages: messages,
                tools: tools,
                candidates: candidates,
                onStatus: { note in
                    await onToolEvent("llm_retry", "running", note, "", nil)
                }
            )

            switch respRes {
            case .failure(let err):
                return .failure(err)
            case .success(let root):
                guard let choices = root["choices"] as? [[String: Any]],
                      let msg = choices.first?["message"] as? [String: Any] else {
                    return .failure(NSError(domain: "PocketApp", code: -3, userInfo: [NSLocalizedDescriptionKey: "LLM 响应解析失败"]))
                }

                if let toolCalls = msg["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
                    messages.append(msg)
                    for (idx, tc) in toolCalls.enumerated() {
                        let callId = (tc["id"] as? String) ?? "call_\(idx)"
                        let fn = tc["function"] as? [String: Any]
                        let fnName = (fn?["name"] as? String) ?? ""
                        let fnArgs = (fn?["arguments"] as? String) ?? "{}"

                        let label = toolExecutor.statusBarLabel(name: fnName, argsJson: fnArgs)
                        let spoken = toolExecutor.extractSpokenNarration(name: fnName, argsJson: fnArgs)
                        let isSlowArt = (fnName == "draw_image" || fnName == "draw_canvas")
                        await onToolEvent(fnName, "running", label, isSlowArt ? spoken : "", nil)
                        let res = await toolExecutor.execute(name: fnName, argsJson: fnArgs)
                        toolsUsed.append("\(fnName): \(res.summary)")
                        await onToolEvent(
                            fnName,
                            res.ok ? "done" : "error",
                            res.summary,
                            (!isSlowArt && res.ok) ? spoken : "",
                            res.artwork
                        )

                        messages.append([
                            "role": "tool",
                            "tool_call_id": callId,
                            "name": fnName,
                            "content": res.payloadJson
                        ])
                    }
                    continue
                }

                let reply = (msg["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !reply.isEmpty {
                    return .success(LlmTurnResult(replyText: reply, toolsUsed: toolsUsed))
                }
            }
        }
        return .success(LlmTurnResult(replyText: "操作已完成。", toolsUsed: toolsUsed))
    }

    private func callLlmWithFailover(
        messages: [[String: Any]],
        tools: [[String: Any]],
        candidates: [LlmEndpoint],
        onStatus: (String) async -> Void
    ) async -> Result<[String: Any], Error> {
        var lastErr = "无可用大模型通道"
        let multi = candidates.count > 1

        for (idx, ep) in candidates.enumerated() {
            guard let url = URL(string: ep.url) else { continue }
            let attempts = multi ? 2 : 3
            let safeMsgs = sanitizeMessages(messages, isGemini: ep.isGemini)

            for attempt in 0..<attempts {
                withStateLock { lastLlmCallAt = Date() }

                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("Bearer \(ep.apiKey)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let payload: [String: Any] = [
                    "model": ep.model,
                    "messages": safeMsgs,
                    "tools": tools,
                    "tool_choice": "auto",
                    "temperature": 0.7
                ]
                req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

                do {
                    let (data, resp) = try await session.data(for: req)
                    let httpResp = resp as? HTTPURLResponse
                    let code = httpResp?.statusCode ?? -1
                    if (200..<300).contains(code) {
                        withStateLock { _ = endpointCooldownUntil.removeValue(forKey: ep.key) }
                        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            return .success(root)
                        }
                        lastErr = "LLM 响应解析失败"
                        break
                    }

                    let bodyPreview = String(data: data, encoding: .utf8)?.prefix(120) ?? ""
                    lastErr = "LLM HTTP \(code) (\(ep.model)): \(bodyPreview)"
                    let isRateLimit = (code == 429)
                    let isServerBusy = (code == 500 || code == 502 || code == 503 || code == 504)

                    if isRateLimit || isServerBusy {
                        if attempt + 1 < attempts {
                            let retryHeader = httpResp?.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                            let waitSec: Double = {
                                if let r = retryHeader { return min(7.0, max(1.2, r)) }
                                return isRateLimit ? Double(attempt + 1) * 1.8 : Double(attempt + 1) * 1.2
                            }()
                            await onStatus(isRateLimit ? "触发限流(429)，等待重试..." : "模型繁忙(\(code))，自动重试...")
                            try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                            continue
                        }
                        withStateLock {
                            endpointCooldownUntil[ep.key] = Date().addingTimeInterval(isRateLimit ? 45 : 20)
                        }
                        if idx + 1 < candidates.count {
                            await onStatus("主模型繁忙(\(code))，自动切换备用模型...")
                        }
                        break
                    }

                    if idx + 1 < candidates.count {
                        withStateLock {
                            endpointCooldownUntil[ep.key] = Date().addingTimeInterval(300)
                        }
                        break
                    }
                    return .failure(NSError(domain: "PocketApp", code: code, userInfo: [NSLocalizedDescriptionKey: lastErr]))
                } catch {
                    lastErr = error.localizedDescription
                    if attempt + 1 < attempts {
                        await onStatus("网络波动，自动重试...")
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                    } else if idx + 1 < candidates.count {
                        await onStatus("切换备用通道继续...")
                    }
                }
            }
        }
        return .failure(NSError(domain: "PocketApp", code: -1, userInfo: [NSLocalizedDescriptionKey: lastErr]))
    }

    private func buildInitialMessages(
        baseSystemPrompt: String,
        history: [ChatEntry],
        userText: String
    ) -> ([[String: Any]], Int, String) {
        let recent = Array(history.suffix(4))
        let olderCount = max(0, history.count - recent.count)
        let older = Array(history.prefix(olderCount).suffix(12))
        let olderSummary: String = older.isEmpty ? "" : String(
            older.map { h in
                let tag = h.role == "user" ? "U" : "A"
                let snippet = h.content.replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(65)
                return "\(tag):\(snippet)"
            }.joined(separator: " / ").prefix(650)
        )

        var list: [[String: Any]] = []
        let sysContent = olderSummary.isEmpty ? baseSystemPrompt : "\(baseSystemPrompt)\n[较早对话摘要] \(olderSummary)"
        list.append(["role": "system", "content": sysContent])
        for h in recent {
            let trimmed = h.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = trimmed.count > 420 ? String(trimmed.prefix(410)) + "…" : trimmed
            list.append(["role": h.role, "content": clean])
        }
        let userIdx = list.count
        list.append(["role": "user", "content": userText])
        return (list, userIdx, olderSummary)
    }

    private func compactMessagesForRound(
        messages: inout [[String: Any]],
        currentUserIdx: inout Int,
        baseSystemPrompt: String,
        olderHistorySummary: String,
        collapsedSteps: inout [String],
        round: Int
    ) {
        // 1. Shed older pre-turn chat history once inside multi-step tool loop
        if round >= 2 && currentUserIdx > 1 {
            let canKeepPair = currentUserIdx >= 3 &&
                (messages[currentUserIdx - 2]["role"] as? String) == "user" &&
                (messages[currentUserIdx - 1]["role"] as? String) == "assistant"
            let dropEnd = canKeepPair ? (currentUserIdx - 2) : currentUserIdx
            if dropEnd > 1 {
                messages.removeSubrange(1..<dropEnd)
                currentUserIdx -= (dropEnd - 1)
            }
            for k in 1..<currentUserIdx {
                if let c = messages[k]["content"] as? String, c.count > 160 {
                    messages[k]["content"] = String(c.prefix(150)) + "…"
                }
            }
        }

        // 2. Compress older tool outputs beyond the latest 2 tool rounds
        let assistantToolIndices = messages.indices.filter { i in
            (messages[i]["role"] as? String) == "assistant" &&
                ((messages[i]["tool_calls"] as? [[String: Any]])?.isEmpty == false)
        }
        let recentBoundary = assistantToolIndices.count >= 2 ? assistantToolIndices[assistantToolIndices.count - 2] : -1
        if recentBoundary > 0 {
            for i in 0..<recentBoundary {
                guard (messages[i]["role"] as? String) == "tool",
                      let c = messages[i]["content"] as? String, c.count > 120 else { continue }
                messages[i]["content"] = String(c.replacingOccurrences(of: "\n", with: " ").prefix(90)) + "…(已压缩)"
            }
        }

        // 3. Hard char budget (~11.5K chars) via atomic round eviction
        func totalChars() -> Int {
            messages.reduce(0) { acc, m in
                let data = try? JSONSerialization.data(withJSONObject: m)
                return acc + (data?.count ?? 64)
            }
        }

        var guardCount = 0
        while totalChars() > 11_500 && guardCount < 12 {
            guardCount += 1
            if currentUserIdx > 1 {
                messages.removeSubrange(1..<currentUserIdx)
                currentUserIdx = 1
                continue
            }
            var groups: [ClosedRange<Int>] = []
            var p = currentUserIdx + 1
            while p < messages.count {
                if (messages[p]["role"] as? String) == "assistant" &&
                    ((messages[p]["tool_calls"] as? [[String: Any]])?.isEmpty == false) {
                    var end = p
                    while end + 1 < messages.count && (messages[end + 1]["role"] as? String) == "tool" {
                        end += 1
                    }
                    groups.append(p...end)
                    p = end + 1
                } else {
                    p += 1
                }
            }
            guard groups.count >= 3, let oldest = groups.first else { break }
            if let tcs = messages[oldest.lowerBound]["tool_calls"] as? [[String: Any]] {
                let names = tcs.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                if !names.isEmpty { collapsedSteps.append(names.joined(separator: "+")) }
            }
            messages.removeSubrange(oldest)
        }

        var sysText = baseSystemPrompt
        if round < 2 && !olderHistorySummary.isEmpty {
            sysText += "\n[较早对话摘要] \(olderHistorySummary)"
        }
        if !collapsedSteps.isEmpty {
            sysText += "\n[较早已完成步骤] \(collapsedSteps.suffix(12).joined(separator: " -> "))"
        }
        if !messages.isEmpty {
            messages[0]["content"] = sysText
        }
    }

    private func sanitizeMessages(_ messages: [[String: Any]], isGemini: Bool) -> [[String: Any]] {
        if isGemini { return messages }
        return messages.map { m in
            guard (m["role"] as? String) == "assistant" else { return m }
            var clean: [String: Any] = ["role": "assistant", "content": m["content"] ?? ""]
            if let tc = m["tool_calls"] { clean["tool_calls"] = tc }
            return clean
        }
    }

    // MARK: - 2.5 Cloud AI Image Generation (画画)

    func generateCloudImage(prompt: String, title: String, cfg: AppConfig) async -> RenderedArtwork? {
        if !cfg.volcLlmApiKey.isEmpty && !cfg.volcImageModel.isEmpty {
            if let art = await generateOpenAiStyleImage(
                urlStr: "https://ark.cn-beijing.volces.com/api/v3/images/generations",
                apiKey: cfg.volcLlmApiKey,
                model: cfg.volcImageModel,
                prompt: prompt,
                title: title
            ) { return art }
        }
        if cfg.hasGemini {
            if let art = await generateGeminiImage(prompt: prompt, title: title, cfg: cfg) { return art }
        }
        if cfg.hasOpenAi && !cfg.openaiImageModel.isEmpty {
            let base = cfg.openaiBaseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let art = await generateOpenAiStyleImage(
                urlStr: "\(base)/images/generations",
                apiKey: cfg.openaiApiKey,
                model: cfg.openaiImageModel,
                prompt: prompt,
                title: title
            ) { return art }
        }
        return nil
    }

    private func generateOpenAiStyleImage(urlStr: String, apiKey: String, model: String, prompt: String, title: String) async -> RenderedArtwork? {
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "size": "1024x1024",
            "response_format": "b64_json"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["data"] as? [[String: Any]],
              let first = arr.first else { return nil }

        if let b64 = first["b64_json"] as? String, let raw = Data(base64Encoded: b64) {
            return CanvasPainter.decodeImageDataAndSave(raw, title: title)
        }
        if let imgUrlStr = first["url"] as? String, let imgUrl = URL(string: imgUrlStr),
           let (imgData, imgResp) = try? await session.data(from: imgUrl),
           let imgCode = (imgResp as? HTTPURLResponse)?.statusCode, (200..<300).contains(imgCode) {
            return CanvasPainter.decodeImageDataAndSave(imgData, title: title)
        }
        return nil
    }

    private func generateGeminiImage(prompt: String, title: String, cfg: AppConfig) async -> RenderedArtwork? {
        let urlStr = "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash-preview-image-generation:generateContent?key=\(cfg.geminiApiKey)"
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": ["responseModalities": ["TEXT", "IMAGE"]]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return nil }
        for part in parts {
            if let inline = part["inlineData"] as? [String: Any],
               let b64 = inline["data"] as? String,
               let raw = Data(base64Encoded: b64) {
                return CanvasPainter.decodeImageDataAndSave(raw, title: title)
            }
        }
        return nil
    }

    func synthesizeFastLocalNarration(text: String, cfg: AppConfig) async -> PcmAudio? {
        if let local = await systemTts.synthesizePcm16k(text: text, speechSpeed: min(1.9, max(0.6, cfg.speechSpeed * 1.05))) {
            return local
        }
        return await synthesizeSpeechPcm16k(text: text, cfg: cfg)
    }

    private func resolveLlmCandidates(_ cfg: AppConfig) -> [LlmEndpoint] {
        var raw: [LlmEndpoint] = []
        let geminiUrl = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"

        func addVolc() {
            if cfg.hasVolcLlm {
                raw.append(LlmEndpoint(provider: "volcengine", url: cfg.volcLlmUrl, apiKey: cfg.volcLlmApiKey, model: cfg.volcLlmModel))
            }
        }
        func addGeminiPrimary() {
            if cfg.hasGemini {
                raw.append(LlmEndpoint(provider: "gemini", url: geminiUrl, apiKey: cfg.geminiApiKey, model: cfg.geminiModel))
            }
        }
        func addGeminiFallbacks() {
            if cfg.hasGemini {
                for fb in ["gemini-2.5-flash-lite", "gemini-2.0-flash"] where cfg.geminiModel.lowercased() != fb {
                    raw.append(LlmEndpoint(provider: "gemini", url: geminiUrl, apiKey: cfg.geminiApiKey, model: fb))
                }
            }
        }
        func addOpenAi() {
            if cfg.hasOpenAi {
                let base = cfg.openaiBaseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                raw.append(LlmEndpoint(provider: "openai", url: "\(base)/chat/completions", apiKey: cfg.openaiApiKey, model: cfg.openaiModel))
            }
        }

        switch cfg.llmProvider {
        case "gemini":
            addGeminiPrimary(); addGeminiFallbacks(); addVolc(); addOpenAi()
        case "openai":
            addOpenAi(); addVolc(); addGeminiPrimary(); addGeminiFallbacks()
        default:
            addVolc(); addGeminiPrimary(); addOpenAi(); addGeminiFallbacks()
        }

        var seen = Set<String>()
        let dedup = raw.filter { seen.insert($0.key).inserted }
        let now = Date()
        let snap = withStateLock { endpointCooldownUntil }
        let ready = dedup.filter { (snap[$0.key] ?? .distantPast) <= now }
        let cooling = dedup
            .filter { (snap[$0.key] ?? .distantPast) > now }
            .sorted { (snap[$0.key] ?? .distantPast) < (snap[$1.key] ?? .distantPast) }
        return ready + cooling
    }

    // MARK: - 3. Text-to-Speech (TTS -> 16 kHz PCM)

    func synthesizeSpeechPcm16k(text: String, cfg: AppConfig) async -> PcmAudio? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let p = cfg.ttsProvider

        if (p == "volcengine" || p == "auto") && cfg.hasVolcSpeech {
            if let audio = await synthesizeVolcenginePcm(text: text, cfg: cfg) { return audio }
        }
        if (p == "gemini" || p == "auto") && cfg.hasGemini {
            if let audio = await synthesizeGeminiPcm(text: text, cfg: cfg) { return audio }
        }
        if (p == "openai" || p == "auto") && cfg.hasOpenAi {
            if let audio = await synthesizeOpenAiPcm(text: text, cfg: cfg) { return audio }
        }
        return await systemTts.synthesizePcm16k(text: text, speechSpeed: cfg.speechSpeed)
    }

    private func synthesizeVolcenginePcm(text: String, cfg: AppConfig) async -> PcmAudio? {
        guard let url = URL(string: cfg.volcTtsUrl) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        if cfg.volcTtsUrl.contains("/v3/") {
            let rate = min(100, max(-50, Int((cfg.speechSpeed - 1.0) * 100.0)))
            req.setValue(cfg.volcAppId, forHTTPHeaderField: "X-Api-App-Id")
            req.setValue(cfg.volcAccessToken, forHTTPHeaderField: "X-Api-Access-Key")
            req.setValue(cfg.volcTtsResourceId, forHTTPHeaderField: "X-Api-Resource-Id")
            let body: [String: Any] = [
                "user": ["uid": "pocketapp_ios"],
                "req_params": [
                    "text": text,
                    "speaker": cfg.volcTtsVoice,
                    "audio_params": [
                        "format": "pcm",
                        "sample_rate": 16000,
                        "speech_rate": rate
                    ]
                ]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (data, resp) = try? await session.data(for: req),
                  let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
                  let rawStr = String(data: data, encoding: .utf8) else { return nil }

            var pcm = Data()
            for line in rawStr.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.hasPrefix("{"),
                   let d = s.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let b64 = obj["data"] as? String,
                   let chunk = Data(base64Encoded: b64) {
                    pcm.append(chunk)
                }
            }
            return pcm.isEmpty ? nil : PcmAudio(pcm16Mono: pcm, sampleRate: 16000)
        } else {
            req.setValue("Bearer;\(cfg.volcAccessToken)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "app": ["appid": cfg.volcAppId, "token": cfg.volcAccessToken, "cluster": cfg.volcTtsCluster],
                "user": ["uid": "pocketapp_ios"],
                "audio": [
                    "voice_type": cfg.volcTtsVoice,
                    "encoding": "pcm",
                    "rate": 16000,
                    "speed_ratio": min(2.0, max(0.5, cfg.speechSpeed))
                ],
                "request": ["reqid": UUID().uuidString, "text": text, "operation": "query"]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            guard let (data, resp) = try? await session.data(for: req),
                  let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let b64 = obj["data"] as? String,
                  let pcm = Data(base64Encoded: b64), !pcm.isEmpty else { return nil }
            return PcmAudio(pcm16Mono: pcm, sampleRate: 16000)
        }
    }

    private func synthesizeGeminiPcm(text: String, cfg: AppConfig) async -> PcmAudio? {
        let urlStr = "https://generativelanguage.googleapis.com/v1beta/models/\(cfg.geminiTtsModel):generateContent?key=\(cfg.geminiApiKey)"
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "contents": [["parts": [["text": text]]]],
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": ["prebuiltVoiceConfig": ["voiceName": cfg.geminiTtsVoice]]
                ]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let inline = parts.first?["inlineData"] as? [String: Any],
              let b64 = inline["data"] as? String,
              let pcm24 = Data(base64Encoded: b64), !pcm24.isEmpty else { return nil }
        return PcmAudio(pcm16Mono: AudioHelper.resamplePcm16Mono(pcm24, srcRate: 24000, dstRate: 16000), sampleRate: 16000)
    }

    private func synthesizeOpenAiPcm(text: String, cfg: AppConfig) async -> PcmAudio? {
        let base = cfg.openaiBaseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/audio/speech") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(cfg.openaiApiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": cfg.openaiTtsModel,
            "voice": cfg.openaiTtsVoice,
            "input": text,
            "response_format": "pcm",
            "speed": min(2.0, max(0.5, cfg.speechSpeed))
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req),
              let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code),
              !data.isEmpty else { return nil }
        return PcmAudio(pcm16Mono: AudioHelper.resamplePcm16Mono(data, srcRate: 24000, dstRate: 16000), sampleRate: 16000)
    }
}
