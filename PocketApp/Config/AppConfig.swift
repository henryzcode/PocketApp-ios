import Foundation
import Combine

struct AppConfig: Codable, Equatable {
    // Providers: "auto", "volcengine", "gemini", "openai", "groq", "system"
    var llmProvider: String = "auto"
    var sttProvider: String = "auto"
    var ttsProvider: String = "auto"

    // Volcengine (火山方舟 LLM + 豆包语音 Flash STT / TTS V3 & V1)
    var volcLlmUrl: String = "https://ark.cn-beijing.volces.com/api/v3/chat/completions"
    var volcLlmApiKey: String = ""
    var volcLlmModel: String = ""
    var volcAppId: String = ""
    var volcAccessToken: String = ""
    var volcSttUrl: String = "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash"
    var volcSttResourceId: String = "volc.bigasr.auc_turbo"
    var volcTtsUrl: String = "https://openspeech.bytedance.com/api/v3/tts/unidirectional"
    var volcTtsResourceId: String = "seed-tts-2.0"
    var volcTtsVoice: String = "zh_female_vv_uranus_bigtts"
    var volcTtsCluster: String = "volcano_tts"

    // Google Gemini
    var geminiApiKey: String = ""
    var geminiModel: String = "gemini-2.5-flash"
    var geminiTtsModel: String = "gemini-2.5-flash-preview-tts"
    var geminiTtsVoice: String = "Kore"

    // Groq / OpenAI-compatible
    var groqApiKey: String = ""
    var groqSttUrl: String = "https://api.groq.com/openai/v1/audio/transcriptions"
    var groqSttModel: String = "whisper-large-v3-turbo"
    var openaiBaseUrl: String = "https://api.openai.com/v1"
    var openaiApiKey: String = ""
    var openaiModel: String = "gpt-4o-mini"
    var openaiTtsModel: String = "tts-1"
    var openaiTtsVoice: String = "alloy"

    // Assistant & Audio
    var systemPrompt: String =
        "你是小智，用户的随身AI iPhone 助手。你可以调用工具运行快捷指令、打开应用、发起导航、创建日历日程和提醒事项、读写剪贴板、拨打电话或发短信。请用简洁自然的中文回答，尽量不超过60字，不使用Markdown或表情符号。"
    var maxHistoryTurns: Int = 12
    var speechSpeed: Double = 1.0

    // PocketLink ESP32 connection
    var manualEsp32Ip: String = ""
    var wsPort: Int = 8765
    var beaconPort: Int = 8766
    var pairPin: String = "884812"

    var hasVolcLlm: Bool { !volcLlmApiKey.isEmpty && !volcLlmModel.isEmpty }
    var hasVolcSpeech: Bool { !volcAppId.isEmpty && !volcAccessToken.isEmpty }
    var hasGemini: Bool { !geminiApiKey.isEmpty }
    var hasGroq: Bool { !groqApiKey.isEmpty }
    var hasOpenAi: Bool { !openaiApiKey.isEmpty && !openaiBaseUrl.isEmpty }
}

final class SettingsStore: ObservableObject {
    private let key = "pocketapp_ios_config_v1"

    @Published var config: AppConfig {
        didSet { save(config) }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = AppConfig()
        }
    }

    private func save(_ cfg: AppConfig) {
        if let data = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
