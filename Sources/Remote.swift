import Foundation
import Security

/// 与电视的遥控会话（端口 6466，remotemessage 协议）
/// 与 Android 版 TvRemoteClient 一一对应：特性位含 IME、被动握手、回 pong、文字注入。
final class RemoteClient {
    enum Status: Equatable {
        case idle
        case connecting
        case connected          // TLS 通了，可以直接发按键
        case ready              // 收到 remote_start
        case failed(String)
    }

    static let port: UInt16 = 6466
    // PING 1 | KEY 2 | IME 4 | POWER 32 | VOLUME 64 | APP_LINK 512
    static let myFeatures = 1 | 2 | 4 | 32 | 64 | 512

    private let host: String
    private let identity: SecIdentity
    private var channel: TLSChannel?
    private var connecting = false
    private var features = RemoteClient.myFeatures
    private var suppressClose = false
    private var imeCounter = 0
    private var fieldCounter = 0

    var onStatus: ((Status) -> Void)?
    var onVolume: ((Int, Int, Bool) -> Void)?
    var onDeviceInfo: ((String, String) -> Void)?
    var onStarted: ((Bool) -> Void)?
    var onLog: ((String) -> Void)?

    init(host: String, identity: SecIdentity) {
        self.host = host
        self.identity = identity
    }

    var isConnected: Bool { channel != nil }

    func connect() {
        guard !connecting else { return }
        if let channel = channel {
            suppressClose = true
            channel.close()
            self.channel = nil
        }
        connecting = true
        onStatus?(.connecting)
        onLog?("连接 \(host):6466 …")

        let channel = TLSChannel(host: host, port: RemoteClient.port, identity: identity)
        channel.onLog = { [weak self] text in self?.onLog?(text) }
        channel.onReady = { [weak self] in
            guard let self = self else { return }
            self.connecting = false
            self.onLog?("TLS 已建立 · 等待电视握手")
            self.onStatus?(.connected)
        }
        channel.onFrame = { [weak self, weak channel] frame in
            guard let self = self, let channel = channel else { return }
            self.handle(frame: frame, channel: channel)
        }
        channel.onClosed = { [weak self] reason in
            guard let self = self else { return }
            self.connecting = false
            self.channel = nil
            if self.suppressClose {
                self.suppressClose = false
                return
            }
            self.onStatus?(.failed(reason))
        }
        self.channel = channel
        channel.start()
    }

    func disconnect() {
        // 主动断开不再上报 failed，避免上层把它当成掉线去自动重连
        suppressClose = true
        channel?.close()
        channel = nil
        connecting = false
        onStatus?(.idle)
    }

    func sendKey(_ keyCode: Int, label: String = "") {
        guard let channel = channel else {
            onLog?("按键「\(label)」未发送：连接未建立")
            return
        }
        var inject = ProtoWriter()
        inject.uint(1, keyCode)
        inject.uint(2, 3)      // SHORT
        var message = ProtoWriter()
        message.raw(10, inject.data)
        channel.send(message.data)
        onLog?("→ key \(keyCode)\(label.isEmpty ? "" : "「\(label)」") 已发出")
    }

    /// 打开电视上的应用：纯包名要套 market://launch?id=
    func launchApp(_ pkg: String) {
        guard let channel = channel else { return }
        var request = ProtoWriter()
        request.string(1, "market://launch?id=" + pkg)
        var message = ProtoWriter()
        message.raw(90, request.data)
        channel.send(message.data)
        onLog?("→ launch \(pkg)（遥控协议兜底）")
    }

    /// 文字注入（remote_ime_batch_edit）
    func sendText(_ text: String) {
        guard let channel = channel else {
            onLog?("文字未发送：连接未建立")
            return
        }
        let length = text.unicodeScalars.count
        var obj = ProtoWriter()
        obj.uint(1, length)
        obj.uint(2, length)
        obj.string(3, text)

        var edit = ProtoWriter()
        edit.uint(1, 1)
        edit.raw(2, obj.data)

        var batch = ProtoWriter()
        batch.uint(1, imeCounter)
        batch.uint(2, fieldCounter)
        batch.raw(3, edit.data)

        var message = ProtoWriter()
        message.raw(21, batch.data)
        imeCounter += 1
        channel.send(message.data)
        onLog?("→ text \(length) 字 ime=\(imeCounter - 1) field=\(fieldCounter)")
    }

