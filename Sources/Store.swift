import Foundation
import SwiftUI
import Security
import UIKit

enum KeyCode {
    static let up = 19, down = 20, left = 21, right = 22, center = 23
    static let back = 4, home = 3, menu = 82
    static let volUp = 24, volDown = 25, power = 26, mute = 91
    static let play = 85, rewind = 89, forward = 90
    static let search = 84, tvInput = 178, info = 165
}

struct LANDevice: Identifiable, Hashable {
    var ip: String
    var name: String = "电视"
    var kind: String = "电视"
    var model: String = ""
    var online: Bool = true
    var agent: Bool = false
    var id: String { ip }
}

@MainActor
final class TVStore: ObservableObject {
    enum Tab: Int, CaseIterable {
        case remote = 0, apps, devices, settings
        var title: String {
            switch self {
            case .remote: return "遥控器"
            case .apps: return "应用"
            case .devices: return "设备"
            case .settings: return "设置"
            }
        }
        var icon: String {
            switch self {
            case .remote: return "dot.radiowaves.left.and.right"
            case .apps: return "square.grid.2x2"
            case .devices: return "wifi.router"
            case .settings: return "gearshape"
            }
        }
    }

    @Published var tab: Tab = .remote
    @Published var host: String = UserDefaults.standard.string(forKey: "tv.host") ?? ""
    @Published var hostName: String = UserDefaults.standard.string(forKey: "tv.hostName") ?? "电视"
    @Published var status: RemoteClient.Status = .idle
    @Published var agentOnline = false
    @Published var model = ""
    @Published var mac = ""
    @Published var version = ""
    @Published var overlayOK = true
    @Published var paired = UserDefaults.standard.bool(forKey: "tv.paired")
    @Published var volumeLevel = 0
    @Published var volumeMax = 0
    @Published var volumeMuted = false
    @Published var apps: [TVApp] = []
    @Published var icons: [String: UIImage] = [:]
    @Published var appsLoading = false
    @Published var appsMessage = ""
    @Published var devices: [LANDevice] = []
    @Published var scanning = false
    @Published var scanText = ""
    @Published var codePrompt = false
    @Published var codeInput = ""
    @Published var pairingBusy = false
    @Published var logs: [String] = []
    @Published var toast: String?
    @Published var haptics = (UserDefaults.standard.object(forKey: "tv.haptics") as? Bool) ?? true
    @Published var draftText = ""

    private var client: RemoteClient?
    private var pairing: PairingClient?
    private var identity: SecIdentity?
    private var retries = 0
    private var reconnectTask: DispatchWorkItem?
    private var started = false

    init() {}

    var statusText: String {
        switch status {
        case .idle: return host.isEmpty ? "还没选电视" : (agentOnline ? "电视在线 · 遥控未连" : "未连接")
        case .connecting: return "正在连接…"
        case .connected: return "已连接"
        case .ready: return "已就绪"
        case .failed(let reason): return "断开：\(reason)"
        }
    }

    var statusColor: Color {
        switch status {
        case .ready, .connected: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .idle: return agentOnline ? Color.yellow : Color.gray
        }
    }

    var canSend: Bool {
        switch status {
        case .ready, .connected: return true
        default: return false
        }
    }

    var deviceSummary: String {
        var parts: [String] = []
        if !model.isEmpty { parts.append(model) }
        if !mac.isEmpty { parts.append(mac) }
        if !version.isEmpty { parts.append("v\(version)") }
        if !host.isEmpty { parts.append(host) }
        return parts.isEmpty ? "未选择设备" : parts.joined(separator: " · ")
    }

