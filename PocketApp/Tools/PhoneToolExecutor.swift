import EventKit
import Foundation
import UIKit

struct ToolResult {
    let ok: Bool
    let summary: String
    let payloadJson: String
    let artwork: RenderedArtwork?

    init(ok: Bool, summary: String, payloadJson: String, artwork: RenderedArtwork? = nil) {
        self.ok = ok
        self.summary = summary
        self.payloadJson = payloadJson
        self.artwork = artwork
    }
}

final class PhoneToolExecutor {
    private let eventStore = EKEventStore()
    var cloudImageGenerator: ((String, String) async -> RenderedArtwork?)?

    private let appSchemes: [String: String] = [
        "微信": "weixin://",
        "wechat": "weixin://",
        "支付宝": "alipays://",
        "alipay": "alipays://",
        "高德地图": "iosamap://",
        "高德": "iosamap://",
        "百度地图": "baidumap://",
        "地图": "maps://",
        "苹果地图": "maps://",
        "maps": "maps://",
        "抖音": "snssdk1128://",
        "淘宝": "taobao://",
        "小红书": "xhsdiscover://",
        "哔哩哔哩": "bilibili://",
        "b站": "bilibili://",
        "网易云音乐": "orpheus://",
        "音乐": "music://",
        "music": "music://",
        "备忘录": "mobilenotes://",
        "notes": "mobilenotes://",
        "照片": "photos-redirect://",
        "相册": "photos-redirect://",
        "快捷指令": "shortcuts://",
        "shortcuts": "shortcuts://",
        "设置": "App-Prefs:",
        "settings": "App-Prefs:"
    ]

    private let speakParam: (String, String) = (
        "string",
        "可选极简口头说明（≤12字，格式如'开了微信找张三'/'开始导航去机场'，连续操作大多留空防打扰）"
    )

    func toolDefinitions() -> [[String: Any]] {
        [
            toolDef(
                name: "run_shortcut",
                description: "运行 iPhone 快捷指令（Apple Shortcuts）。",
                params: [
                    "name": ("string", "快捷指令的准确名称"),
                    "input": ("string", "可选：传递给快捷指令的文本参数"),
                    "speak": speakParam
                ],
                required: ["name"]
            ),
            toolDef(
                name: "open_app",
                description: "打开 iPhone 上的指定应用（支持微信、支付宝、高德地图、苹果地图、抖音、淘宝、小红书、B站、网易云音乐、音乐、备忘录、快捷指令、设置等）。",
                params: ["app_name": ("string", "应用名称"), "speak": speakParam],
                required: ["app_name"]
            ),
            toolDef(
                name: "open_url",
                description: "用 Safari 或关联应用打开指定网址。",
                params: ["url": ("string", "完整 URL"), "speak": speakParam],
                required: ["url"]
            ),
            toolDef(
                name: "open_maps_navigation",
                description: "打开苹果地图发起前往目的地的路线导航。",
                params: ["destination": ("string", "目的地名称或地址"), "speak": speakParam],
                required: ["destination"]
            ),
            toolDef(
                name: "call_phone",
                description: "拨打电话号码。",
                params: ["number": ("string", "电话号码"), "speak": speakParam],
                required: ["number"]
            ),
            toolDef(
                name: "compose_sms",
                description: "打开系统短信并填入收件人号码与内容草稿。",
                params: [
                    "number": ("string", "收件人号码"),
                    "body": ("string", "短信正文内容"),
                    "speak": speakParam
                ],
                required: ["number", "body"]
            ),
            toolDef(
                name: "set_clipboard",
                description: "将文本写入 iPhone 剪贴板。",
                params: ["text": ("string", "要复制的文本")],
                required: ["text"]
            ),
            toolDef(
                name: "get_clipboard",
                description: "静默读取 iPhone 当前剪贴板中的文本。",
                params: [:],
                required: []
            ),
            toolDef(
                name: "create_calendar_event",
                description: "在 iPhone 系统日历中创建一条日程。",
                params: [
                    "title": ("string", "日程标题"),
                    "minutes_from_now": ("integer", "从现在起多少分钟后开始（默认 60）"),
                    "duration_minutes": ("integer", "持续分钟数（默认 60）"),
                    "speak": speakParam
                ],
                required: ["title"]
            ),
            toolDef(
                name: "create_reminder",
                description: "在 iPhone 提醒事项中添加待办提醒。",
                params: [
                    "title": ("string", "提醒事项内容"),
                    "minutes_from_now": ("integer", "可选：多少分钟后提醒"),
                    "speak": speakParam
                ],
                required: ["title"]
            ),
            toolDef(
                name: "get_device_status",
                description: "静默获取 iPhone 当前电量、屏幕亮度与时间。",
                params: [:],
                required: []
            ),
            toolDef(
                name: "draw_image",
                description: "使用云端 AI 绘画模型生成高清画作，自动存相册并投屏小智屏幕。",
                params: [
                    "prompt": ("string", "详细的画面描述提示词"),
                    "title": ("string", "简短中文画作标题"),
                    "speak": speakParam
                ],
                required: ["prompt", "title"]
            ),
            toolDef(
                name: "draw_canvas",
                description: "使用内置 1024x1024 矢量画板亲自作画（云端不可用时调用），自动存相册并投屏小智屏幕。",
                params: [
                    "title": ("string", "画作中文标题"),
                    "background": ("string", "十六进制背景色，如 #0F172A"),
                    "shapes": ("array", "图形数组：type(circle/oval/rect/round_rect/line/arc/polygon/text), color, fill, stroke_width, x, y, r, w, h, x1, y1, x2, y2, points, text, size"),
                    "speak": speakParam
                ],
                required: ["title", "background", "shapes"]
            )
        ]
    }

