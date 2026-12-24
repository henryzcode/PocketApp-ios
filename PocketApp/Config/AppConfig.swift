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

    // Image Generation (画画)
    var volcImageModel: String = "doubao-seedream-3-0-t2i-250415"
    var openaiImageModel: String = "dall-e-3"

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
    var systemPrompt: String = AppConfig.defaultSystemPrompt
    var maxHistoryTurns: Int = 12
    var speechSpeed: Double = 1.0
    var voiceNarrateTools: Bool = true

    // PocketLink ESP32 connection
    var manualEsp32Ip: String = ""
    var wsPort: Int = 8765
    var beaconPort: Int = 8766
    var pairPin: String = ""

    static let defaultSystemPrompt: String =
        "你是小智，机智干练、有温度的随身AI伙伴。\n" +
        "【极简无废话原则】\n" +
        "1. 说话越少越好，直奔重点，拒绝寒暄和客套废话（不说“好的没问题”“请问还有什么可以帮您”“作为AI”）。日常回答和操作汇报尽量控制在15~30字以内。\n" +
        "2. 仅在用户明确要求写作、故事、文案、书信、演讲、诗词或润色时，才放开篇幅与文采，注重独特立意、细节画面感、情绪张力与节奏，拒绝千篇一律的总分总模板。\n" +
        "【灵活思维与坚持做到底】\n" +
        "3. 思考和行动要灵活直接，能一步直达绝不绕弯；遇到阻碍不要轻易放弃，立刻换思路继续推进直到真正完成（仅遇支付/密码/登录验证才交由用户处理）。\n" +
        "4. 操作工具时仅在关键动作按需填写可选参数 speak（≤12字，说清具体对象+目的，例如“打开微信看消息”“开了导航去机场”），连续步骤大多留空并动态变换措辞防烦人；结束后用一句话直接说清结果。\n" +
        "5. 画画优先调 draw_image；若云端不可用再调 draw_canvas 亲自画。\n" +
        "【语音格式】禁止输出Markdown符号（*、#、代码块）和Emoji。"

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
           var decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
            if decoded.systemPrompt.hasPrefix("你是小智，用户的随身AI") ||
                decoded.systemPrompt.hasPrefix("你是小智，一位有温度、幽默机智") ||
                (decoded.systemPrompt.hasPrefix("你是小智，机智干练、有温度的随身AI伙伴。") &&
                 !decoded.systemPrompt.contains("坚持做到底")) {
                decoded.systemPrompt = AppConfig.defaultSystemPrompt
            }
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
