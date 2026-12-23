import Foundation
import CryptoKit

/// İndirilecek tek bir model dosyası. Alan sırası sabittir.
struct ModelFile: Sendable {
    let url: URL
    let destination: URL
    let size: Int64
    let sha256: String?
    let group: String
}

/// Kullanıcıya gösterilebilecek Türkçe hata mesajları.
enum TransferError: Error, LocalizedError {
    case invalidList(String)
    case diskFull(needed: Int64, available: Int64)
    case http(Int, String)
    case badResponse(String)
    case sizeMismatch(name: String, expected: Int64, got: Int64)
    case hashMismatch(String)
    case network(String)
    case fileSystem(String)

    /// Yeniden denemeye değer mi (geçici ağ/sunucu sorunu)?
    var retryable: Bool {
        switch self {
        case .network: return true
        case .http(let code, _): return code == 408 || code == 429 || code >= 500
        default: return false
        }
    }

    var errorDescription: String? {
        func fmt(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        switch self {
        case .invalidList(let m): return "İndirme listesi geçersiz: \(m)"
        case .diskFull(let needed, let available):
            return "Yeterli depolama alanı yok. Gereken: \(fmt(needed)), boş alan: \(fmt(available)). Yer açıp tekrar deneyin; indirilen kısım korunur."
        case .http(let code, let name):
            return "Sunucu \(name) dosyası için hata döndürdü (HTTP \(code))."
        case .badResponse(let m): return "Sunucudan beklenmeyen yanıt alındı: \(m)"
        case .sizeMismatch(let name, let expected, let got):
            return "\(name) beklenen boyutta değil (beklenen \(expected) bayt, gelen \(got) bayt)."
        case .hashMismatch(let name):
            return "\(name) doğrulanamadı: SHA-256 özeti eşleşmiyor. Dosya bozuk olabilir, tekrar indirin."
        case .network(let m): return "Ağ hatası: \(m)"
        case .fileSystem(let m): return "Dosya hatası: \(m)"
        }
    }
}

enum Transfer {
    /// Üst üste başarısız deneme sınırı (ilerleme olursa sayaç sıfırlanır).
    static var maxAttempts = 4
    /// Denemeler arası bekleme tabanı (saniye); 1x, 2x, 4x...
    static var retryBaseDelay: Double = 1.0
    /// Boş alan kontrolünde gereken üstüne eklenen pay.
    static var spaceMargin: Int64 = 32 << 20

    /// Listeyi sırayla indirir. `progress(grup, toplamBayt, genelToplam)`: toplam, zaten kurulu dosyalar dahil kümülatiftir.
    /// Tam dosyalar yeniden kullanılır; yarım indirme `<ad>.part` olarak aynı klasörde kalır ve Range ile sürer.
    /// Kullanıcı verisi silinmez: uyumsuz eski dosya silinmez, `.eski-<zaman>` adıyla yanına taşınır.
    static func fetch(_ files: [ModelFile], progress: @escaping @Sendable (String, Int64, Int64) -> Void) async throws {
        var seen = Set<String>()
        for f in files {
            let name = f.destination.lastPathComponent
            guard f.size > 0 else { throw TransferError.invalidList("\(name) için boyut sıfırdan büyük olmalı") }
            guard f.destination.isFileURL else { throw TransferError.invalidList("\(name) hedefi yerel dosya olmalı") }
            guard let scheme = f.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                throw TransferError.invalidList("\(name) adresi http/https olmalı")
            }
            if let h = f.sha256, normalizedSHA(h) == nil {
                throw TransferError.invalidList("\(name) için SHA-256 değeri geçersiz")
            }
            guard seen.insert(f.destination.standardizedFileURL.path).inserted else {
                throw TransferError.invalidList("\(name) hedefi listede birden fazla")
            }
        }
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        // Count installed and partial files immediately, even when the larger model is last.
        let present = files.map { f -> Int64 in
            if fileSize(f.destination) == f.size { return f.size }
            return min(f.size, fileSize(f.destination.appendingPathExtension("part")) ?? 0)
        }
        var done = present.reduce(0,+)
        if let first = files.first { progress(first.group,done,total) }
        for (i,f) in files.enumerated() {
            try Task.checkCancellation()
            let base = done - present[i]
            let group = f.group
            let size = f.size
            try await ensure(f) { bytes in
                progress(group, base + min(max(bytes, 0), size), total)
            }
            done = base + f.size
            progress(group, done, total)
        }
    }

