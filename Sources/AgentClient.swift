import Foundation
import UIKit

// MARK: - 电视端助手 / 电脑端 exe 的 HTTP 接口（端口 8765）

struct TVApp: Identifiable, Hashable {
    let pkg: String
    let label: String
    var id: String { pkg }
}

extension TVApp: Decodable {
    private enum CodingKeys: String, CodingKey { case pkg, label, name }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        pkg = (try? box.decode(String.self, forKey: .pkg)) ?? ""
        label = (try? box.decode(String.self, forKey: .label))
            ?? (try? box.decode(String.self, forKey: .name))
            ?? pkg
    }
}

struct AgentInfo: Decodable {
    var ok: Bool?
    var model: String?
    var ver: String?
    var mac: String?
    var overlay: Bool?
    var name: String?
    var host: String?
    var apps: [TVApp]?
}

enum AgentClient {
    static let port = 8765

    private static func makeURL(_ host: String, _ path: String) -> URL? {
        // path 里的 pkg 已经单独做过百分号编码，这里不能再整体编码（会把 ? 变成 %3F）
        let suffix = path.hasPrefix("/") ? path : "/" + path
        return URL(string: "http://\(host):\(port)\(suffix)")
    }

    private static func get(_ url: URL, timeout: TimeInterval) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 { return nil }
            return data
        } catch {
            return nil
        }
    }

    /// /ping：判断在线、拿型号/MAC/版本/悬浮窗权限
    static func ping(_ host: String) async -> AgentInfo? {
        guard let url = makeURL(host, "ping") else { return nil }
        guard let data = await get(url, timeout: 2.5) else { return nil }
        return try? JSONDecoder().decode(AgentInfo.self, from: data)
    }

    /// /apps：电视端回裸数组，电脑端回 {"apps":[...]}，两种都认
    static func apps(_ host: String) async -> [TVApp] {
        guard let url = makeURL(host, "apps") else { return [] }
        guard let data = await get(url, timeout: 3.0) else { return [] }
        if let list = try? JSONDecoder().decode([TVApp].self, from: data) { return list }
        if let wrapper = try? JSONDecoder().decode(AgentInfo.self, from: data), let list = wrapper.apps { return list }
        return []
    }

    /// /icon?pkg=
    static func icon(_ host: String, pkg: String) async -> UIImage? {
        guard let url = makeURL(host, "icon?pkg=\(pkg.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pkg)") else { return nil }
        guard let data = await get(url, timeout: 4.0) else { return nil }
        return UIImage(data: data)
    }

    /// /launch?pkg=：返回文本以 ok 开头即成功（比遥控协议的 app_link 准）
    static func launch(_ host: String, pkg: String) async -> Bool {
        guard let url = makeURL(host, "launch?pkg=\(pkg.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? pkg)") else { return false }
        guard let data = await get(url, timeout: 4.0) else { return false }
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.hasPrefix("ok")
    }

    /// /shutdown：ok / auth / fail:xxx
    static func shutdown(_ host: String) async -> String {
        guard let url = makeURL(host, "shutdown") else { return "fail:url" }
        guard let data = await get(url, timeout: 8.0) else { return "fail:连接不上" }
        return (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
