import Foundation
import ARKit
import CoreImage
import ImageIO
import simd
import CoreLocation
import CoreMotion

/// LiDAR derinlik haritasını dünya koordinatlarında renkli noktalara çevirir ve biriktirir.
///
/// Matematik (her derinlik pikseli için):
///   1. Derinlik pikseli (u, v) → kamera görüntüsü pikseli: u_c = (u + 0.5)·W/w, v_c = (v + 0.5)·H/h
///   2. İğne deliği modeli, K = [fx 0 cx; 0 fy cy; 0 0 1]:
///        x = (u_c − cx)/fx · d,  y = (v_c − cy)/fy · d,  z = d
///      (görüntü ekseni: x sağ, y aşağı, z ileri)
///   3. ARKit kamera ekseni (x sağ, y yukarı, z geri): P_k = (x, −y, −d)
///   4. Dünya: P_d = T · P_k   (T = frame.camera.transform, 4×4)
///   5. Renk: görüntü YCbCr 4:2:0 tam aralık, BT.601:
///        R = Y + 1.402·Cr,  G = Y − 0.344136·Cb − 0.714136·Cr,  B = Y + 1.772·Cb   (Cb, Cr −128 kaydırılmış)
///   6. Aynı 1 cm küpe (voksel) düşen ikinci nokta atılır: bulut şişmez, yoğunluk eşit kalır.
///
/// Fotoğraf: son fotoğraftan bu yana 0,5 m yol ya da 20° dönüş olunca kamera görüntüsü JPEG olarak saklanır
/// (sensör yönünde, döndürülmeden). Konumu ve yönü noktalarla aynı eksende: T (kamera → dünya) ve K yanında yazılır,
/// web modelde fotoğrafı çekildiği yere koyar. Kaydet'te hepsi `<ad>-fotolar.zip` (fotolar.json + foto-NNNN.jpg).
///
/// Yer: tarama sürerken GPS dinlenir; en doğru ölçüm, geldiği an telefonun tarama eksenindeki yeriyle (anchor)
/// birlikte saklanır. Yön: ARKit `.gravity` (y yukarı, yatay yön rastgele). Kuzey CoreMotion'dan (xTrueNorthZVertical):
/// her karede telefonun bakış yönü (−z) iki eksende de alınır,
///   A = gerçek kuzeyden saat yönünde açı (CoreMotion: x kuzey, y batı → doğu = −y),  A = atan2(doğu, kuzey)
///   a = ARKit'te aynı açı, eksen x doğu, −z kuzey sayılırsa:                         a = atan2(f.x, −f.z)
///   yaw = a − A   (dosyayı +y çevresinde yaw kadar döndürünce +x doğu, −z kuzey olur)
/// Bakış dikeye yakınsa (|eğim| > 50°) kare atlanır; yaw'lar dairesel ortalanır. Yüklemede `geo`:
/// {"lat","lon","alt","acc","anchor":[x,y,z],"north":false,"yaw":rad,"source":"gps"}.
final class Tarayici: NSObject, ObservableObject, ARSessionDelegate, CLLocationManagerDelegate {
    @Published var noktaSayisi = 0
    @Published var kareSayisi = 0
    @Published var fotoSayisi = 0
    @Published var calisiyor = false
    @Published var durum = "Scan'e bas, yavaşça yürü."
    @Published var izleme = ""
    /// GPS durumu ("GPS ±8 m" / "GPS yok").
    @Published var konumYazisi = ""
    /// İlk Başla anı: yüklemede taramanın tarihi.
    private(set) var baslamaAni: Date?

    /// ARKit karelerinin işlendiği sıra. Aşağıdaki özel alanlara sadece bu kuyruktan dokunulur.
    let kuyruk = DispatchQueue(label: "tarayici", qos: .userInitiated)

