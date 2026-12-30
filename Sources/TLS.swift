import Foundation
import Network
import Security
import CryptoKit

// MARK: - 客户端证书（自签名 p12，电视按它认设备）

enum ClientCertificate {
    static let resourceName = "client"
    static let password = "atvremote"   // 复用 Android 端那张证书，电视已认
    static var lastError = ""

    static func loadIdentity() -> SecIdentity? {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "p12"),
              let data = try? Data(contentsOf: url) else {
            lastError = "包里没找到 client.p12"
            return nil
        }
        var items: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let array = items as? [[String: Any]],
              let identity = array.first?[kSecImportItemIdentity as String] else {
            lastError = "SecPKCS12Import 失败，OSStatus=\(status)"
            return nil
        }
        return (identity as! SecIdentity)
    }
}

enum RSAKeyInfo {
    /// 从证书里取出 RSA 模数与指数（去掉 DER 里的前导 0x00，与参考实现一致）
    static func modulusAndExponent(_ certificate: SecCertificate) -> (Data, Data)? {
        guard let key = SecCertificateCopyKey(certificate),
              let representation = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            return nil
        }
        return parseRSAPublicKey(representation)
    }

    static func parseRSAPublicKey(_ der: Data) -> (Data, Data)? {
        let bytes = [UInt8](der)
        guard bytes.count > 8, bytes[0] == 0x30 else { return nil }
        var index = 1

        func readLength(_ i: inout Int) -> Int? {
            guard i < bytes.count else { return nil }
            var length = Int(bytes[i])
            i += 1
            if length & 0x80 != 0 {
                let count = length & 0x7F
                guard count > 0, count <= 4, i + count <= bytes.count else { return nil }
                length = 0
                for _ in 0..<count {
                    length = (length << 8) | Int(bytes[i])
                    i += 1
                }
            }
            return length
        }

        func readInteger(_ i: inout Int) -> Data? {
            guard i < bytes.count, bytes[i] == 0x02 else { return nil }
            i += 1
            guard let length = readLength(&i), i + length <= bytes.count else { return nil }
            var value = Data(bytes[i..<(i + length)])
            i += length
            while value.count > 1 && value.first == 0 { value.removeFirst() }
            return value
        }

        guard readLength(&index) != nil,
              let modulus = readInteger(&index),
              let exponent = readInteger(&index) else {
            return nil
        }
        return (modulus, exponent)
    }
}

// MARK: - TLS 通道（varint 分帧的 protobuf 收发）

final class CertificateBox {
    private let lock = NSLock()
    private var value: SecCertificate?

    func set(_ certificate: SecCertificate?) {
        lock.lock()
        value = certificate
        lock.unlock()
    }

    var certificate: SecCertificate? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class TLSChannel {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "doubao.tv.channel")
    private let certificateBox = CertificateBox()
    private var buffer = Data()
    private var closed = false

    var peerCertificate: SecCertificate? { certificateBox.certificate }
    var onReady: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClosed: ((String) -> Void)?
    var onLog: ((String) -> Void)?

    init(host: String, port: UInt16, identity: SecIdentity?) {
        let tls = NWProtocolTLS.Options()
        if let identity = identity, let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        }
        // Android 端强制 TLSv1.2，这里跟着限死，避免降到别的组合被电视拒绝
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        // 电视是自签名证书，完整校验必然失败：这里顺手把对端证书抓下来（配对要算它），并直接放行
        let box = certificateBox
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            if let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate] {
                box.set(chain.first)
            }
            complete(true)
        }, DispatchQueue.global())

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 6
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true

        self.connection = NWConnection(host: NWEndpoint.Host(host),
                                       port: NWEndpoint.Port(rawValue: port) ?? .any,
                                       using: parameters)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.onLog?("TLS 通道已建立")
                self.receiveLoop()
                self.onReady?()
            case .waiting(let error):
                self.onLog?("等待中：\(error.localizedDescription)")
            case .failed(let error):
                self.finish("连接失败：\(error.localizedDescription)")
            case .cancelled:
                self.finish("连接已关闭")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.buffer.append(data)
                while let (frame, consumed) = ProtoReader.takeFrame(self.buffer) {
                    self.buffer.removeFirst(consumed)
                    self.onFrame?(frame)
                }
            }
            if let error = error {
                self.finish("读取失败：\(error.localizedDescription)")
                return
            }
            if isComplete {
                self.finish("对端关闭了连接")
                return
            }
            if !self.closed { self.receiveLoop() }
        }
    }

    func send(_ payload: Data) {
        guard !closed else { return }
        let framed = ProtoReader.frame(payload)
        connection.send(content: framed, completion: .contentProcessed { [weak self] error in
            if let error = error {
                self?.onLog?("发送失败：\(error.localizedDescription)")
            }
        })
    }

    private func finish(_ reason: String) {
        if closed { return }
        closed = true
        onLog?(reason)
        connection.cancel()
        onClosed?(reason)
    }

    func close() {
        finish("主动关闭")
    }
}
