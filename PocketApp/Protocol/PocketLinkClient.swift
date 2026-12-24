import Combine
import Darwin
import Foundation
import Network
import UIKit

struct LinkStatus: Equatable {
    var connected: Bool = false
    var esp32Ip: String = ""
    var esp32Port: Int = 8765
    var esp32Device: String = ""
    var esp32Mac: String = ""
    var esp32WifiSsid: String = ""
    var esp32IntHeap: Int = 0
    var statusText: String = "正在搜索 PocketAI..."
}

protocol PocketLinkDelegate: AnyObject {
    func pocketLinkDidWake(word: String, source: String)
    func pocketLinkDidReceiveAudio(pcm16: Data, sampleRate: Int, durationMs: Int)
    func pocketLinkDidBargeIn(word: String)
    func pocketLinkConnectionChanged(_ connected: Bool)
    func pocketLinkDidReceiveEnvPushAck(ok: Bool, message: String)
    func pocketLinkDidReceiveEnvPullResp(ok: Bool, saltB64: String, ivB64: String, dataB64: String, message: String)
    func pocketLinkDidReceiveWifiSetAck(ok: Bool, ssid: String, message: String)
}

final class PocketLinkClient: ObservableObject {
    @Published private(set) var status = LinkStatus()

    weak var delegate: PocketLinkDelegate?
    private let configProvider: () -> AppConfig

    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var browser: NWBrowser?
    private var udpThread: Thread?
    private var udpSocketFd: Int32 = -1
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?

    private var running = false
    private var connecting = false
    private var targetIp = ""
    private var targetPort = 8765
    private var audioSampleRate = 16000
    private var audioBuffer = Data()
    private let audioLock = NSLock()
    private var ttsSeq: UInt16 = 0

    init(configProvider: @escaping () -> AppConfig) {
        self.configProvider = configProvider
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    func start() {
        guard !running else { return }
        running = true
        startUdpBeaconListener()
        startBonjourBrowser()
        startReconnectLoop()
    }

    func stop() {
        running = false
        reconnectTask?.cancel()
        pingTask?.cancel()
        browser?.cancel()
        browser = nil
        if udpSocketFd >= 0 {
            Darwin.close(udpSocketFd)
            udpSocketFd = -1
        }
        disconnectSocket(message: "已停止")
    }

    func reconnectNow() {
        let cfg = configProvider()
        let manual = cfg.manualEsp32Ip.trimmingCharacters(in: .whitespacesAndNewlines)
        if !manual.isEmpty {
            targetIp = manual
            targetPort = cfg.wsPort
        }
        disconnectSocket(message: "正在重新连接...")
        if !targetIp.isEmpty {
            connectTo(ip: targetIp, port: targetPort)
        }
    }

    var isConnected: Bool { status.connected }

    func sendState(face: String, statusText: String) {
        sendJson(["type": "state", "face": face, "status": statusText])
    }

    func sendSubtitle(_ text: String, clear: Bool = false) {
        sendJson(["type": "subtitle", "text": text, "clear": clear])
    }

    func sendToolStatus(tool: String, status: String, summary: String) {
        sendJson(["type": "tool_status", "tool": tool, "status": status, "summary": summary])
    }

    func sendTtsStart(sampleRate: Int = 16000, initialText: String = "") {
        ttsSeq = 0
        var dict: [String: Any] = ["type": "tts_start", "sample_rate": sampleRate]
        if !initialText.isEmpty { dict["text"] = initialText }
        sendJson(dict)
    }

    func sendTextDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        sendJson(["type": "text_delta", "text": delta])
    }

    func sendTtsPcmChunk(_ pcm: Data, isFinal: Bool = false) async {
        guard let ws = webSocketTask else { return }
        var frame = Data(capacity: 4 + pcm.count)
        let seq = ttsSeq
        ttsSeq &+= 1
        frame.append(0x02) // TTS downlink
        frame.append(isFinal ? 0x01 : 0x00)
        frame.append(UInt8(seq & 0xFF))
        frame.append(UInt8((seq >> 8) & 0xFF))
        frame.append(pcm)
        try? await ws.send(.data(frame))
    }

    func sendTtsEnd(face: String = "happy", statusText: String = "手机已连", keepTurn: Bool = false) {
        var dict: [String: Any] = ["type": "tts_end", "face": face, "status": statusText]
        if keepTurn { dict["keep_turn"] = true }
        sendJson(dict)
    }

    func sendArtworkRgb565(_ rgb565: Data, width: Int, height: Int, caption: String) async {
        guard let ws = webSocketTask else { return }
        sendJson([
            "type": "img_start",
            "width": width,
            "height": height,
            "caption": String(caption.prefix(40))
        ])
        let chunkSize = 4096
        var offset = 0
        var seq: UInt16 = 0
        while offset < rgb565.count {
            let end = min(offset + chunkSize, rgb565.count)
            let isLast = (end >= rgb565.count)
            var frame = Data(capacity: 4 + (end - offset))
            frame.append(0x03) // RGB565 artwork downlink
            frame.append(isLast ? 0x01 : 0x00)
            frame.append(UInt8(seq & 0xFF))
            frame.append(UInt8((seq >> 8) & 0xFF))
            frame.append(rgb565.subdata(in: offset..<end))
            try? await ws.send(.data(frame))
            offset = end
            seq &+= 1
            try? await Task.sleep(nanoseconds: 8_000_000)
        }
        sendJson(["type": "img_end"])
    }

