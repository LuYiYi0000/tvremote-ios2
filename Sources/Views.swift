import SwiftUI
import UIKit

// MARK: - 根视图

struct RootView: View {
    @StateObject private var store = TVStore()
    @State private var showPicker = false
    @State private var showLogs = false

    var body: some View {
        ZStack {
            Background()

            VStack(spacing: 10) {
                HeaderView(store: store, showPicker: $showPicker)

                Group {
                    switch store.tab {
                    case .remote:
                        RemotePage(store: store)
                    case .apps:
                        AppsPage(store: store)
                    case .devices:
                        DevicesPage(store: store)
                    case .settings:
                        SettingsPage(store: store, showLogs: $showLogs)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                NavBar(store: store)
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 6)

            if let toast = store.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .padding(.bottom, 92)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showPicker) { DevicePicker(store: store) }
        .sheet(isPresented: $showLogs) { LogSheet(store: store) }
        .sheet(isPresented: $store.codePrompt) { PairCodeSheet(store: store) }
        .onAppear { store.bootstrap() }
        .onChange(of: store.toast) { value in
            guard let value = value else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                if store.toast == value { store.toast = nil }
            }
        }
    }
}

// MARK: - 背景

struct Background: View {
    var body: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color(red: 0.16, green: 0.28, blue: 0.62).opacity(0.55), .clear],
                           center: .topLeading, startRadius: 20, endRadius: 460)
            RadialGradient(colors: [Color(red: 0.45, green: 0.16, blue: 0.55).opacity(0.35), .clear],
                           center: .bottomTrailing, startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 顶部

struct HeaderView: View {
    @ObservedObject var store: TVStore
    @Binding var showPicker: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.tab.title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    showPicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "tv").font(.system(size: 12, weight: .semibold))
                        Text(store.hostName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.14)))
                }
            }
            HStack(spacing: 6) {
                Circle().fill(store.statusColor).frame(width: 6, height: 6)
                Text(store.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                Spacer()
            }
        }
    }
}

// MARK: - 第 1 页：遥控器

struct RemotePage: View {
    @ObservedObject var store: TVStore
    @State private var showText = false

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)

            DPad(store: store)

            HStack(spacing: 14) {
                SmallPill(icon: "arrow.clockwise", title: "重连") {
                    store.disconnect()
                    Task { await store.reconnectAll() }
                }
                SmallPill(icon: "keyboard", title: "打字") {
                    showText = true
                }
            }

            HStack(spacing: 12) {
                WideKey(icon: "arrow.uturn.backward", title: "返回") {
                    store.send(KeyCode.back, label: "返回")
                }
                WideKey(icon: "house", title: "主页") {
                    store.send(KeyCode.home, label: "主页")
                }
            }

            HStack(spacing: 14) {
                CircleKey(icon: "speaker.minus") {
                    store.send(KeyCode.volDown, label: "音量−")
                }
                CircleKey(icon: store.volumeMuted ? "speaker.slash.fill" : "speaker.slash") {
                    store.send(KeyCode.mute, label: "静音")
                }
                CircleKey(icon: "speaker.plus") {
                    store.send(KeyCode.volUp, label: "音量+")
                }
            }

            VolumeIndicator(store: store)

            Spacer(minLength: 0)
        }
        .sheet(isPresented: $showText) { TextSheet(store: store) }
    }
}

struct DPad: View {
    @ObservedObject var store: TVStore

    var body: some View {
        VStack(spacing: 10) {
            CircleKey(icon: "chevron.up", size: 62) {
                store.send(KeyCode.up, label: "上")
            }
            HStack(spacing: 10) {
                CircleKey(icon: "chevron.left", size: 62) {
                    store.send(KeyCode.left, label: "左")
                }
                CircleKey(icon: "circle.fill", size: 82, fill: 0.16) {
                    store.send(KeyCode.center, label: "确定")
                }
                CircleKey(icon: "chevron.right", size: 62) {
                    store.send(KeyCode.right, label: "右")
                }
            }
            CircleKey(icon: "chevron.down", size: 62) {
                store.send(KeyCode.down, label: "下")
            }
        }
    }
}

struct CircleKey: View {
    var icon: String
    var size: CGFloat = 58
    var fill: Double = 0.08
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.32, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white.opacity(fill)))
                .overlay(Circle().stroke(Color.white.opacity(0.16)))
        }
        .buttonStyle(PressStyle())
    }
}

struct SmallPill: View {
    var icon: String
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(Color.white.opacity(0.14)))
        }
        .buttonStyle(PressStyle())
    }
}

