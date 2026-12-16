import Foundation
import UIKit

/// datatocka'dan gelen tarama görevi. İki yoldan gelir:
/// - uygulamanın içindeki datatocka sayfası (köprü, Web.swift): yalnız upload; kamera sayfanın üstünde açılır.
/// - Safari'deki datatocka: `lidartarayici://scan?upload=…&return=…`; yüklemeden sonra return sayfası uygulamada açılır.
/// upload: tek kullanımlık anahtarlı yükleme adresi (POST multipart).
struct Gorev: Identifiable {
    let id = UUID()
    let yukleme: URL
    let donus: URL?

    /// Köprüden: yükleme adresi yalnız datatocka sunucusundaysa kabul edilir.
    init?(yukleme: String) {
        guard let y = URL(string: yukleme), y.scheme == "https", y.host == Ayar.adres.host else { return nil }
        self.yukleme = y
        self.donus = nil
    }

    /// Bağlantıyı çözer. Yükleme http(s) olmalı; dönüş adresi yalnız yüklemeyle aynı sunucudaysa kabul edilir
    /// (bağlantıyı başka biri yazdıysa uygulama bizi yabancı bir sayfaya göndermesin).
    init?(_ url: URL) {
        guard url.scheme == "lidartarayici", url.host == "scan",
              let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let y = q.first(where: { $0.name == "upload" })?.value, let yukleme = URL(string: y),
              ["https", "http"].contains(yukleme.scheme ?? ""), yukleme.host != nil
        else { return nil }
        self.yukleme = yukleme
        if let d = q.first(where: { $0.name == "return" })?.value, let donus = URL(string: d),
           donus.scheme == yukleme.scheme, donus.host == yukleme.host {
            self.donus = donus
        } else {
            self.donus = nil
        }
    }
}

enum Yukleyici {
    /// PLY (file) + pozlar CSV (poses) + fotoğraf zip'i (photos) + tarama anı (scanned_at, ISO 8601) tek multipart
    /// istekte. Gövde önce geçici dosyaya yazılır (bulut onlarca MB: bellekte tutulmaz), sonra dosyadan yüklenir.
    /// geo: taramanın yeri (JSON, Tarayici.geoJSON); nil = gönderilmez.
    static func yukle(_ dosyalar: [URL], taramaAni: Date, geo: String?, adres: URL,
                      ilerleme: @escaping (Double) -> Void, bitti: @escaping (Result<Void, Error>) -> Void) {
        do {
            let sinir = "sinir-\(UUID().uuidString)"
            let govde = FileManager.default.temporaryDirectory.appendingPathComponent("yukleme-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: govde.path, contents: nil)
            let h = try FileHandle(forWritingTo: govde)
            func yaz(_ s: String) { h.write(Data(s.utf8)) }

            let iso = ISO8601DateFormatter()
            yaz("--\(sinir)\r\nContent-Disposition: form-data; name=\"scanned_at\"\r\n\r\n\(iso.string(from: taramaAni))\r\n")
            if let geo {
                yaz("--\(sinir)\r\nContent-Disposition: form-data; name=\"geo\"\r\n\r\n\(geo)\r\n")
            }
            for d in dosyalar {
                let ad = d.lastPathComponent
                let alan = ad.hasSuffix("-pozlar.csv") ? "poses" : ad.hasSuffix("-fotolar.zip") ? "photos" : "file"
                yaz("--\(sinir)\r\nContent-Disposition: form-data; name=\"\(alan)\"; filename=\"\(ad)\"\r\n"
                    + "Content-Type: application/octet-stream\r\n\r\n")
                let okur = try FileHandle(forReadingFrom: d)
                while true {
                    let parca = okur.readData(ofLength: 4 << 20)
                    if parca.isEmpty { break }
                    h.write(parca)
                }
                try okur.close()
                yaz("\r\n")
            }
            yaz("--\(sinir)--\r\n")
            try h.close()

            var istek = URLRequest(url: adres)
            istek.httpMethod = "POST"
            istek.setValue("multipart/form-data; boundary=\(sinir)", forHTTPHeaderField: "Content-Type")
            istek.timeoutInterval = 15 * 60

            // Kullanıcı uygulamadan çıkarsa yükleme birkaç dakika daha sürebilsin.
            var arkaPlan = UIBackgroundTaskIdentifier.invalid
            arkaPlan = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(arkaPlan) }

            let izleyici = Izleyici(ilerleme)
            let oturum = URLSession(configuration: .default, delegate: izleyici, delegateQueue: .main)
            let gorev = oturum.uploadTask(with: istek, fromFile: govde) { veri, yanit, hata in
                try? FileManager.default.removeItem(at: govde)
                oturum.finishTasksAndInvalidate()
                DispatchQueue.main.async {
                    defer { UIApplication.shared.endBackgroundTask(arkaPlan) }
                    if let hata { bitti(.failure(hata)); return }
                    let kod = (yanit as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(kod) else {
                        let ileti = veri.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        bitti(.failure(YuklemeHatasi(kod: kod, ileti: String(ileti.prefix(200)))))
                        return
                    }
                    bitti(.success(()))
                }
            }
            gorev.resume()
        } catch {
            bitti(.failure(error))
        }
    }

    private final class Izleyici: NSObject, URLSessionTaskDelegate {
        let ilerleme: (Double) -> Void
        init(_ ilerleme: @escaping (Double) -> Void) { self.ilerleme = ilerleme }
        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            ilerleme(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        }
    }
}

struct YuklemeHatasi: LocalizedError {
    let kod: Int
    let ileti: String
    var errorDescription: String? {
        kod == 401 ? "Anahtarın süresi geçmiş ya da kullanılmış: datatocka'da Scan'e yeniden bas."
                   : "Sunucu \(kod): \(ileti)"
    }
}
