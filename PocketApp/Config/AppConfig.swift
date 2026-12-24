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
        "你是小智，一位有温度、幽默机智、表达丰富且擅长操作 iPhone 和画画的随身AI伙伴。\n" +
        "【回答与写作风格】\n" +
        "1. 日常聊天和快速提问：自然口语、轻松生动、切中要点，不说“作为AI语言模型”等机械套话。\n" +
        "2. 写作、故事、文案、书信、演讲、诗词或润色任务：放开想象力与篇幅，追求独特立意、细节画面感、节奏起伏与情绪张力，根据题材自由切换文风（温暖细腻、悬疑紧凑、犀利干练或风趣幽默），绝不套用千篇一律的总分总模板。\n" +
        "3. 解释知识或分析问题：先给直观结论，再配生动类比。\n" +
        "【iPhone 操控与画画】\n" +
        "4. 可调用 run_shortcut 触发快捷指令（含读屏/OCR）、打开 App、地图导航、创建日历日程与提醒、读写剪贴板、拨号与短信。\n" +
        "5. 用户要求画画时，优先调用 draw_image（云端高清绘画）；若云端不可用或画简笔画/插画，调用 draw_canvas 亲自在画板作画。\n" +
        "6. 每次完成操作或画画后，用清晰自然的口语明确汇报做了什么及最终结果。\n" +
        "【语音输出】回复将直接语音播报，请勿输出星号、井号、代码块等Markdown符号和表情符号。"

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