struct WideKey: View {
    var icon: String
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                Text(title).font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14)))
        }
        .buttonStyle(PressStyle())
    }
}

struct VolumeIndicator: View {
    @ObservedObject var store: TVStore

    var body: some View {
        VStack(spacing: 6) {
            if store.volumeMax > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(Color.white.opacity(0.55))
                            .frame(width: max(6, geo.size.width * CGFloat(min(1, Double(store.volumeLevel) / Double(max(1, store.volumeMax))))))
                    }
                }
                .frame(height: 5)
                Text(store.volumeMuted ? "静音中 · \(store.volumeLevel)/\(store.volumeMax)" : "音量 \(store.volumeLevel)/\(store.volumeMax)")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            } else {
                Text("音量显示等电视回传")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .padding(.horizontal, 8)
    }
}

// MARK: - 第 2 页：应用

struct AppsPage: View {
    @ObservedObject var store: TVStore
    private let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("点一下直接打开").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                Spacer()
                Button {
                    store.loadApps()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                        Text("刷新").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                }
            }

            if store.appsLoading {
                ProgressView().tint(.white).padding(.vertical, 6)
            }

            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(store.apps) { app in
                        AppTile(app: app, image: store.icons[app.pkg]) {
                            store.open(app)
                        }
                    }
                }
                .padding(.top, 4)
            }

            if store.apps.isEmpty && !store.appsLoading {
                Text(store.appsMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }
        }
        .onAppear {
            if store.apps.isEmpty { store.loadApps() }
        }
    }
}

struct AppTile: View {
    var app: TVApp
    var image: UIImage?
    var action: () -> Void

    private static let palette: [Color] = [
        Color(red: 0.36, green: 0.55, blue: 0.94),
        Color(red: 0.94, green: 0.42, blue: 0.42),
        Color(red: 0.22, green: 0.71, blue: 0.29),
        Color(red: 0.94, green: 0.60, blue: 0.24),
        Color(red: 0.56, green: 0.42, blue: 0.94),
        Color(red: 0.16, green: 0.71, blue: 0.78)
    ]

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Group {
                    if let image = image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Self.palette[abs(app.pkg.hashValue % 997) % Self.palette.count]
                            Text(String(app.label.prefix(1)))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.white.opacity(0.12)))

                Text(app.label)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(height: 28)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - 第 3 页：设备

struct DevicesPage: View {
    @ObservedObject var store: TVStore
    @State private var manualIP = ""
    @State private var pending: LANDevice?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(store.scanText.isEmpty ? "扫描同一 Wi-Fi 下的设备" : store.scanText)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                Button {
                    store.scan()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11, weight: .semibold))
                        Text("重新搜索").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                .disabled(store.scanning)
            }

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(store.devices) { device in
                        HStack(spacing: 12) {
                            Image(systemName: device.agent ? "tv.inset.filled" : "tv")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(Color.white.opacity(0.08)))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                                Text("\(device.ip)\(device.model.isEmpty ? "" : " · \(device.model)")\(device.agent ? " · 助手在线" : "")")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if device.ip == store.host {
                                Text("当前").font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Capsule().fill(Color.green.opacity(0.15)))
                            }
                            Button {
                                pending = device
                            } label: {
                                Image(systemName: "power").font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .frame(width: 32, height: 32)
                                    .background(Circle().fill(Color.white.opacity(0.08)))
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 20).fill(Color.white.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.10)))
                        .contentShape(Rectangle())
                        .onTapGesture { store.choose(device) }
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: 10) {
                TextField("手动填电视 IP", text: $manualIP)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.numbersAndPunctuation)
                    .font(.system(size: 13))
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
                    .foregroundStyle(.white)
                Button {
                    store.chooseManual(manualIP)
                    manualIP = ""
                } label: {
                    Text("连接").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.16)))
                }
            }
        }
        .confirmationDialog("确定要关掉这台设备？",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button("关机", role: .destructive) {
                if let device = pending { store.shutdown(device) }
                pending = nil
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: {
            Text(pending.map { "\($0.name) · \($0.ip)" } ?? "")
        }
    }
}

// MARK: - 第 4 页：设置

struct SettingsPage: View {
    @ObservedObject var store: TVStore
    @Binding var showLogs: Bool
    @State private var confirmShutdown = false

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                SettingRow(icon: "tv", title: "当前设备", value: store.deviceSummary)

                SettingRow(icon: "hand.tap", title: "按键震动", value: store.haptics ? "开" : "关") {
                    store.toggleHaptics()
                }