    // Ayarlar
    private let voksel: Float = 0.01          // 1 cm
    private let enAzDerinlik: Float = 0.15    // m
    private let enCokDerinlik: Float = 5.0    // m, iPhone LiDAR menzili
    private let enAzGuven = 2                 // ARConfidenceLevel.high
    private let enCokNokta = 5_000_000
    private let enAzAralik: TimeInterval = 0.2
    private let enAzYol: Float = 0.03         // m
    private let enAzAci: Float = 3 * .pi / 180
    private let fotoYol: Float = 0.5          // m
    private let fotoAci: Float = 20 * .pi / 180
    private let fotoKalite: Float = 0.6       // JPEG

    // Kuyruk durumu
    private var kayitAcik = false
    private var xyz: [SIMD3<Float>] = []
    private var rgb: [SIMD3<UInt8>] = []
    private var dolu = Set<Int64>()
    private var pozlar: [String] = []
    private var sonPoz: simd_float4x4?
    private var sonZaman: TimeInterval = 0
    private var sonFotoPoz: simd_float4x4?
    /// Fotoğrafların bekletildiği geçici klasör (Kaydet'te zip'lenir).
    private var fotoKlasoru: URL?
    private var fotolar: [[String: Any]] = []
    private let ciBaglam = CIContext()
    /// Son karenin kamera yeri (dünya ekseni) ve şimdiye kadarki en doğru GPS ölçümü + o anki kamera yeri.
    private var sonKamera: SIMD3<Float>?
    private var enIyiKonum: (konum: CLLocation, anchor: SIMD3<Float>)?
    private let konumYoneticisi = CLLocationManager()
    private let hareket = CMMotionManager()
    /// yaw dairesel ortalaması: Σsin, Σcos, örnek sayısı (kuyrukta).
    private var yawSin = 0.0, yawCos = 0.0, yawSayi = 0

    override init() {
        super.init()
        konumYoneticisi.delegate = self
        konumYoneticisi.desiredAccuracy = kCLLocationAccuracyBest
    }

    // MARK: Düğmeler (ana iş parçacığı)

