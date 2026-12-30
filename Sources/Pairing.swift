import Foundation
import Security
import CryptoKit

/// 与电视的配对握手（端口 6467，polo 协议）
final class PairingClient {
    private enum State {
        case idle, requesting, optionsSent, configurationSent, awaitingSecret, finished
    }

    static let port: UInt16 = 6467
    static let serviceName = "atvremote"

    private let host: String
    private let clientName: String
    private let identity: SecIdentity
    private var channel: TLSChannel?
    private var serverCertificate: SecCertificate?
    private var state: State = .idle
    private var lastCode = ""

    var onLog: ((String) -> Void)?
    var onNeedCode: (() -> Void)?
    var onResult: ((Bool, String) -> Void)?

    init(host: String, clientName: String, identity: SecIdentity) {
        self.host = host
        self.clientName = clientName
        self.identity = identity
    }

    func start() {
        let channel = TLSChannel(host: host, port: PairingClient.port, identity: identity)
        channel.onLog = { [weak self] text in self?.onLog?(text) }
        channel.onReady = { [weak self] in
            guard let self = self, let channel = self.channel else { return }
            self.serverCertificate = channel.peerCertificate
            if channel.peerCertificate == nil {
                self.onLog?("没拿到电视证书，配对可能失败")
            }
            self.sendPairingRequest()
        }
        channel.onFrame = { [weak self] frame in
            self?.handle(frame: frame)
        }
        channel.onClosed = { [weak self] reason in
            guard let self = self else { return }
            if self.state != .finished {
                self.onResult?(false, reason)
                self.state = .finished
            }
        }
        self.channel = channel
        state = .requesting
        onLog?("正在连接 \(host):6467 配对端口")
        channel.start()
    }

    private var outerHeader: ProtoWriter {
        var writer = ProtoWriter()
        writer.uint(1, 2)      // protocol_version = 2
        writer.uint(2, 200)    // STATUS_OK
        return writer
    }

    private func sendPairingRequest() {
        var request = ProtoWriter()
        request.string(1, PairingClient.serviceName)
        request.string(2, clientName)

        var outer = outerHeader
        outer.raw(10, request.data)
        channel?.send(outer.data)
        onLog?("已发送配对请求（电视上应出现 6 位配对码）")
    }

    private func sendOptions() {
        var encoding = ProtoWriter()
        encoding.uint(1, 3)   // ENCODING_TYPE_HEXADECIMAL
        encoding.uint(2, 6)   // symbol_length

        var options = ProtoWriter()
        options.raw(1, encoding.data)   // input_encodings
        options.uint(3, 1)              // preferred_role = INPUT

        var outer = outerHeader
        outer.raw(20, options.data)
        channel?.send(outer.data)
        state = .optionsSent
        onLog?("已回复加密方式（十六进制 6 位）")
    }

    private func sendConfiguration() {
        var encoding = ProtoWriter()
        encoding.uint(1, 3)
        encoding.uint(2, 6)

        var configuration = ProtoWriter()
        configuration.raw(1, encoding.data)
        configuration.uint(2, 1)   // client_role = INPUT

        var outer = outerHeader
        outer.raw(30, configuration.data)
        channel?.send(outer.data)
        state = .configurationSent
        onLog?("已回复配对配置")
    }

    private func handle(frame: Data) {
        let fields = ProtoReader.parse(frame)
        if let status = ProtoReader.intValue(fields, 2), status != 200 {
            fail("电视返回错误状态 \(status)")
            return
        }
        if ProtoReader.first(fields, 11) != nil {
            sendOptions()
            return
        }
        if ProtoReader.first(fields, 20) != nil {
            sendConfiguration()
            return
        }
        if ProtoReader.first(fields, 31) != nil {
            onLog?("电视已生成配对码，请照屏幕输入")
            onNeedCode?()
            return
        }
        if ProtoReader.first(fields, 41) != nil {
            state = .finished
            onLog?("配对成功，电视已确认")
            channel?.close()
            onResult?(true, "配对成功")
            return
        }
        onLog?("收到未知配对消息：字段 \(fields.map { $0.number })")
    }

    /// 用电视显示的 6 位十六进制码算摘要并提交
    func submit(code rawCode: String) {
        guard state == .configurationSent || state == .optionsSent else {
            onResult?(false, "当前状态不能提交配对码")
            return
        }
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 6, let codeValue = UInt32(code.suffix(4), radix: 16) else {
            onResult?(false, "配对码应为 6 位十六进制")
            return
        }
        lastCode = code

        guard let serverCertificate = serverCertificate,
              let (serverModulus, serverExponent) = RSAKeyInfo.modulusAndExponent(serverCertificate) else {
            fail("读不到电视证书里的公钥")
            return
        }
        guard let identityCert = certificateOf(identity),
              let (clientModulus, clientExponent) = RSAKeyInfo.modulusAndExponent(identityCert) else {
            fail("读不到本机客户端证书")
            return
        }

        var material = Data()
        material.append(clientModulus)
        material.append(clientExponent)
        material.append(serverModulus)
        material.append(serverExponent)
        var checkByte = UInt8((codeValue >> 8) & 0xFF)
        material.append(checkByte)
        material.append(UInt8(codeValue & 0xFF))

        let digest = Data(SHA256.hash(data: material))
        checkByte = digest[0]

        let expected = UInt8(code.prefix(2), radix: 16) ?? 0
        guard checkByte == expected else {
            fail("配对码校验不通过（电视上那串码可能已过期，请重新配对）")
            return
        }

        var secret = ProtoWriter()
        secret.raw(1, digest)
        var outer = outerHeader
        outer.raw(40, secret.data)
        channel?.send(outer.data)
        state = .awaitingSecret
        onLog?("已提交配对密钥，等电视确认")
    }

    private func certificateOf(_ identity: SecIdentity) -> SecCertificate? {
        var certificate: SecCertificate?
        SecIdentityCopyCertificate(identity, &certificate)
        return certificate
    }

    private func fail(_ reason: String) {
        state = .finished
        onLog?("配对失败：\(reason)")
        channel?.close()
        onResult?(false, reason)
    }
}