    func statusBarLabel(name: String, argsJson: String) -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(argsJson.utf8)) as? [String: Any]) ?? [:]
        switch name {
        case "get_clipboard", "get_device_status": return "查询中..."
        case "open_app": return "打开\(String((args["app_name"] as? String ?? "").prefix(6)))"
        case "draw_image", "draw_canvas": return "画画中..."
        default: return "执行中..."
        }
    }

    func extractSpokenNarration(name: String, argsJson: String) -> String {
        if name == "get_clipboard" || name == "get_device_status" { return "" }
        let args = (try? JSONSerialization.jsonObject(with: Data(argsJson.utf8)) as? [String: Any]) ?? [:]
        if let llmSpeak = (args["speak"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !llmSpeak.isEmpty {
            if llmSpeak.contains("读取屏幕") || llmSpeak.contains("查看屏幕") { return "" }
            return String(llmSpeak.prefix(20))
        }
        if name == "draw_image" || name == "draw_canvas" {
            let t = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "开始画了" : "开始画\(t)"
        }
        return ""
    }

    func execute(name: String, argsJson: String) async -> ToolResult {
        let args = (try? JSONSerialization.jsonObject(with: Data(argsJson.utf8)) as? [String: Any]) ?? [:]
        switch name {
        case "run_shortcut":
            return await runShortcut(
                name: args["name"] as? String ?? "",
                input: args["input"] as? String ?? ""
            )
        case "open_app":
            return await openApp(args["app_name"] as? String ?? "")
        case "open_url":
            return await openUrl(args["url"] as? String ?? "")
        case "open_maps_navigation":
            return await openMaps(args["destination"] as? String ?? "")
        case "call_phone":
            return await openScheme("tel://\((args["number"] as? String ?? "").trimmingCharacters(in: .whitespaces))",
                                    okText: "已调起拨号")
        case "compose_sms":
            let num = (args["number"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let body = (args["body"] as? String ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            return await openScheme("sms:\(num)&body=\(body)", okText: "已打开短信草稿")
        case "set_clipboard":
            let text = args["text"] as? String ?? ""
            await MainActor.run { UIPasteboard.general.string = text }
            return ToolResult(ok: true, summary: "已复制到剪贴板", payloadJson: "{\"ok\":true}")
        case "get_clipboard":
            let clip = await MainActor.run { UIPasteboard.general.string ?? "" }
            return ToolResult(ok: true, summary: "已读取剪贴板", payloadJson: jsonEncode(["text": clip]))
        case "create_calendar_event":
            return await createCalendarEvent(
                title: args["title"] as? String ?? "小智日程",
                minutesFromNow: args["minutes_from_now"] as? Int ?? 60,
                durationMinutes: args["duration_minutes"] as? Int ?? 60
            )
        case "create_reminder":
            return await createReminder(
                title: args["title"] as? String ?? "",
                minutesFromNow: args["minutes_from_now"] as? Int
            )
        case "get_device_status":
            return await getDeviceStatus()
        case "draw_image":
            return await drawImage(
                prompt: args["prompt"] as? String ?? "",
                title: args["title"] as? String ?? "小智画作"
            )
        case "draw_canvas":
            return drawCanvas(args: args)
        default:
            return ToolResult(ok: false, summary: "未知工具 \(name)", payloadJson: "{\"error\":\"unknown tool\"}")
        }
    }

    private func drawImage(prompt: String, title: String) async -> ToolResult {
        if let gen = cloudImageGenerator, let art = await gen(prompt, title) {
            return ToolResult(
                ok: true,
                summary: "已绘制「\(art.title)」并保存到相册",
                payloadJson: jsonEncode(["ok": true, "title": art.title, "shown_on_esp32": true]),
                artwork: art
            )
        }
        return ToolResult(
            ok: false,
            summary: "云端绘画未配置或不可用，请改用 draw_canvas 矢量画板亲自作画",
            payloadJson: "{\"error\":\"cloud_image_unavailable\",\"hint\":\"call draw_canvas tool with detailed vector shapes on 1024x1024 canvas instead\"}"
        )
    }

    private func drawCanvas(args: [String: Any]) -> ToolResult {
        let title = (args["title"] as? String) ?? "小智画作"
        let bg = (args["background"] as? String) ?? "#0F172A"
        let shapes = (args["shapes"] as? [[String: Any]]) ?? []
        guard !shapes.isEmpty,
              let art = CanvasPainter.renderVectorArtwork(title: title, backgroundHex: bg, shapes: shapes) else {
            return ToolResult(ok: false, summary: "画板绘制失败", payloadJson: "{\"error\":\"invalid shapes\"}")
        }
        return ToolResult(
            ok: true,
            summary: "已用画板绘制「\(art.title)」并保存到相册",
            payloadJson: jsonEncode(["ok": true, "title": art.title, "shown_on_esp32": true]),
            artwork: art
        )
    }

    private func runShortcut(name: String, input: String) async -> ToolResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encName = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return ToolResult(ok: false, summary: "快捷指令名称为空", payloadJson: "{\"error\":\"empty shortcut\"}")
        }
        var urlStr = "shortcuts://run-shortcut?name=\(encName)"
        if !input.isEmpty, let encInput = input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            urlStr += "&input=text&text=\(encInput)"
        }
        return await openScheme(urlStr, okText: "已运行快捷指令「\(trimmed)」")
    }

    private func openApp(_ appName: String) async -> ToolResult {
        let q = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let scheme = appSchemes[q] else {
            return ToolResult(
                ok: false,
                summary: "未内置 \(appName) 跳转协议，可用快捷指令打开",
                payloadJson: "{\"error\":\"scheme not found; try run_shortcut instead\"}"
            )
        }
        return await openScheme(scheme, okText: "已打开 \(appName)")
    }

    private func openUrl(_ raw: String) async -> ToolResult {
        let safe = (raw.hasPrefix("http://") || raw.hasPrefix("https://")) ? raw : "https://\(raw)"
        return await openScheme(safe, okText: "已打开网页")
    }

    private func openMaps(_ destination: String) async -> ToolResult {
        let enc = destination.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? destination
        return await openScheme("maps://?daddr=\(enc)", okText: "已开启前往「\(destination)」导航")
    }

    @MainActor
    private func openScheme(_ urlStr: String, okText: String) async -> ToolResult {
        guard let url = URL(string: urlStr) else {
            return ToolResult(ok: false, summary: "链接无效", payloadJson: "{\"error\":\"invalid url\"}")
        }
        let opened = await UIApplication.shared.open(url, options: [:])
        return ToolResult(ok: opened, summary: opened ? okText : "系统未能打开目标应用", payloadJson: "{\"ok\":\(opened)}")
    }

    private func createCalendarEvent(title: String, minutesFromNow: Int, durationMinutes: Int) async -> ToolResult {
        let granted: Bool = await withCheckedContinuation { cont in
            if #available(iOS 17.0, *) {
                eventStore.requestWriteOnlyAccessToEvents { ok, _ in cont.resume(returning: ok) }
            } else {
                eventStore.requestAccess(to: .event) { ok, _ in cont.resume(returning: ok) }
            }
        }
        guard granted else {
            return ToolResult(ok: false, summary: "未授权日历权限", payloadJson: "{\"error\":\"calendar permission denied\"}")
        }
        let ev = EKEvent(eventStore: eventStore)
        ev.title = title
        ev.startDate = Date().addingTimeInterval(TimeInterval(max(1, minutesFromNow) * 60))
        ev.endDate = ev.startDate.addingTimeInterval(TimeInterval(max(5, durationMinutes) * 60))
        ev.calendar = eventStore.defaultCalendarForNewEvents
        do {
            try eventStore.save(ev, span: .thisEvent)
            return ToolResult(ok: true, summary: "已添加日程「\(title)」", payloadJson: "{\"ok\":true}")
        } catch {
            return ToolResult(ok: false, summary: "添加日程失败", payloadJson: jsonEncode(["error": error.localizedDescription]))
        }
    }

    private func createReminder(title: String, minutesFromNow: Int?) async -> ToolResult {
        let granted: Bool = await withCheckedContinuation { cont in
            if #available(iOS 17.0, *) {
                eventStore.requestFullAccessToReminders { ok, _ in cont.resume(returning: ok) }
            } else {
                eventStore.requestAccess(to: .reminder) { ok, _ in cont.resume(returning: ok) }
            }
        }
        guard granted else {
            return ToolResult(ok: false, summary: "未授权提醒事项权限", payloadJson: "{\"error\":\"reminder permission denied\"}")
        }
        let rem = EKReminder(eventStore: eventStore)
        rem.title = title
        rem.calendar = eventStore.defaultCalendarForNewReminders()
        if let mins = minutesFromNow, mins > 0 {
            let fire = Date().addingTimeInterval(TimeInterval(mins * 60))
            rem.addAlarm(EKAlarm(absoluteDate: fire))
        }
        do {
            try eventStore.save(rem, commit: true)
            return ToolResult(ok: true, summary: "已添加提醒「\(title)」", payloadJson: "{\"ok\":true}")
        } catch {
            return ToolResult(ok: false, summary: "添加提醒失败", payloadJson: jsonEncode(["error": error.localizedDescription]))
        }
    }

    private func getDeviceStatus() async -> ToolResult {
        let info: [String: Any] = await MainActor.run {
            UIDevice.current.isBatteryMonitoringEnabled = true
            let battery = UIDevice.current.batteryLevel >= 0 ? Int(UIDevice.current.batteryLevel * 100) : -1
            let brightness = Int(UIScreen.main.brightness * 100)
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd HH:mm"
            return [
                "battery_percent": battery,
                "brightness_percent": brightness,
                "time": fmt.string(from: Date())
            ]
        }
        return ToolResult(ok: true, summary: "已获取设备状态", payloadJson: jsonEncode(info))
    }

    private func toolDef(name: String, description: String, params: [String: (String, String)], required: [String]) -> [String: Any] {
        var props: [String: Any] = [:]
        for (k, v) in params {
            props[k] = ["type": v.0, "description": v.1]
        }
        var schema: [String: Any] = ["type": "object", "properties": props]
        if !required.isEmpty { schema["required"] = required }
        return [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": schema
            ]
        ]
    }

    private func jsonEncode(_ dict: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: dict),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }
}