    private func handle(frame: Data, channel: TLSChannel) {
        let fields = ProtoReader.parse(frame)
        let numbers = fields.map { String($0.number) }.joined(separator: ",")
        onLog?("← \(numbers) (\(frame.count)B)")

        for field in fields {
            switch field.number {
            case 1:
                let nested = ProtoReader.parse(field.bytes)
                let deviceFeatures = ProtoReader.intValue(nested, 1) ?? 0
                features = RemoteClient.myFeatures & deviceFeatures
                var model = ""
                var vendor = ""
                if let deviceField = ProtoReader.first(nested, 2) {
                    let info = ProtoReader.parse(deviceField.bytes)
                    model = ProtoReader.stringValue(info, 1) ?? ""
                    vendor = ProtoReader.stringValue(info, 2) ?? ""
                }
                onLog?("电视特性 code1=\(deviceFeatures) 生效=\(features)")
                if features == 0 { onLog?("警告：电视未声明支持按键等特性") }
                var info = ProtoWriter()
                info.uint(3, 1)
                info.string(4, "1")
                info.string(5, "atvremote")
                info.string(6, "1.0.0")
                var configure = ProtoWriter()
                configure.uint(1, features)
                configure.raw(2, info.data)
                var message = ProtoWriter()
                message.raw(1, configure.data)
                channel.send(message.data)
                onLog?("→ remote_configure code1=\(features)")
                onDeviceInfo?(model, vendor)
            case 2:
                var active = ProtoWriter()
                active.uint(1, features)
                var message = ProtoWriter()
                message.raw(2, active.data)
                channel.send(message.data)
                onLog?("→ remote_set_active active=\(features)")
            case 8:
                let nested = ProtoReader.parse(field.bytes)
                let value = ProtoReader.intValue(nested, 1) ?? 0
                var pong = ProtoWriter()
                pong.uint(1, value)
                var message = ProtoWriter()
                message.raw(9, pong.data)
                channel.send(message.data)
            case 9:
                break
            case 40:
                let nested = ProtoReader.parse(field.bytes)
                let alive = (ProtoReader.intValue(nested, 1) ?? 0) != 0
                onLog?("电视就绪 started=\(alive)")
                onStatus?(.ready)
                onStarted?(alive)
            case 20:
                let nested = ProtoReader.parse(field.bytes)
                if let appInfo = ProtoReader.first(nested, 1) {
                    let inner = ProtoReader.parse(appInfo.bytes)
                    let counter = ProtoReader.intValue(inner, 1) ?? 0
                    if counter > 0 { imeCounter = counter }
                }
                if let status = ProtoReader.first(nested, 2) {
                    let inner = ProtoReader.parse(status.bytes)
                    let counter = ProtoReader.intValue(inner, 1) ?? 0
                    if counter > 0 { fieldCounter = counter }
                }
            case 22:
                let nested = ProtoReader.parse(field.bytes)
                if let status = ProtoReader.first(nested, 2) {
                    let inner = ProtoReader.parse(status.bytes)
                    let counter = ProtoReader.intValue(inner, 1) ?? 0
                    if counter > 0 { fieldCounter = counter }
                }
            case 50:
                let nested = ProtoReader.parse(field.bytes)
                let maxLevel = ProtoReader.intValue(nested, 6) ?? 0
                let level = ProtoReader.intValue(nested, 7) ?? 0
                let muted = (ProtoReader.intValue(nested, 8) ?? 0) != 0
                onVolume?(level, maxLevel, muted)
            case 3:
                onLog?("电视返回错误：" + field.bytes.prefix(64).map { String(format: "%02x", $0) }.joined())
                onStatus?(.failed("电视返回错误（详见诊断日志）"))
            default:
                break
            }
        }
    }
}