    func basla() {
        if baslamaAni == nil { baslamaAni = Date() }
        calisiyor = true
        durum = "Taranıyor…"
        kuyruk.async { self.kayitAcik = true; self.sonPoz = nil; self.sonFotoPoz = nil }
        if konumYoneticisi.authorizationStatus == .notDetermined { konumYoneticisi.requestWhenInUseAuthorization() }
        konumYoneticisi.startUpdatingLocation()
        if CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical), !hareket.isDeviceMotionActive {
            hareket.deviceMotionUpdateInterval = 1.0 / 30
            hareket.startDeviceMotionUpdates(using: .xTrueNorthZVertical)
        }
    }

    func durdur() {
        calisiyor = false
        durum = "Durdu."
        kuyruk.async { self.kayitAcik = false }
        konumYoneticisi.stopUpdatingLocation()
        hareket.stopDeviceMotionUpdates()
    }

    func temizle() {
        baslamaAni = nil
        kuyruk.async {
            self.xyz.removeAll(); self.rgb.removeAll(); self.dolu.removeAll()
            self.pozlar.removeAll(); self.sonPoz = nil
            self.enIyiKonum = nil
            self.yawSin = 0; self.yawCos = 0; self.yawSayi = 0
            self.fotolariSil()
            DispatchQueue.main.async {
                self.noktaSayisi = 0; self.kareSayisi = 0; self.durum = "Silindi."; self.konumYazisi = ""
            }
        }
    }

    /// tamam: dosyalar + yükleme için geo JSON'u (GPS ölçümü yoksa nil), ya da yazma hatası.
    func kaydet(tamam: @escaping (Result<([URL], String?), Error>) -> Void) {
        durum = "Kaydediliyor…"
        kuyruk.async {
            do {
                let dosyalar = try self.dosyalaraYaz()
                let geo = self.geoJSON()
                DispatchQueue.main.async {
                    self.durum = "Kaydedildi: \(dosyalar[0].lastPathComponent)"
                    tamam(.success((dosyalar, geo)))
                }
            } catch {
                DispatchQueue.main.async {
                    self.durum = "Hata: \(error.localizedDescription)"
                    tamam(.failure(error))
                }
            }
        }
    }

    // MARK: ARSessionDelegate (kuyrukta)

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async { self.durum = "ARKit hatası: \(error.localizedDescription)" }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        DispatchQueue.main.async { self.izleme = "Kesildi (kamera başka yerde)" }
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let yazi: String
        switch camera.trackingState {
        case .normal: yazi = "İzleme iyi"
        case .notAvailable: yazi = "İzleme yok"
        case .limited(let neden):
            switch neden {
            case .excessiveMotion: yazi = "Çok hızlı, yavaşla"
            case .insufficientFeatures: yazi = "Doku az, başka yöne çevir"
            case .initializing: yazi = "Başlıyor…"
            case .relocalizing: yazi = "Yer buluyor…"
            @unknown default: yazi = "İzleme sınırlı"
            }
        }
        DispatchQueue.main.async { self.izleme = yazi }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let c = frame.camera.transform.columns.3
        sonKamera = SIMD3(c.x, c.y, c.z)
        if kayitAcik, case .normal = frame.camera.trackingState { yawOrnekle(frame.camera.transform) }
        guard kayitAcik, xyz.count < enCokNokta else { return }
        guard case .normal = frame.camera.trackingState else { return }
        let T = frame.camera.transform
        guard frame.timestamp - sonZaman >= enAzAralik, yeterinceOynadi(T) else { return }
        guard let derinlik = frame.sceneDepth, let guven = derinlik.confidenceMap else { return }

        isle(derinlik: derinlik.depthMap, guven: guven, goruntu: frame.capturedImage,
             K: frame.camera.intrinsics, T: T)
        sonPoz = T
        sonZaman = frame.timestamp
        pozlar.append(pozSatiri(frame))
        if oynadi(T, sonFotoPoz, yol: fotoYol, aci: fotoAci) { fotoCek(frame) }

        let n = xyz.count, k = pozlar.count, f = fotolar.count
        DispatchQueue.main.async { self.noktaSayisi = n; self.kareSayisi = k; self.fotoSayisi = f }
    }

    // MARK: Konum

    /// Kuyrukta: bu karenin yaw örneği (CoreMotion'un son ölçümüyle).
    private func yawOrnekle(_ T: simd_float4x4) {
        guard let q = hareket.deviceMotion?.attitude.quaternion else { return }
        // Cihaz −z (arka kamera yönü) referans eksende: v_ref = q · v · q⁻¹
        let qq = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
        let f = qq.act(SIMD3<Double>(0, 0, -1))
        guard abs(f.z) < 0.77 else { return }
        let A = atan2(-f.y, f.x)
        let g = -SIMD3<Double>(Double(T.columns.2.x), Double(T.columns.2.y), Double(T.columns.2.z))
        guard abs(g.y) < 0.77 else { return }
        let a = atan2(g.x, -g.z)
        yawSin += sin(a - A); yawCos += cos(a - A); yawSayi += 1
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let k = locations.last, k.horizontalAccuracy >= 0, abs(k.timestamp.timeIntervalSinceNow) < 10 else { return }
        kuyruk.async {
            guard self.kayitAcik, let anchor = self.sonKamera else { return }
            if let e = self.enIyiKonum, e.konum.horizontalAccuracy <= k.horizontalAccuracy { return }
            self.enIyiKonum = (k, anchor)
            let yazi = String(format: "GPS ±%.0f m", k.horizontalAccuracy)
            DispatchQueue.main.async { self.konumYazisi = yazi }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        DispatchQueue.main.async { if self.konumYazisi.isEmpty { self.konumYazisi = "GPS yok" } }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .denied, .restricted: DispatchQueue.main.async { self.konumYazisi = "Konum izni yok: tarama proje noktasına konur" }
        case .authorizedWhenInUse, .authorizedAlways: if calisiyor { manager.startUpdatingLocation() }
        default: break
        }
    }

    /// Kuyrukta: en doğru GPS ölçümü → geo JSON (yoksa nil).
    private func geoJSON() -> String? {
        guard let e = enIyiKonum else { return nil }
        var geo: [String: Any] = [
            "lat": e.konum.coordinate.latitude, "lon": e.konum.coordinate.longitude,
            "acc": e.konum.horizontalAccuracy,
            "anchor": [Double(e.anchor.x), Double(e.anchor.y), Double(e.anchor.z)],
            "north": false, "source": "gps",
        ]
        if yawSayi >= 10 { geo["yaw"] = atan2(yawSin, yawCos) }
        if e.konum.verticalAccuracy >= 0 { geo["alt"] = e.konum.altitude }
        guard let veri = try? JSONSerialization.data(withJSONObject: geo) else { return nil }
        return String(data: veri, encoding: .utf8)
    }

    // MARK: Hesap

    /// Son işlenen kareden bu yana en az 3 cm yol ya da 3° dönüş var mı?
    private func yeterinceOynadi(_ T: simd_float4x4) -> Bool {
        oynadi(T, sonPoz, yol: enAzYol, aci: enAzAci)
    }

    /// S pozundan bu yana `yol` metreden fazla yer değişimi ya da `aci` radyandan fazla dönüş var mı (S yoksa evet)?
    /// Dönüş açısı: R = R₀ᵀ·R₁,  θ = arccos((iz(R) − 1) / 2)
    private func oynadi(_ T: simd_float4x4, _ S: simd_float4x4?, yol enAzYol: Float, aci enAzAci: Float) -> Bool {
        guard let S else { return true }
        let yol = simd_distance(SIMD3(T.columns.3.x, T.columns.3.y, T.columns.3.z),
                                SIMD3(S.columns.3.x, S.columns.3.y, S.columns.3.z))
        let R1 = simd_float3x3(SIMD3(T.columns.0.x, T.columns.0.y, T.columns.0.z),
                               SIMD3(T.columns.1.x, T.columns.1.y, T.columns.1.z),
                               SIMD3(T.columns.2.x, T.columns.2.y, T.columns.2.z))
        let R0 = simd_float3x3(SIMD3(S.columns.0.x, S.columns.0.y, S.columns.0.z),
                               SIMD3(S.columns.1.x, S.columns.1.y, S.columns.1.z),
                               SIMD3(S.columns.2.x, S.columns.2.y, S.columns.2.z))
        let R = R0.transpose * R1
        let iz = R[0][0] + R[1][1] + R[2][2]
        let aci = acos(max(-1, min(1, (iz - 1) / 2)))
        return yol > enAzYol || aci > enAzAci
    }

    private func vokselAnahtari(_ p: SIMD3<Float>) -> Int64 {
        let ofset: Int64 = 1 << 20   // ±10 km'ye kadar 1 cm küp
        let i = Int64((p.x / voksel).rounded(.down)) + ofset
        let j = Int64((p.y / voksel).rounded(.down)) + ofset
        let k = Int64((p.z / voksel).rounded(.down)) + ofset
        return (i << 42) | (j << 21) | k
    }

    private func isle(derinlik: CVPixelBuffer, guven: CVPixelBuffer, goruntu: CVPixelBuffer,
                      K: simd_float3x3, T: simd_float4x4) {
        CVPixelBufferLockBaseAddress(derinlik, .readOnly)
        CVPixelBufferLockBaseAddress(guven, .readOnly)
        CVPixelBufferLockBaseAddress(goruntu, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(derinlik, .readOnly)
            CVPixelBufferUnlockBaseAddress(guven, .readOnly)
            CVPixelBufferUnlockBaseAddress(goruntu, .readOnly)
        }
        guard CVPixelBufferGetPlaneCount(goruntu) >= 2,
              let dTaban = CVPixelBufferGetBaseAddress(derinlik),
              let gTaban = CVPixelBufferGetBaseAddress(guven),
              let yTaban = CVPixelBufferGetBaseAddressOfPlane(goruntu, 0),
              let cTaban = CVPixelBufferGetBaseAddressOfPlane(goruntu, 1) else { return }

        let w = CVPixelBufferGetWidth(derinlik), h = CVPixelBufferGetHeight(derinlik)
        let dSatir = CVPixelBufferGetBytesPerRow(derinlik)
        let gSatir = CVPixelBufferGetBytesPerRow(guven)
        let W = CVPixelBufferGetWidthOfPlane(goruntu, 0), H = CVPixelBufferGetHeightOfPlane(goruntu, 0)
        let ySatir = CVPixelBufferGetBytesPerRowOfPlane(goruntu, 0)
        let cSatir = CVPixelBufferGetBytesPerRowOfPlane(goruntu, 1)
        let Y = yTaban.assumingMemoryBound(to: UInt8.self)
        let C = cTaban.assumingMemoryBound(to: UInt8.self)

        // simd matrisleri sütun öncelikli: K[sütun][satır]
        let fx = K[0][0], fy = K[1][1], cx = K[2][0], cy = K[2][1]
        let sx = Float(W) / Float(w), sy = Float(H) / Float(h)

        for v in 0..<h {
            let dS = (dTaban + v * dSatir).assumingMemoryBound(to: Float32.self)
            let gS = (gTaban + v * gSatir).assumingMemoryBound(to: UInt8.self)
            for u in 0..<w {
                if Int(gS[u]) < enAzGuven { continue }
                let d = dS[u]
                if !(d > enAzDerinlik && d < enCokDerinlik) { continue }

                let uc = (Float(u) + 0.5) * sx
                let vc = (Float(v) + 0.5) * sy
                let x = (uc - cx) / fx * d
                let y = (vc - cy) / fy * d
                let pd = T * SIMD4<Float>(x, -y, -d, 1)
                let p = SIMD3(pd.x, pd.y, pd.z)

                guard dolu.insert(vokselAnahtari(p)).inserted else { continue }

                let px = min(W - 1, Int(uc)), py = min(H - 1, Int(vc))
                let yy = Float(Y[py * ySatir + px])
                let ci = (py / 2) * cSatir + (px / 2) * 2
                let cb = Float(C[ci]) - 128, cr = Float(C[ci + 1]) - 128
                let r = yy + 1.402 * cr
                let g = yy - 0.344136 * cb - 0.714136 * cr
                let b = yy + 1.772 * cb
                xyz.append(p)
                rgb.append(SIMD3(bayt(r), bayt(g), bayt(b)))
            }
        }
    }

    private func bayt(_ x: Float) -> UInt8 { UInt8(max(0, min(255, x.rounded()))) }

    /// zaman, fx, fy, cx, cy, genişlik, yükseklik, T (16 sayı, sütun sütun)
    private func pozSatiri(_ f: ARFrame) -> String {
        let K = f.camera.intrinsics, T = f.camera.transform
        var a: [String] = [String(format: "%.6f", f.timestamp)]
        a += [K[0][0], K[1][1], K[2][0], K[2][1]].map { String(format: "%.4f", $0) }
        a += [String(Int(f.camera.imageResolution.width)), String(Int(f.camera.imageResolution.height))]
        for c in 0..<4 { for r in 0..<4 { a.append(String(format: "%.6f", T[c][r])) } }
        return a.joined(separator: ",")
    }

    // MARK: Fotoğraf (kuyrukta)

    private func fotoCek(_ f: ARFrame) {
        do {
            if fotoKlasoru == nil {
                let k = FileManager.default.temporaryDirectory.appendingPathComponent("fotolar-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: k, withIntermediateDirectories: true)
                fotoKlasoru = k
            }
            guard let k = fotoKlasoru, let renk = CGColorSpace(name: CGColorSpace.sRGB),
                  let jpeg = ciBaglam.jpegRepresentation(
                    of: CIImage(cvPixelBuffer: f.capturedImage), colorSpace: renk,
                    options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): fotoKalite])
            else { return }
            let ad = String(format: "foto-%04d.jpg", fotolar.count + 1)
            try jpeg.write(to: k.appendingPathComponent(ad))
            let K = f.camera.intrinsics, T = f.camera.transform
            var t: [Double] = []
            for c in 0..<4 { for r in 0..<4 { t.append(Double(T[c][r])) } }
            fotolar.append([
                "dosya": ad, "zaman": f.timestamp,
                "fx": Double(K[0][0]), "fy": Double(K[1][1]), "cx": Double(K[2][0]), "cy": Double(K[2][1]),
                "genislik": Int(f.camera.imageResolution.width), "yukseklik": Int(f.camera.imageResolution.height),
                "T": t,
            ])
            sonFotoPoz = T
        } catch {
            DispatchQueue.main.async { self.durum = "Fotoğraf yazılamadı: \(error.localizedDescription)" }
        }
    }

    private func fotolariSil() {
        if let k = fotoKlasoru { try? FileManager.default.removeItem(at: k) }
        fotoKlasoru = nil
        fotolar.removeAll()
        sonFotoPoz = nil
        DispatchQueue.main.async { self.fotoSayisi = 0 }
    }

    /// fotolar.json + JPEG'ler → `hedef` zip (NSFileCoordinator .forUploading klasörü zip'ler).
    private func fotolariZiple(_ hedef: URL) throws {
        guard let k = fotoKlasoru else { return }
        let dizin: [String: Any] = [
            "surum": 1,
            "eksen": "ARKit dunya: y yukari, metre; T kamera -> dunya, sutun sutun; kamera: x sag, y yukari, z geri",
            "fotolar": fotolar,
        ]
        try JSONSerialization.data(withJSONObject: dizin, options: [.prettyPrinted])
            .write(to: k.appendingPathComponent("fotolar.json"))
        var hata: NSError?
        var icHata: Error?
        NSFileCoordinator().coordinate(readingItemAt: k, options: .forUploading, error: &hata) { zip in
            do {
                try? FileManager.default.removeItem(at: hedef)
                try FileManager.default.copyItem(at: zip, to: hedef)
            } catch { icHata = error }
        }
        if let hata { throw hata }
        if let icHata { throw icHata }
    }

    // MARK: Dosya

    private func dosyalaraYaz() throws -> [URL] {
        let klasor = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let bicim = DateFormatter()
        bicim.locale = Locale(identifier: "en_US_POSIX")
        bicim.dateFormat = "yyyyMMdd-HHmmss"
        let ad = "tarama-" + bicim.string(from: Date())

        // PLY, ikili little-endian: x y z (float, metre) + r g b (uchar)
        let n = xyz.count
        let baslik = """
        ply
        format binary_little_endian 1.0
        comment iPhone LiDAR / ARKit dunya ekseni: y yukari, metre, voksel \(voksel) m
        element vertex \(n)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
        var veri = Data(baslik.utf8)
        veri.reserveCapacity(veri.count + n * 15)
        var tampon = [UInt8](repeating: 0, count: 15)
        for i in 0..<n {
            let p = xyz[i], c = rgb[i]
            for (k, deger) in [p.x, p.y, p.z].enumerated() {
                let b = deger.bitPattern
                tampon[k * 4] = UInt8(truncatingIfNeeded: b)
                tampon[k * 4 + 1] = UInt8(truncatingIfNeeded: b >> 8)
                tampon[k * 4 + 2] = UInt8(truncatingIfNeeded: b >> 16)
                tampon[k * 4 + 3] = UInt8(truncatingIfNeeded: b >> 24)
            }
            tampon[12] = c.x; tampon[13] = c.y; tampon[14] = c.z
            veri.append(contentsOf: tampon)
        }
        let ply = klasor.appendingPathComponent(ad + ".ply")
        try veri.write(to: ply)

        let csv = klasor.appendingPathComponent(ad + "-pozlar.csv")
        var satirlar = ["zaman,fx,fy,cx,cy,genislik,yukseklik,"
                        + (0..<16).map { "T_s\($0 / 4)r\($0 % 4)" }.joined(separator: ",")]
        satirlar += pozlar
        try satirlar.joined(separator: "\n").write(to: csv, atomically: true, encoding: .utf8)

        guard !fotolar.isEmpty else { return [ply, csv] }
        let zip = klasor.appendingPathComponent(ad + "-fotolar.zip")
        try fotolariZiple(zip)
        return [ply, csv, zip]
    }
}