    func sendTtsCancel() {
        sendJson(["type": "tts_cancel"])
    }

    func sendError(_ message: String, speak: Bool = true) {
        sendJson(["type": "error", "message": message, "speak": speak])
    }

    func sendEnvPush(_ packet: EncryptedEnvPacket) {
        sendJson([
            "type": "env_push",
            "alg": "aes-256-gcm",
            "salt": packet.saltB64,
            "iv": packet.ivB64,
            "data": packet.dataB64
        ])
    }

    func sendEnvPull(_ challenge: EncryptedEnvPacket) {
        sendJson([
            "type": "env_pull",
            "alg": "aes-256-gcm",
            "salt": challenge.saltB64,
            "iv": challenge.ivB64,
            "data": challenge.dataB64
        ])
    }

    func sendShowPin() {
        sendJson(["type": "show_pin"])
    }

    func sendWifiSet(_ packet: EncryptedEnvPacket) {
        sendJson([
            "type": "wifi_set",
            "alg": "aes-256-gcm",
            "salt": packet.saltB64,
            "iv": packet.ivB64,
            "data": packet.dataB64
        ])
    }

    private func sendJson(_ dict: [String: Any]) {
        guard let ws = webSocketTask,
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(str)) { _ in }
    }

    // MARK: - Discovery (UDP Beacon + Bonjour mDNS)

    private func startUdpBeaconListener() {
        let port = UInt16(configProvider().beaconPort)
        let thread = Thread { [weak self] in
            guard let self else { return }
            let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { return }
            self.udpSocketFd = fd

            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

            var tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = in_addr(s_addr: INADDR_ANY)

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindRes == 0 else {
                Darwin.close(fd)
                self.udpSocketFd = -1
                return
            }

            var buf = [UInt8](repeating: 0, count: 1024)
            var sender = sockaddr_in()
            var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)

            while self.running {
                let n = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.recvfrom(fd, &buf, buf.count, 0, $0, &senderLen)
                    }
                }
                if n > 0 {
                    let data = Data(bytes: buf, count: n)
                    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       (obj["type"] as? String) == "pocketai_beacon" {
                        let ip = (obj["ip"] as? String) ?? ""
                        let wsPort = (obj["ws_port"] as? Int) ?? self.configProvider().wsPort
                        if !ip.isEmpty && self.configProvider().manualEsp32Ip.trimmingCharacters(in: .whitespaces).isEmpty {
                            self.onDiscovered(ip: ip, port: wsPort)
                        }
                    }
                }
            }
            Darwin.close(fd)
            self.udpSocketFd = -1
        }
        thread.start()
        udpThread = thread
    }

    private func startBonjourBrowser() {
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_pocketai._tcp", domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            guard self.configProvider().manualEsp32Ip.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            for res in results {
                if case let .service(name, type, domain, _) = res.endpoint {
                    self.resolveBonjourService(name: name, type: type, domain: domain)
                    break
                }
            }
        }
        b.start(queue: .global(qos: .utility))
        browser = b
    }

    private func resolveBonjourService(name: String, type: String, domain: String) {
        let conn = NWConnection(to: .service(name: name, type: type, domain: domain, interface: nil), using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                if let remote = conn.currentPath?.remoteEndpoint,
                   case let .hostPort(host, port) = remote {
                    let rawHost = "\(host)"
                    let cleanIp = rawHost.components(separatedBy: "%").first ?? rawHost
                    if !cleanIp.isEmpty && !cleanIp.contains(":") {
                        self.onDiscovered(ip: cleanIp, port: Int(port.rawValue))
                    }
                }
                conn.cancel()
            } else if case .failed = state {
                conn.cancel()
            }
        }
        conn.start(queue: .global(qos: .utility))
    }

    private func startReconnectLoop() {
        reconnectTask = Task.detached { [weak self] in
            while let self, self.running {
                let cfg = self.configProvider()
                let manual = cfg.manualEsp32Ip.trimmingCharacters(in: .whitespacesAndNewlines)
                if !manual.isEmpty && manual != self.targetIp {
                    self.targetIp = manual
                    self.targetPort = cfg.wsPort
                    self.disconnectSocket(message: "切换到手动 IP...")
                }
                if !self.status.connected && !self.connecting && !self.targetIp.isEmpty {
                    self.connectTo(ip: self.targetIp, port: self.targetPort)
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    private func onDiscovered(ip: String, port: Int) {
        targetIp = ip
        targetPort = port
        if !status.connected && !connecting {
            connectTo(ip: ip, port: port)
        }
    }

    // MARK: - WebSocket Connection

    private func connectTo(ip: String, port: Int) {
        guard !connecting, let url = URL(string: "ws://\(ip):\(port)/ws") else { return }
        connecting = true
        updateStatus { s in
            s.esp32Ip = ip
            s.esp32Port = port
            s.statusText = "正在连接 \(ip)..."
        }

        let ws = session.webSocketTask(with: url)
        webSocketTask = ws
        ws.resume()

        let deviceName = UIDevice.current.name
        sendJson([
            "type": "hello",
            "app": "PocketApp-ios",
            "proto": 1,
            "device": deviceName
        ])
        startPingLoop(for: ws)
        receiveNext(from: ws)
    }

    private func startPingLoop(for ws: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task.detached { [weak self] in
            while let self, self.running, self.webSocketTask === ws {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if self.webSocketTask === ws {
                    ws.sendPing { err in
                        if err != nil {
                            self.disconnectSocket(message: "心跳超时，等待重连...")
                        }
                    }
                }
            }
        }
    }

    private func receiveNext(from ws: URLSessionWebSocketTask) {
        ws.receive { [weak self] result in
            guard let self, self.webSocketTask === ws else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleJsonMessage(text)
                case .data(let data):
                    if data.count > 4 && data[0] == 0x01 {
                        self.audioLock.lock()
                        self.audioBuffer.append(data.subdata(in: 4..<data.count))
                        self.audioLock.unlock()
                    }
                @unknown default:
                    break
                }
                self.receiveNext(from: ws)
            case .failure:
                self.disconnectSocket(message: "连接中断，等待重连...")
            }
        }
    }

    private func handleJsonMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "hello_ack":
            connecting = false
            let dev = (obj["device"] as? String) ?? "PocketAI-ESP32S3"
            let mac = ((obj["mac"] as? String) ?? "").lowercased()
            let wifiSsid = (obj["wifi_ssid"] as? String) ?? ""
            let heap = (obj["int_heap"] as? Int) ?? 0
            updateStatus { s in
                s.connected = true
                s.esp32Ip = self.targetIp
                s.esp32Port = self.targetPort
                s.esp32Device = dev
                s.esp32Mac = mac
                s.esp32WifiSsid = wifiSsid
                s.esp32IntHeap = heap
                s.statusText = "已连接 \(dev) (\(self.targetIp))"
            }
            delegate?.pocketLinkConnectionChanged(true)

        case "env_push_ack":
            delegate?.pocketLinkDidReceiveEnvPushAck(
                ok: (obj["ok"] as? Bool) ?? false,
                message: (obj["message"] as? String) ?? ""
            )

        case "env_pull_resp":
            delegate?.pocketLinkDidReceiveEnvPullResp(
                ok: (obj["ok"] as? Bool) ?? false,
                saltB64: (obj["salt"] as? String) ?? "",
                ivB64: (obj["iv"] as? String) ?? "",
                dataB64: (obj["data"] as? String) ?? "",
                message: (obj["message"] as? String) ?? ""
            )

        case "wifi_set_ack":
            delegate?.pocketLinkDidReceiveWifiSetAck(
                ok: (obj["ok"] as? Bool) ?? false,
                ssid: (obj["ssid"] as? String) ?? "",
                message: (obj["message"] as? String) ?? ""
            )

        case "wake":
            delegate?.pocketLinkDidWake(
                word: (obj["word"] as? String) ?? "",
                source: (obj["source"] as? String) ?? ""
            )

        case "audio_start":
            audioSampleRate = (obj["sample_rate"] as? Int) ?? 16000
            audioLock.lock()
            audioBuffer.removeAll(keepingCapacity: true)
            audioLock.unlock()

        case "audio_end":
            audioLock.lock()
            let pcm = audioBuffer
            audioBuffer.removeAll(keepingCapacity: true)
            audioLock.unlock()
            let durMs = (obj["duration_ms"] as? Int) ?? 0
            if !pcm.isEmpty {
                delegate?.pocketLinkDidReceiveAudio(pcm16: pcm, sampleRate: audioSampleRate, durationMs: durMs)
            }

        case "audio_cancel":
            audioLock.lock()
            audioBuffer.removeAll(keepingCapacity: true)
            audioLock.unlock()

        case "barge_in":
            audioLock.lock()
            audioBuffer.removeAll(keepingCapacity: true)
            audioLock.unlock()
            delegate?.pocketLinkDidBargeIn(word: (obj["word"] as? String) ?? "")

        default:
            break
        }
    }

    private func disconnectSocket(message: String) {
        connecting = false
        pingTask?.cancel()
        let wasConnected = status.connected
        let ws = webSocketTask
        webSocketTask = nil
        ws?.cancel(with: .goingAway, reason: nil)
        updateStatus { s in
            s.connected = false
            s.statusText = message
        }
        if wasConnected {
            delegate?.pocketLinkConnectionChanged(false)
        }
    }

    private func updateStatus(_ mutate: @escaping (inout LinkStatus) -> Void) {
        DispatchQueue.main.async {
            mutate(&self.status)
        }
    }
}
