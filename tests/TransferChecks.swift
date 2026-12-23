// Çalıştırma (macOS, python3 gerekir):
//   swiftc -parse-as-library App/Transfer.swift tests/TransferChecks.swift -o /tmp/transfer-checks && /tmp/transfer-checks
// Gerçek bir yerel HTTP sunucusu (python3, 127.0.0.1, rastgele port) kullanır; ağ gerekmez.
import Foundation
import CryptoKit

private let serverScript = #"""
import sys, os, json, threading, time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

ROOT = sys.argv[1]
LOG, COUNT, LOCK = [], {}, threading.Lock()

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def plain(self, code, body=b""):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body: self.wfile.write(body)
    def do_GET(self):
        try: self.serve()
        except (BrokenPipeError, ConnectionResetError): self.close_connection = True
    def serve(self):
        if self.path == "/log":
            return self.plain(200, json.dumps(LOG).encode())
        parts = self.path.split("/")
        if len(parts) != 3 or parts[1] not in ("f", "norange", "flaky", "slow"):
            return self.plain(404)
        mode, name = parts[1], parts[2]
        path = os.path.join(ROOT, name)
        rng = self.headers.get("Range")
        with LOCK:
            LOG.append([self.path, rng])
            n = COUNT.get(self.path, 0)
            COUNT[self.path] = n + 1
        if not os.path.isfile(path): return self.plain(404)
        data = open(path, "rb").read()
        start, status = 0, 200
        if rng and mode != "norange":
            start = int(rng.split("=")[1].split("-")[0])
            if start >= len(data):
                self.send_response(416)
                self.send_header("Content-Range", "bytes */%d" % len(data))
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            status = 206
        chunk = data[start:]
        self.send_response(status)
        self.send_header("Content-Length", str(len(chunk)))
        self.send_header("Accept-Ranges", "bytes")
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, len(data) - 1, len(data)))
        self.end_headers()
        if mode == "flaky" and n == 0:
            self.wfile.write(chunk[: len(chunk) // 2]); self.wfile.flush()
            time.sleep(0.7) # ensure client received the first half before dropping TCP
            self.close_connection = True
            return
        if mode == "slow":
            for i in range(0, len(chunk), 32768):
                self.wfile.write(chunk[i:i + 32768]); self.wfile.flush()
                time.sleep(0.05)
            return
        self.wfile.write(chunk)

srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
threading.Thread(target=lambda: (sys.stdin.read(), os._exit(0)), daemon=True).start()
srv.serve_forever()
"""#

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(String, Int64, Int64)] = []
    func add(_ g: String, _ d: Int64, _ t: Int64) { lock.lock(); items.append((g, d, t)); lock.unlock() }
    var all: [(String, Int64, Int64)] { lock.lock(); defer { lock.unlock() }; return items }
    var last: (String, Int64, Int64)? { all.last }
    var maxDone: Int64 { all.map { $0.1 }.max() ?? 0 }
}

@main
struct TransferChecks {
    static var failures = 0
    static var port = 0
    static var www = URL(fileURLWithPath: "/")
    static var root = URL(fileURLWithPath: "/")
    static var counter = 0

    static func check(_ ok: Bool, _ msg: String, line: Int = #line) {
        if ok { print("ok   \(msg)") } else { print("FAIL \(msg) (satır \(line))"); failures += 1 }
    }

    static func makeData(_ n: Int, seed: String) -> Data {
        var out = Data(); var x = Data(seed.utf8)
        while out.count < n { x = Data(SHA256.hash(data: x)); out.append(x) }
        return out.prefix(n)
    }

    static func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func log() -> [(path: String, range: String?)] {
        guard let d = try? Data(contentsOf: URL(string: "http://127.0.0.1:\(port)/log")!),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[Any]] else { return [] }
        return arr.map { ($0[0] as? String ?? "", $0[1] as? String) }
    }

    static func requests(_ path: String) -> [String?] { log().filter { $0.path == path }.map { $0.range } }

    /// Her test için temiz bir hedef klasör.
    static func freshDir() -> URL {
        counter += 1
        let d = root.appendingPathComponent("t\(counter)/models")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func url(_ mode: String, _ name: String) -> URL { URL(string: "http://127.0.0.1:\(port)/\(mode)/\(name)")! }

    static func fail(_ body: () async throws -> Void) async -> Error? {
        do { try await body(); return nil } catch { return error }
    }

    static func exists(_ u: URL) -> Bool { FileManager.default.fileExists(atPath: u.path) }

    static func asideFiles(in dir: URL, prefix: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix + ".eski-") }
    }

    static func main() async {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("transfer-checks-\(UUID().uuidString)")
        www = root.appendingPathComponent("www")
        try! fm.createDirectory(at: www, withIntermediateDirectories: true)
        let big1 = makeData(1_500_000, seed: "big1"), big2 = makeData(700_001, seed: "big2")
        try! big1.write(to: www.appendingPathComponent("big1.bin"))
        try! big2.write(to: www.appendingPathComponent("big2.bin"))
        let sha1 = hex(big1), sha2 = hex(big2)
        let script = root.appendingPathComponent("server.py")
        try! serverScript.write(to: script, atomically: true, encoding: .utf8)

        // Sunucuyu başlat.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", script.path, www.path]
        let out = Pipe(), inp = Pipe()
        proc.standardOutput = out; proc.standardInput = inp
        do { try proc.run() } catch { print("FAIL python3 başlatılamadı: \(error)"); exit(1) }
        var line = Data()
        while !line.contains(10) {
            let d = out.fileHandleForReading.availableData
            if d.isEmpty { print("FAIL sunucu port bildirmedi"); exit(1) }
            line.append(d)
        }
        port = Int(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        check(port > 0, "yerel sunucu açıldı (port \(port))")
        Transfer.retryBaseDelay = 0.05

        // 1) Taze indirme: iki grup, SHA doğrulama, kümülatif ilerleme.
        do {
            let dir = freshDir()
            let a = ModelFile(url: url("f", "big1.bin"), destination: dir.appendingPathComponent("sub/a.bin"), size: Int64(big1.count), sha256: sha1.uppercased(), group: "g1")
            let b = ModelFile(url: url("f", "big2.bin"), destination: dir.appendingPathComponent("b.bin"), size: Int64(big2.count), sha256: nil, group: "g2")
            let total = Int64(big1.count + big2.count)
            let rec = Recorder()
            let err = await fail { try await Transfer.fetch([a, b]) { rec.add($0, $1, $2) } }
            check(err == nil, "taze indirme hatasız: \(String(describing: err))")
            check((try? Data(contentsOf: a.destination)) == big1, "a.bin içeriği birebir")
            check((try? Data(contentsOf: b.destination)) == big2, "b.bin içeriği birebir")
            check(!exists(dir.appendingPathComponent("sub/a.bin.part")) && !exists(dir.appendingPathComponent("b.bin.part")), ".part kalmadı")
            let all = rec.all
            check(all.allSatisfy { $0.2 == total }, "toplam her çağrıda genel toplam")
            check(zip(all, all.dropFirst()).allSatisfy { $0.0.1 <= $0.1.1 }, "ilerleme azalmıyor")
            check(all.last?.0 == "g2" && all.last?.1 == total, "son çağrı g2 ve toplam bayt")
            check(all.contains { $0.0 == "g1" && $0.1 == Int64(big1.count) } && all.contains { $0.0 == "g2" && $0.1 > Int64(big1.count) }, "grup adları ve kümülatif bayt doğru")
            check(requests("/f/big1.bin").count == 1 && requests("/f/big2.bin").count == 1, "her dosya tek istek")

            // 2) Yeniden kullanım: sunucuya hiç gitmeden.
            let before = log().count
            let rec2 = Recorder()
            let err2 = await fail { try await Transfer.fetch([a, b]) { rec2.add($0, $1, $2) } }
            check(err2 == nil && log().count == before, "kurulu dosyalar yeniden kullanıldı (istek yok)")
            check(rec2.last?.1 == total && rec2.maxDone == total, "yeniden kullanımda kümülatif bayt toplamı bildirildi")
            check(exists(dir.appendingPathComponent("sub/a.bin.sha256ok")), "SHA işareti yazıldı")
        }

        // 3) Eski kurulu dosya (işaretsiz): SHA ilk seferde doğrulanır, istek yok.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("old.bin")
            try! big2.write(to: dest)
            let f = ModelFile(url: url("f", "big2.bin"), destination: dest, size: Int64(big2.count), sha256: sha2, group: "g")
            let before = log().count
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            check(err == nil && log().count == before, "eski kurulu dosya doğrulanıp kullanıldı")
            check(exists(dir.appendingPathComponent("old.bin.sha256ok")), "eski dosya için işaret yazıldı")
        }

        // 4) Boyutu doğru ama içeriği bozuk kurulu dosya: silinmez, kenara alınır, yeniden iner.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("bad.bin")
            let junk = Data(repeating: 7, count: big2.count)
            try! junk.write(to: dest)
            let f = ModelFile(url: url("f", "big2.bin"), destination: dest, size: Int64(big2.count), sha256: sha2, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            let aside = asideFiles(in: dir, prefix: "bad.bin")
            check(err == nil && (try? Data(contentsOf: dest)) == big2, "bozuk dosya yerine doğrusu indi")
            check(aside.count == 1 && (try? Data(contentsOf: aside[0])) == junk, "eski bozuk dosya silinmedi, kenara alındı")
        }

        // 5) Yanlış boyutlu kurulu dosya (SHA yok): silinmez.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("odd.bin")
            let mine = Data("kullanıcı verisi".utf8)
            try! mine.write(to: dest)
            let f = ModelFile(url: url("f", "big2.bin"), destination: dest, size: Int64(big2.count), sha256: nil, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            let aside = asideFiles(in: dir, prefix: "odd.bin")
            check(err == nil && (try? Data(contentsOf: dest)) == big2, "farklı boyutlu dosya yerine doğrusu indi")
            check(aside.count == 1 && (try? Data(contentsOf: aside[0])) == mine, "kullanıcı dosyası korundu")
        }

        // 6) .part sürdürme: 206 + Range.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("r.bin")
            try! big1.prefix(400_000).write(to: dir.appendingPathComponent("r.bin.part"))
            let f = ModelFile(url: url("f", "big1.bin"), destination: dest, size: Int64(big1.count), sha256: sha1, group: "g")
            let before = requests("/f/big1.bin").count
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            let reqs = requests("/f/big1.bin")
            check(err == nil && (try? Data(contentsOf: dest)) == big1, ".part'tan sürdürülen dosya birebir")
            check(reqs.count == before + 1 && reqs.last! == "bytes=400000-", "Range: bytes=400000- gönderildi")
            check(!exists(dir.appendingPathComponent("r.bin.part")), "tamamlanınca .part kalktı")
        }

        // 7) Sunucu Range'i yok sayıp 200 döner: baştan yazılır.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("n.bin")
            try! big1.prefix(100_000).write(to: dir.appendingPathComponent("n.bin.part"))
            let f = ModelFile(url: url("norange", "big1.bin"), destination: dest, size: Int64(big1.count), sha256: sha1, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            check(err == nil && (try? Data(contentsOf: dest)) == big1, "200 yanıtında baştan başlandı, içerik birebir")
            check(requests("/norange/big1.bin").first! == "bytes=100000-", "yine de Range istendi")
        }

        // 8) Yarıda kopan bağlantı: yeniden deneme Range ile devam eder.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("fl.bin")
            let f = ModelFile(url: url("flaky", "big1.bin"), destination: dest, size: Int64(big1.count), sha256: sha1, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            let reqs = requests("/flaky/big1.bin")
            check(err == nil && (try? Data(contentsOf: dest)) == big1, "kopan indirme yeniden denemeyle tamamlandı")
            print("flaky ranges",reqs)
            check(reqs.count == 2 && reqs[0] == nil && (reqs[1] ?? "").hasPrefix("bytes="), "ikinci istek Range ile devam etti")
        }

        // 9) Özet uyuşmazlığı: hata, hedef yok, bizim .part temizlenir.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("h.bin")
            let f = ModelFile(url: url("f", "big2.bin"), destination: dest, size: Int64(big2.count), sha256: sha1, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            var isHash = false
            if let te = err as? TransferError, case .hashMismatch = te { isHash = true }
            check(isHash, "yanlış SHA hashMismatch verdi: \(err?.localizedDescription ?? "-")")
            check(!exists(dest) && !exists(dir.appendingPathComponent("h.bin.part")), "bozuk indirme hedefe konmadı")
        }

        // 10) 404: yeniden denenmez, Türkçe hata.
        do {
            let dir = freshDir()
            let f = ModelFile(url: url("f", "yok.bin"), destination: dir.appendingPathComponent("y.bin"), size: 10, sha256: nil, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            var code = 0
            if let te = err as? TransferError, case .http(let c, _) = te { code = c }
            check(code == 404, "404 http hatası: \(err?.localizedDescription ?? "-")")
            check(requests("/f/yok.bin").count == 1, "404 yeniden denenmedi")
            check(!exists(dir.appendingPathComponent("y.bin")), "404'te hedef oluşmadı")
        }

        // 11) Yetersiz alan: istek atmadan diskFull.
        do {
            let dir = freshDir()
            let f = ModelFile(url: url("f", "big1.bin"), destination: dir.appendingPathComponent("huge.bin"), size: 1 << 60, sha256: nil, group: "g")
            let before = log().count
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            var full = false
            if let te = err as? TransferError, case .diskFull = te { full = true }
            check(full && log().count == before, "yetersiz alan istekten önce yakalandı: \(err?.localizedDescription ?? "-")")
            check((err?.localizedDescription ?? "").contains("depolama"), "hata Türkçe")
        }

        // 12) Geçersiz liste.
        do {
            let dir = freshDir()
            let f = ModelFile(url: url("f", "big1.bin"), destination: dir.appendingPathComponent("z.bin"), size: 0, sha256: nil, group: "g")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            var bad = false
            if let te = err as? TransferError, case .invalidList = te { bad = true }
            check(bad, "sıfır boyut geçersiz liste hatası")
        }

        // 13) İptal: .part korunur, alttaki istek durur; sonra Range ile sürer.
        do {
            let dir = freshDir()
            let dest = dir.appendingPathComponent("c.bin")
            let part = dir.appendingPathComponent("c.bin.part")
            let f = ModelFile(url: url("slow", "big1.bin"), destination: dest, size: Int64(big1.count), sha256: sha1, group: "g")
            let rec = Recorder()
            let t = Task { try await Transfer.fetch([f]) { rec.add($0, $1, $2) } }
            var waited = 0
            while rec.maxDone < 100_000 && waited < 400 { try? await Task.sleep(nanoseconds: 25_000_000); waited += 1 }
            t.cancel()
            var cancelled = false
            do { try await t.value } catch { cancelled = error is CancellationError }
            let size = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? -1
            check(cancelled, "Task.cancel CancellationError verdi")
            check(size > 0 && size < Int64(big1.count) && !exists(dest), ".part korundu (\(size) bayt), hedef yok")
            try? await Task.sleep(nanoseconds: 300_000_000)
            let size2 = (try? fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? -1
            check(size2 == size, "iptal sonrası alttaki indirme durdu")
            let err = await fail { try await Transfer.fetch([f]) { _, _, _ in } }
            let reqs = requests("/slow/big1.bin")
            check(err == nil && (try? Data(contentsOf: dest)) == big1, "iptalden sonra kalan yerden bitti, birebir")
            check(reqs.count == 2 && reqs[1] == "bytes=\(size)-", "devam isteği bytes=\(size)- ile geldi")
        }

        proc.terminate()
        try? fm.removeItem(at: root)
        if failures == 0 { print("Transfer: tüm kontroller geçti"); exit(0) }
        print("Transfer: \(failures) kontrol başarısız"); exit(1)
    }
}
