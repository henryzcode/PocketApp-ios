import CryptoKit
import Foundation
import Security

struct EncryptedEnvPacket {
    let saltB64: String
    let ivB64: String
    let dataB64: String
}

enum EnvCrypto {
    private static let aad = Data("pocketlink-env-v1".utf8)

    static func deriveAes256Key(pin: String, macLower: String, salt: Data) -> SymmetricKey {
        var initData = Data("PocketLink-ENV-v1:\(pin):\(macLower.lowercased()):".utf8)
        initData.append(salt)
        var digest = Data(SHA256.hash(data: initData))

        for _ in 0..<63 {
            var round = Data(capacity: 48)
            round.append(digest)
            round.append(salt)
            digest = Data(SHA256.hash(data: round))
        }
        return SymmetricKey(data: digest)
    }

    static func encrypt(pin: String, macLower: String, plaintext: String) -> EncryptedEnvPacket? {
        guard let salt = randomBytes(count: 16),
              let iv = randomBytes(count: 12),
              let nonce = try? AES.GCM.Nonce(data: iv) else { return nil }
        let key = deriveAes256Key(pin: pin, macLower: macLower, salt: salt)
        guard let sealed = try? AES.GCM.seal(Data(plaintext.utf8), using: key, nonce: nonce, authenticating: aad) else {
            return nil
        }
        var combined = Data()
        combined.append(sealed.ciphertext)
        combined.append(sealed.tag)
        return EncryptedEnvPacket(
            saltB64: salt.base64EncodedString(),
            ivB64: iv.base64EncodedString(),
            dataB64: combined.base64EncodedString()
        )
    }

    static func decrypt(pin: String, macLower: String, saltB64: String, ivB64: String, dataB64: String) -> String? {
        guard let salt = Data(base64Encoded: saltB64), salt.count == 16,
              let iv = Data(base64Encoded: ivB64), iv.count == 12,
              let combined = Data(base64Encoded: dataB64), combined.count >= 16,
              let nonce = try? AES.GCM.Nonce(data: iv) else { return nil }

        let ctLen = combined.count - 16
        let ct = combined.subdata(in: 0..<ctLen)
        let tag = combined.subdata(in: ctLen..<combined.count)
        let key = deriveAes256Key(pin: pin, macLower: macLower, salt: salt)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag),
              let pt = try? AES.GCM.open(box, using: key, authenticating: aad) else {
            return nil
        }
        return String(data: pt, encoding: .utf8)
    }

    static func buildEnvJson(cfg: AppConfig, wifiSsid: String = "", wifiPassword: String = "") -> String {
        var dict: [String: String] = [:]
        func put(_ k: String, _ v: String) {
            let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { dict[k] = s }
        }

        put("WIFI_SSID", wifiSsid)
        put("WIFI_PASSWORD", wifiPassword)

        put("VOLC_LLM_API_URL", cfg.volcLlmUrl)
        put("VOLC_LLM_API_KEY", cfg.volcLlmApiKey)
        put("VOLC_LLM_MODEL", cfg.volcLlmModel)
        put("VOLC_APP_ID", cfg.volcAppId)
        put("VOLC_ACCESS_TOKEN", cfg.volcAccessToken)
        put("VOLC_STT_API_URL", cfg.volcSttUrl)
        put("VOLC_STT_RESOURCE_ID", cfg.volcSttResourceId)
        put("VOLC_TTS_API_URL", cfg.volcTtsUrl)
        put("VOLC_TTS_RESOURCE_ID", cfg.volcTtsResourceId)
        put("VOLC_TTS_VOICE", cfg.volcTtsVoice)
        put("VOLC_TTS_CLUSTER", cfg.volcTtsCluster)

        if cfg.hasGemini {
            put("LLM_API_URL", "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")
            put("LLM_API_KEY", cfg.geminiApiKey)
            put("LLM_MODEL", cfg.geminiModel)
            put("TTS_API_KEY", cfg.geminiApiKey)
            put("TTS_MODEL", cfg.geminiTtsModel)
            put("TTS_VOICE", cfg.geminiTtsVoice)
        } else if cfg.hasOpenAi {
            let base = cfg.openaiBaseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            put("LLM_API_URL", "\(base)/chat/completions")
            put("LLM_API_KEY", cfg.openaiApiKey)
            put("LLM_MODEL", cfg.openaiModel)
        }

        if cfg.hasGroq {
            put("STT_API_URL", cfg.groqSttUrl)
            put("STT_API_KEY", cfg.groqApiKey)
            put("STT_MODEL", cfg.groqSttModel)
        } else if cfg.hasOpenAi {
            let base = cfg.openaiBaseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            put("STT_API_URL", "\(base)/audio/transcriptions")
            put("STT_API_KEY", cfg.openaiApiKey)
            put("STT_MODEL", "whisper-1")
        }

        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    static func applyEnvJson(_ jsonStr: String, to current: AppConfig) -> (AppConfig, Int) {
        guard let data = jsonStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (current, 0)
        }
        var c = current
        var count = 0
        func read(_ k: String) -> String? {
            guard let v = obj[k] as? String else { return nil }
            let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }

        if let v = read("VOLC_LLM_API_URL") { c.volcLlmUrl = v; count += 1 }
        if let v = read("VOLC_LLM_API_KEY") { c.volcLlmApiKey = v; count += 1 }
        if let v = read("VOLC_LLM_MODEL") { c.volcLlmModel = v; count += 1 }
        if let v = read("VOLC_APP_ID") { c.volcAppId = v; count += 1 }
        if let v = read("VOLC_ACCESS_TOKEN") { c.volcAccessToken = v; count += 1 }
        if let v = read("VOLC_STT_API_URL") { c.volcSttUrl = v; count += 1 }
        if let v = read("VOLC_STT_RESOURCE_ID") { c.volcSttResourceId = v; count += 1 }
        if let v = read("VOLC_TTS_API_URL") { c.volcTtsUrl = v; count += 1 }
        if let v = read("VOLC_TTS_RESOURCE_ID") { c.volcTtsResourceId = v; count += 1 }
        if let v = read("VOLC_TTS_VOICE") { c.volcTtsVoice = v; count += 1 }
        if let v = read("VOLC_TTS_CLUSTER") { c.volcTtsCluster = v; count += 1 }

        let llmUrl = read("LLM_API_URL") ?? ""
        if let llmKey = read("LLM_API_KEY") {
            let llmModel = read("LLM_MODEL")
            if llmUrl.contains("generativelanguage.googleapis.com") {
                c.geminiApiKey = llmKey
                if let m = llmModel { c.geminiModel = m }
            } else {
                let base = llmUrl.replacingOccurrences(of: "/chat/completions", with: "")
                if !base.isEmpty { c.openaiBaseUrl = base }
                c.openaiApiKey = llmKey
                if let m = llmModel { c.openaiModel = m }
            }
            count += 1
        }

        let sttUrl = read("STT_API_URL") ?? ""
        if let sttKey = read("STT_API_KEY") {
            let sttModel = read("STT_MODEL")
            if sttUrl.contains("groq.com") || sttUrl.isEmpty {
                c.groqApiKey = sttKey
                if !sttUrl.isEmpty { c.groqSttUrl = sttUrl }
                if let m = sttModel { c.groqSttModel = m }
            } else if c.openaiApiKey.isEmpty {
                c.openaiApiKey = sttKey
            }
            count += 1
        }

        return (c, count)
    }

    private static func randomBytes(count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return status == errSecSuccess ? Data(bytes) : nil
    }
}