    // MARK: - Tek dosya

    private static func ensure(_ f: ModelFile, report: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        let dest = f.destination
        let name = dest.lastPathComponent
        let dir = dest.deletingLastPathComponent()
        let part = dir.appendingPathComponent(name + ".part")
        let want = f.sha256.flatMap(normalizedSHA)

        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        catch { throw TransferError.fileSystem("\(dir.lastPathComponent) klasörü oluşturulamadı: \(error.localizedDescription)") }

        // 1) Kurulu dosya: tam ise yeniden kullan (SHA varsa ilk seferde doğrula).
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dest.path, isDirectory: &isDir) {
            if isDir.boolValue { throw TransferError.fileSystem("\(name) bir klasör, dosya bekleniyordu") }
            if fileSize(dest) == f.size {
                guard let want else { report(f.size); return }
                if markerValid(for: dest, sha: want, size: f.size) { report(f.size); return }
                if try sha256Hex(of: dest) == want {
                    writeMarker(for: dest, sha: want, size: f.size)
                    report(f.size)
                    return
                }
            }
            // Boyut ya da özet uyuşmuyor: silmeden kenara al.
            try moveAside(dest)
        }

        // 2) Yarım indirme ve boş alan.
        var existing = fileSize(part) ?? 0
        if existing > f.size {
            try? fm.removeItem(at: part) // kendi geçici dosyamız
            existing = 0
        }
        let needed = f.size - existing + spaceMargin
        if let available = availableSpace(at: dir), available < needed {
            throw TransferError.diskFull(needed: needed, available: available)
        }

        // 3) İndir (kopma/geçici hatada Range ile sürdür).
        var failures = 0
        while true {
            try Task.checkCancellation()
            var offset = fileSize(part) ?? 0
            if offset > f.size { try? fm.removeItem(at: part); offset = 0 }
            if offset == f.size { break }
            report(offset)
            do {
                let job = Job(file: f, part: part, startOffset: offset, onBytes: report)
                try await job.run()
                break
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if let te = error as? TransferError, !te.retryable { throw te }
                if (fileSize(part) ?? 0) > offset { failures = 0 }
                failures += 1
                if failures >= maxAttempts {
                    throw (error as? TransferError) ?? TransferError.network(Job.describe(error))
                }
                let delay = retryBaseDelay * pow(2.0, Double(failures - 1))
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }

        // 4) Doğrula ve yerine koy.
        let got = fileSize(part) ?? 0
        guard got == f.size else {
            try? fm.removeItem(at: part)
            throw TransferError.sizeMismatch(name: name, expected: f.size, got: got)
        }
        if let want {
            if try sha256Hex(of: part) != want {
                try? fm.removeItem(at: part) // bozuk geçici dosya bizim
                throw TransferError.hashMismatch(name)
            }
        }
        if fm.fileExists(atPath: dest.path) { try moveAside(dest) }
        do { try fm.moveItem(at: part, to: dest) }
        catch { throw TransferError.fileSystem("\(name) yerine taşınamadı: \(error.localizedDescription)") }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var d = dest
        try? d.setResourceValues(rv)
        if let want { writeMarker(for: dest, sha: want, size: f.size) }
        report(f.size)
    }

    // MARK: - Yardımcılar

    private static func normalizedSHA(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard t.count == 64, t.allSatisfy({ $0.isHexDigit }) else { return nil }
        return t
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = a[.size] as? NSNumber else { return nil }
        return n.int64Value
    }

    private static func availableSpace(at dir: URL) -> Int64? {
        if let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let c = v.volumeAvailableCapacityForImportantUsage, c > 0 { return c }
        if let a = try? FileManager.default.attributesOfFileSystem(forPath: dir.path),
           let n = a[.systemFreeSize] as? NSNumber { return n.int64Value }
        return nil
    }

