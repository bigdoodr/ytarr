import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Phone notifications through ntfy (ntfy.sh or your own server) or Pushover, sent alongside the Mac's own notifications.
public enum Push {
    public enum PushError: Error, LocalizedError {
        case notConfigured, http(Int, String), failed(String)
        public var errorDescription: String? {
            switch self {
            case .notConfigured: return "Phone notifications aren't set up (choose a service and fill in its details)."
            case .http(let c, let b): return "The service answered HTTP \(c)\(b.isEmpty ? "" : ": " + b)"
            case .failed(let m): return m
            }
        }
    }

    private static func blank(_ s: String?) -> Bool { (s ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    public static func configured(_ s: Settings) -> Bool {
        switch s.pushService ?? "" {
        case "ntfy": return !blank(s.ntfyTopic)
        case "pushover": return !blank(s.pushoverUserKey) && !blank(s.pushoverAppToken)
        default: return false
        }
    }

    /// Whether this kind of notice should go to the phone (each kind can be switched off; all default to on).
    public static func wants(_ kind: Engine.Notice.Kind, _ s: Settings) -> Bool {
        switch kind {
        case .downloaded: return s.pushOnDownload != false
        case .newVideos: return s.pushOnNew != false
        case .problem: return s.pushOnProblem != false
        }
    }

    static func request(for n: Engine.Notice, settings s: Settings) -> URLRequest? {
        switch s.pushService ?? "" {
        case "ntfy":
            var base = (s.ntfyServer ?? "").trimmingCharacters(in: .whitespaces)
            if base.isEmpty { base = "https://ntfy.sh" }
            while base.hasSuffix("/") { base.removeLast() }
            guard let url = URL(string: base), !blank(s.ntfyTopic) else { return nil }
            var r = URLRequest(url: url)
            r.httpMethod = "POST"; r.timeoutInterval = 15
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !blank(s.ntfyToken) { r.setValue("Bearer " + (s.ntfyToken ?? "").trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "Authorization") }
            let body: [String: Any] = ["topic": (s.ntfyTopic ?? "").trimmingCharacters(in: .whitespaces), "title": n.title, "message": n.body,
                                       "priority": n.kind == .problem ? 4 : 3,
                                       "tags": [n.kind == .problem ? "warning" : (n.kind == .newVideos ? "eyes" : "arrow_down")]]
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return r
        case "pushover":
            guard !blank(s.pushoverUserKey), !blank(s.pushoverAppToken), let url = URL(string: "https://api.pushover.net/1/messages.json") else { return nil }
            var r = URLRequest(url: url)
            r.httpMethod = "POST"; r.timeoutInterval = 15
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            func enc(_ v: String) -> String { v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
            let pairs = [("token", (s.pushoverAppToken ?? "").trimmingCharacters(in: .whitespaces)),
                         ("user", (s.pushoverUserKey ?? "").trimmingCharacters(in: .whitespaces)),
                         ("title", n.title), ("message", n.body), ("priority", n.kind == .problem ? "1" : "0")]
            r.httpBody = pairs.map { "\($0.0)=\(enc($0.1))" }.joined(separator: "&").data(using: .utf8)
            return r
        default: return nil
        }
    }

    public static func send(_ n: Engine.Notice, settings s: Settings) async throws {
        guard let req = request(for: n, settings: s) else { throw PushError.notConfigured }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
                throw PushError.http(h.statusCode, String(String(data: data, encoding: .utf8)?.prefix(160) ?? ""))
            }
        } catch let e as PushError { throw e }
        catch { throw PushError.failed(error.localizedDescription) }
    }
}