    func log(_ text: String) {
        let stamp = Self.formatter.string(from: Date())
        logs.append("[\(stamp)] \(text)")
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    var logText: String { logs.joined(separator: "\n") }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: - 启动

    func bootstrap() {
        guard !started else { return }
        started = true
        log("启动 iOS 版 · 证书复用 Android 端 client.p12")
        if host.isEmpty {
            scan()
        } else {
            log("上次设备 \(host)，直接连")
            Task { await reconnectAll() }
        }
    }

    func loadIdentity() -> SecIdentity? {
        if let identity = identity { return identity }
        identity = ClientCertificate.loadIdentity()
        if identity == nil { log("证书加载失败：\(ClientCertificate.lastError)") }
        return identity
    }

    // MARK: - 扫描

    func scan() {
        guard !scanning else { return }
        scanning = true
        scanText = "正在搜索局域网…"
        devices.removeAll()
        log("扫描局域网 6466/6467")
        Discovery.scan(progress: { [weak self] done, total in
            guard let self = self else { return }
            self.scanText = "已探测 \(done)/\(total)"
        }, found: { [weak self] ip in
            guard let self = self else { return }
            if !self.devices.contains(where: { $0.ip == ip }) {
                var device = LANDevice(ip: ip)
                device.name = "电视 \(ip.split(separator: ".").last ?? "")"
                self.devices.append(device)
                self.log("发现 \(ip)")
            }
        }, completion: { [weak self] in
            guard let self = self else { return }
            self.scanning = false
            self.scanText = self.devices.isEmpty ? "没搜到设备，确认手机和电视在同一 Wi-Fi" : "发现 \(self.devices.count) 台"
            Task { await self.probeDevices() }
        })
    }

    func probeDevices() async {
        for index in devices.indices {
            let ip = devices[index].ip
            if let info = await AgentClient.ping(ip) {
                devices[index].agent = true
                devices[index].online = true
                if let model = info.model, !model.isEmpty { devices[index].model = model }
                if let label = info.name, !label.isEmpty {
                    devices[index].name = label
                } else if let model = info.model, !model.isEmpty {
                    devices[index].name = model
                }
            } else {
                devices[index].agent = false
            }
        }
    }

    func choose(_ device: LANDevice) {
        host = device.ip
        hostName = device.name
        UserDefaults.standard.set(host, forKey: "tv.host")
        UserDefaults.standard.set(hostName, forKey: "tv.hostName")
        retries = 0
        tab = .remote
        Task { await reconnectAll() }
    }

    func chooseManual(_ ip: String) {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast = "先填电视 IP"
            return
        }
        host = trimmed
        hostName = "电视"
        UserDefaults.standard.set(host, forKey: "tv.host")
        retries = 0
        tab = .remote
        Task { await reconnectAll() }
    }

    // MARK: - 连接

    private func apply(_ info: AgentInfo) {
        agentOnline = true
        if let value = info.model, !value.isEmpty { model = value }
        if let value = info.mac, !value.isEmpty { mac = value }
        if let value = info.ver, !value.isEmpty { version = value }
        if let value = info.overlay { overlayOK = value }
        if let value = info.name, !value.isEmpty { hostName = value }
    }

    func reconnectAll() async {
        guard !host.isEmpty else { return }
        cancelReconnect()
        status = .connecting
        let info = await AgentClient.ping(host)
        if let info = info {
            apply(info)
            log("电视在线 \(host) · \(deviceSummary)")
        } else {
            agentOnline = false
            log("\(host):8765 没响应，只走遥控协议")
        }
        await connectRemoteNow()
    }

    private func cancelReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    func connectRemoteNow() async {
        guard let identity = loadIdentity() else {
            status = .failed("证书不可用")
            return
        }
        guard !host.isEmpty, !pairingBusy else { return }
        client?.disconnect()
        let client = RemoteClient(host: host, identity: identity)
        client.onLog = { [weak self] text in
            Task { @MainActor in self?.log(text) }
        }
        client.onStatus = { [weak self] status in
            Task { @MainActor in
                guard let self = self else { return }
                self.status = status
                if case .failed(let reason) = status {
                    self.log("遥控断开：\(reason)")
                    self.handleRemoteFailure(reason)
                }
                if case .ready = status {
                    self.retries = 0
                    self.loadApps()
                }
            }
        }
        client.onDeviceInfo = { [weak self] model, vendor in
            Task { @MainActor in
                guard let self = self else { return }
                if !model.isEmpty { self.model = model }
                self.log("电视握手：\(model) \(vendor)")
            }
        }
        client.onVolume = { [weak self] level, maxLevel, muted in
            Task { @MainActor in
                self?.volumeLevel = level
                self?.volumeMax = maxLevel
                self?.volumeMuted = muted
            }
        }
        self.client = client
        client.connect()
    }