    /// Dosyayı silmeden aynı klasörde `<ad>.eski-<zaman>` olarak kenara taşır.
    @discardableResult
    private static func moveAside(_ url: URL) throws -> URL {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        var target = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).eski-\(stamp)")
        var n = 1
        while fm.fileExists(atPath: target.path) {
            target = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).eski-\(stamp)-\(n)")
            n += 1
        }
        do { try fm.moveItem(at: url, to: target) }
        catch { throw TransferError.fileSystem("\(url.lastPathComponent) kenara alınamadı: \(error.localizedDescription)") }
        return target
    }

    // Doğrulama işareti: aynı dosya (özet+boyut+değişiklik zamanı) tekrar hash'lenmez.
    private static func markerURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".sha256ok")
    }

    private static func markerText(for url: URL, sha: String, size: Int64) -> String {
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return "\(sha)|\(size)|\(Int64((m ?? .distantPast).timeIntervalSince1970))"
    }

    private static func markerValid(for url: URL, sha: String, size: Int64) -> Bool {
        guard let s = try? String(contentsOf: markerURL(for: url), encoding: .utf8) else { return false }
        return s == markerText(for: url, sha: sha, size: size)
    }

    private static func writeMarker(for url: URL, sha: String, size: Int64) {
        try? markerText(for: url, sha: sha, size: size).write(to: markerURL(for: url), atomically: true, encoding: .utf8)
    }

    /// 1 MB parçalarla, düşük bellekle SHA-256 (iptale duyarlı).
    private static func sha256Hex(of url: URL) throws -> String {
        let h: FileHandle
        do { h = try FileHandle(forReadingFrom: url) }
        catch { throw TransferError.fileSystem("\(url.lastPathComponent) okunamadı: \(error.localizedDescription)") }
        defer { try? h.close() }
        var hasher = SHA256()
        var finished = false
        while !finished {
            try Task.checkCancellation()
            do {
                try autoreleasepool {
                    guard let d = try h.read(upToCount: 1 << 20), !d.isEmpty else { finished = true; return }
                    hasher.update(data: d)
                }
            } catch {
                throw TransferError.fileSystem("\(url.lastPathComponent) okunamadı: \(error.localizedDescription)")
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Akış indirici (URLSession delegate)

/// Tek bir HTTP denemesi: gövdeyi parça parça doğrudan `.part` dosyasına yazar (bellekte biriktirmez).
private final class Job: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: ModelFile
    private let part: URL
    private let startOffset: Int64
    private let onBytes: @Sendable (Int64) -> Void

    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var continuation: CheckedContinuation<Void, Error>?

    // Yalnız delegate kuyruğunda (seri) kullanılır.
    private var handle: FileHandle?
    private var written: Int64
    private var failure: Error?
    private var lastReport = Date.distantPast

    init(file: ModelFile, part: URL, startOffset: Int64, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.part = part
        self.startOffset = startOffset
        self.onBytes = onBytes
        self.written = startOffset
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                defer { lock.unlock() }
                if cancelled { c.resume(throwing: CancellationError()); return }
                continuation = c
                let cfg = URLSessionConfiguration.ephemeral
                cfg.urlCache = nil
                cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
                cfg.httpCookieStorage = nil
                cfg.httpShouldSetCookies = false
                cfg.waitsForConnectivity = false
                cfg.timeoutIntervalForRequest = 30
                cfg.timeoutIntervalForResource = 7 * 24 * 3600
                let q = OperationQueue()
                q.maxConcurrentOperationCount = 1
                let s = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
                var req = URLRequest(url: file.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                if startOffset > 0 { req.setValue("bytes=\(startOffset)-", forHTTPHeaderField: "Range") }
                let t = s.dataTask(with: req)
                session = s
                task = t
                t.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func cancel() {
        lock.lock()
        cancelled = true
        let t = task
        lock.unlock()
        t?.cancel()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private func finish(_ error: Error?) {
        lock.lock()
        let c = continuation
        continuation = nil
        let s = session
        session = nil
        lock.unlock()
        s?.finishTasksAndInvalidate()
        guard let c else { return }
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    // MARK: Delegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            try accept(response)
            completionHandler(.allow)
        } catch {
            failure = Job.mapIO(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, let h = handle else { return }
        do {
            try h.write(contentsOf: data)
            written += Int64(data.count)
            if written > file.size {
                throw TransferError.sizeMismatch(name: file.destination.lastPathComponent, expected: file.size, got: written)
            }
            let now = Date()
            if written == file.size || now.timeIntervalSince(lastReport) >= 0.1 {
                lastReport = now
                onBytes(written)
            }
        } catch {
            failure = Job.mapIO(error)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        if let f = failure { finish(f); return }
        if let e = error {
            finish(isCancelled ? CancellationError() : TransferError.network(Job.describe(e)))
            return
        }
        if written < file.size {
            finish(TransferError.network("Bağlantı dosya bitmeden kapandı"))
        } else {
            finish(nil)
        }
    }

    // Önbelleğe yazma: URLCache kapalı.
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse,
                    completionHandler: @escaping (CachedURLResponse?) -> Void) {
        completionHandler(nil)
    }

    // MARK: Yanıt doğrulama

    private func accept(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw TransferError.badResponse("HTTP yanıtı değil") }
        let name = file.destination.lastPathComponent
        let len = http.expectedContentLength // bilinmiyorsa -1
        switch http.statusCode {
        case 206:
            guard let cr = http.value(forHTTPHeaderField: "Content-Range"), let r = Job.parseRange(cr),
                  r.start == startOffset, r.total == nil || r.total == file.size else {
                throw TransferError.badResponse("\(name) için Content-Range beklenenle uyuşmuyor")
            }
            if len >= 0 && len != file.size - startOffset {
                throw TransferError.sizeMismatch(name: name, expected: file.size - startOffset, got: len)
            }
            try openPart(at: startOffset)
        case 200:
            // Sunucu Range'i yok saydı (ya da ilk indirme): baştan yaz.
            if len >= 0 && len != file.size {
                throw TransferError.sizeMismatch(name: name, expected: file.size, got: len)
            }
            try openPart(at: 0)
        case 416:
            // Elimizdeki .part sunucuya uymuyor: kendi geçici dosyamızı atıp baştan dene.
            try? FileManager.default.removeItem(at: part)
            throw TransferError.network("Sunucu kısmi indirmeyi kabul etmedi, baştan başlanıyor")
        default:
            throw TransferError.http(http.statusCode, name)
        }
    }

    private func openPart(at offset: Int64) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: part.path) {
            guard fm.createFile(atPath: part.path, contents: nil) else {
                throw TransferError.fileSystem("\(part.lastPathComponent) oluşturulamadı")
            }
        }
        let h = try FileHandle(forUpdating: part)
        try h.truncate(atOffset: UInt64(offset))
        try h.seek(toOffset: UInt64(offset))
        handle = h
        written = offset
    }

    // MARK: Statik yardımcılar

    static func parseRange(_ value: String) -> (start: Int64, total: Int64?)? {
        let s = value.trimmingCharacters(in: .whitespaces)
        guard s.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = s.dropFirst(6)
        let halves = rest.split(separator: "/", maxSplits: 1).map { String($0) }
        guard halves.count == 2 else { return nil }
        let span = halves[0].split(separator: "-").map { String($0) }
        guard span.count == 2, let start = Int64(span[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        return (start, Int64(halves[1].trimmingCharacters(in: .whitespaces)))
    }

    static func mapIO(_ error: Error) -> Error {
        if error is TransferError || error is CancellationError { return error }
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
            return TransferError.fileSystem("Disk doldu, yer açıp tekrar deneyin; indirilen kısım korunur.")
        }
        return TransferError.fileSystem(error.localizedDescription)
    }

    static func describe(_ error: Error) -> String {
        if let t = error as? TransferError { return t.errorDescription ?? "\(t)" }
        guard let u = error as? URLError else { return error.localizedDescription }
        switch u.code {
        case .notConnectedToInternet, .dataNotAllowed: return "İnternet bağlantısı yok."
        case .timedOut: return "Bağlantı zaman aşımına uğradı."
        case .networkConnectionLost: return "Bağlantı kesildi."
        case .cannotFindHost, .dnsLookupFailed: return "Sunucu bulunamadı."
        case .cannotConnectToHost: return "Sunucuya bağlanılamadı."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return "Güvenli bağlantı kurulamadı."
        default: return u.localizedDescription
        }
    }
}