                SettingRow(icon: "link.badge.plus", title: "重新配对", value: "电视会显示配对码") {
                    store.startPairing()
                }

                SettingRow(icon: "list.bullet.rectangle", title: "连接日志", value: "\(store.logs.count) 条") {
                    showLogs = true
                }

                Button {
                    confirmShutdown = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "power").font(.system(size: 14, weight: .semibold))
                        Text("关机（当前设备）").font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.red.opacity(0.28)))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.red.opacity(0.35)))
                }

                Text("iOS 遥控器 v0.2 · 协议与 Android 版一致")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.35))
                    .padding(.top, 8)
            }
            .padding(.vertical, 4)
        }
        .confirmationDialog("确定关机？", isPresented: $confirmShutdown, titleVisibility: .visible) {
            Button("关机", role: .destructive) {
                if let device = store.devices.first(where: { $0.ip == store.host }) {
                    store.shutdown(device)
                } else if !store.host.isEmpty {
                    store.shutdown(LANDevice(ip: store.host, name: store.hostName))
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

struct SettingRow: View {
    var icon: String
    var title: String
    var value: String
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text(value).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
            Spacer()
            if action != nil {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.3))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.10)))
        .contentShape(Rectangle())
        .onTapGesture { action?() }
    }
}

// MARK: - 底部导航

struct NavBar: View {
    @ObservedObject var store: TVStore
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(TVStore.Tab.allCases, id: \.rawValue) { tab in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        store.tab = tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon).font(.system(size: 15, weight: .semibold))
                        Text(tab.title).font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(store.tab == tab ? Color.white : Color.white.opacity(0.42))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if store.tab == tab {
                            RoundedRectangle(cornerRadius: 15)
                                .fill(Color.white.opacity(0.14))
                                .matchedGeometryEffect(id: "navIndicator", in: namespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().stroke(Color.white.opacity(0.12)))
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - 弹窗

struct TextSheet: View {
    @ObservedObject var store: TVStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 14) {
                Text("在电视的搜索框里输入文字，直接发送过去。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("要输入的文字", text: $store.draftText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15))
                Button {
                    store.sendText()
                    dismiss()
                } label: {
                    Text("发送到电视")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.blue))
                }
                Button {
                    store.draftText = ""
                } label: {
                    Text("清空").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(18)
            .navigationTitle("打字输入")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing: Button("关闭") { dismiss() })
        }
        .presentationDetents([.medium])
    }
}

struct PairCodeSheet: View {
    @ObservedObject var store: TVStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 14) {
                Text("电视屏幕上会显示 6 位配对码，填进来完成配对。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("电视上的配对码", text: $store.codeInput)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                Button {
                    store.submitCode()
                    dismiss()
                } label: {
                    Text(store.pairingBusy ? "校验中…" : "提交配对码")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.blue))
                }
                Spacer()
            }
            .padding(18)
            .navigationTitle("配对电视")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing: Button("关闭") { store.codePrompt = false })
        }
        .presentationDetents([.medium])
    }
}

struct DevicePicker: View {
    @ObservedObject var store: TVStore
    @Environment(\.dismiss) private var dismiss
    @State private var manual = ""

    var body: some View {
        NavigationView {
            List {
                Section {
                    if store.devices.isEmpty {
                        Text(store.scanning ? "正在扫描…" : "还没搜到设备")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.devices) { device in
                        Button {
                            store.choose(device)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name).font(.system(size: 14, weight: .semibold))
                                    Text(device.ip + (device.agent ? " · 助手在线" : ""))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if device.ip == store.host {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                } header: {
                    Text("局域网设备")
                }

                Section {
                    TextField("手动填 IP，如 192.168.1.20", text: $manual)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                    Button("连接这个 IP") {
                        store.chooseManual(manual)
                        dismiss()
                    }
                } header: {
                    Text("手动")
                }

                Section {
                    Button("重新配对当前设备") {
                        store.startPairing()
                        dismiss()
                    }
                    Button("重新扫描") {
                        store.scan()
                    }
                }
            }
            .navigationTitle("选择电视")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing: Button("关闭") { dismiss() })
        }
    }
}

struct LogSheet: View {
    @ObservedObject var store: TVStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                Text(store.logText.isEmpty ? "暂无日志" : store.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .textSelection(.enabled)
            }
            .navigationTitle("连接日志")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(leading: Button("关闭") { dismiss() },
                                trailing: HStack(spacing: 14) {
                                    Button("复制") {
                                        UIPasteboard.general.string = store.logText
                                    }
                                    Button("清空") { store.clearLogs() }
                                })
        }
    }
}