    private func handleRemoteFailure(_ reason: String) {
        cancelReconnect()
        if !paired && agentOnline {
            log("还没配对过，自动开始配对")
            startPairing()
            return
        }
        guard retries < 3 else { return }
        retries += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.log("第 \(self.retries) 次重连…")
            Task { await self.reconnectAll() }
        }
        reconnectTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func disconnect() {
        cancelReconnect()
        client?.disconnect()
        client = nil
        status = .idle
    }

    // MARK: - 按键

    func send(_ keyCode: Int, label: String = "") {
        if haptics {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if !canSend {
            log("连接未就绪，先重连")
            Task { await reconnectAll() }
        }
        client?.sendKey(keyCode, label: label)
    }

    func sendText() {
        let text = draftText
        guard !text.isEmpty else { return }
        client?.sendText(text)
        toast = "已发送「\(text)」"
    }

    func toggleHaptics() {
        haptics.toggle()
        UserDefaults.standard.set(haptics, forKey: "tv.haptics")
    }

    // MARK: - 应用

    func loadApps() {
        guard !host.isEmpty, !appsLoading else { return }
        appsLoading = true
        appsMessage = ""
        let target = host
        Task {
            let list = await AgentClient.apps(target)
            await MainActor.run {
                self.appsLoading = false
                self.apps = list
                if list.isEmpty {
                    self.appsMessage = self.agentOnline
                        ? "电视没返回应用列表，点右上角刷新重试"
                        : "电视助手没响应（8765），应用列表要靠电视上的电视助手"
                } else {
                    self.log("应用列表 \(list.count) 个")
                }
            }
            for app in list {
                if let image = await AgentClient.icon(target, pkg: app.pkg) {
                    await MainActor.run { self.icons[app.pkg] = image }
                }
            }
        }
    }

    func open(_ app: TVApp) {
        guard !host.isEmpty else { return }
        let target = host
        let overlayOK = self.overlayOK
        log("打开 \(app.label)（\(app.pkg)）")
        Task {
            let ok = await AgentClient.launch(target, pkg: app.pkg)
            if ok {
                await MainActor.run { self.toast = "已在电视上打开 \(app.label)" }
            } else {
                await MainActor.run {
                    self.log("助手 /launch 失败，改用遥控协议 app_link")
                    self.client?.launchApp(app.pkg)
                    self.toast = overlayOK
                        ? "已用协议请求打开（可能被商店接管）"
                        : "电视助手缺悬浮窗权限，去电视上打开「显示在其他应用上层」"
                }
            }
        }
    }

    // MARK: - 关机

    func shutdown(_ device: LANDevice) {
        let target = device.ip
        Task {
            let result = await AgentClient.shutdown(target)
            await MainActor.run {
                self.log("关机 \(target) → \(result)")
                switch result {
                case "ok": self.toast = "已发送关机，电视正在关闭"
                case "auth": self.toast = "电视未授权关机，用遥控器确认一次"
                default: self.toast = "关机失败：\(result)"
                }
            }
        }
    }

    // MARK: - 配对

    func startPairing() {
        guard !host.isEmpty else {
            toast = "先选一台电视"
            return
        }
        guard let identity = loadIdentity() else {
            toast = "证书不可用"
            return
        }
        cancelReconnect()
        pairingBusy = true
        codePrompt = false
        codeInput = ""
        log("开始配对 \(host):6467")
        let client = PairingClient(host: host, clientName: "Doubao Remote", identity: identity)
        client.onLog = { [weak self] text in
            Task { @MainActor in self?.log(text) }
        }
        client.onNeedCode = { [weak self] in
            Task { @MainActor in
                guard let self = self else { return }
                self.pairingBusy = false
                self.codePrompt = true
            }
        }
        client.onResult = { [weak self] ok, message in
            Task { @MainActor in
                guard let self = self else { return }
                self.pairingBusy = false
                if ok {
                    self.paired = true
                    UserDefaults.standard.set(true, forKey: "tv.paired")
                    self.codePrompt = false
                    self.toast = "配对成功"
                    self.log("配对成功，开始连遥控")
                    Task { await self.reconnectAll() }
                } else {
                    self.log("配对失败：\(message)")
                    self.toast = "配对失败：\(message)"
                }
            }
        }
        pairing = client
        client.start()
    }

    func submitCode() {
        guard let pairing = pairing else { return }
        pairingBusy = true
        pairing.submit(code: codeInput)
        codeInput = ""
    }

    func clearLogs() { logs.removeAll() }
}
