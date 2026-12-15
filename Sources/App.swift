import SwiftUI
import ARKit
import RealityKit

@main
struct LidarTarayiciApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup { AnaEkran() }
    }
}

struct Paylasim: Identifiable {
    let id = UUID()
    let dosyalar: [URL]
}

struct AnaEkran: View {
    @StateObject private var t = Tarayici()
    @State private var paylasim: Paylasim?
    /// datatocka'dan açıldıysa: Stop'ta kaydet + yükle + geri dön.
    @State private var gorev: Gorev?
    @State private var yukleniyor = false
    @State private var ilerleme = 0.0
    @State private var bekleyen: [URL] = []
    @State private var bekleyenGeo: String?
    @Environment(\.openURL) private var ac

    var body: some View {
        ZStack(alignment: .bottom) {
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                ARGorunum(tarayici: t).ignoresSafeArea()
            } else {
                Text("Bu cihazda LiDAR yok.").padding()
            }
            VStack(spacing: 8) {
                Text("\(t.noktaSayisi) nokta · \(t.kareSayisi) kare · \(t.fotoSayisi) foto")
                    .font(.headline).monospacedDigit()
                Text([t.izleme, t.konumYazisi].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote)
                Text(t.durum).font(.footnote)
                if yukleniyor { ProgressView(value: ilerleme).frame(maxWidth: 240) }
                if gorev != nil { gorevTuslari } else { serbestTuslar }
            }
            .padding()
            .background(.ultraThinMaterial)
            .cornerRadius(16)
            .padding()
        }
        .sheet(item: $paylasim) { p in PaylasSayfasi(ogeler: p.dosyalar) }
        .onOpenURL { url in
            guard let g = Gorev(url), !yukleniyor else { return }
            // Yeni görev: önceki tarama (varsa) atılır, kayıt hemen başlar.
            t.durdur()
            t.temizle()
            bekleyen = []
            gorev = g
            t.basla()
        }
    }

    /// datatocka görevi: tek tuş Scan / Stop (açılınca kayıt kendiliğinden başlar); Stop → kaydet → yükle → datatocka'ya dön. Yükleme düşerse dosyalar telefonda kalır.
    @ViewBuilder private var gorevTuslari: some View {
        HStack(spacing: 12) {
            if t.calisiyor {
                Button("Stop") { durdurVeYukle() }
            } else if !bekleyen.isEmpty && !yukleniyor {
                Button("Tekrar yükle") { yukle(bekleyen, geo: bekleyenGeo) }
                Button("Paylaş") { paylasim = Paylasim(dosyalar: bekleyen) }
            } else if !yukleniyor && t.noktaSayisi == 0 {
                Button("Scan") { t.basla() }
            }
            Button("Vazgeç", role: .destructive) {
                t.durdur(); t.temizle(); gorev = nil; bekleyen = []
            }
            .disabled(yukleniyor)
        }
        .buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var serbestTuslar: some View {
        HStack(spacing: 12) {
            Button(t.calisiyor ? "Stop" : "Scan") {
                t.calisiyor ? t.durdur() : t.basla()
            }
            Button("Kaydet") {
                t.kaydet { dosyalar, _ in paylasim = Paylasim(dosyalar: dosyalar) }
            }
            .disabled(t.noktaSayisi == 0 || t.calisiyor)
            Button("Sil", role: .destructive) { t.temizle() }
                .disabled(t.calisiyor)
        }
        .buttonStyle(.borderedProminent)
    }

    private func durdurVeYukle() {
        t.durdur()
        guard t.noktaSayisi > 0 else { t.durum = "Nokta yok: tarama boş."; return }
        t.kaydet { dosyalar, geo in
            bekleyen = dosyalar
            bekleyenGeo = geo
            yukle(dosyalar, geo: geo)
        }
    }

    private func yukle(_ dosyalar: [URL], geo: String?) {
        guard let g = gorev else { return }
        yukleniyor = true
        ilerleme = 0
        t.durum = "Yükleniyor…"
        Yukleyici.yukle(dosyalar, taramaAni: t.baslamaAni ?? Date(), geo: geo, adres: g.yukleme,
                        ilerleme: { ilerleme = $0 }) { sonuc in
            yukleniyor = false
            switch sonuc {
            case .success:
                t.durum = "Yüklendi: \(dosyalar[0].lastPathComponent)"
                bekleyen = []
                gorev = nil
                t.temizle()
                if let d = g.donus { ac(d) }
            case .failure(let hata):
                t.durum = "Yüklenemedi: \(hata.localizedDescription) Dosyalar telefonda kaldı."
            }
        }
    }
}

struct ARGorunum: UIViewRepresentable {
    let tarayici: Tarayici

    func makeUIView(context: Context) -> ARView {
        let v = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        v.session.delegate = tarayici
        v.session.delegateQueue = tarayici.kuyruk
        let c = ARWorldTrackingConfiguration()
        // .gravityAndHeading oturumu açılır açılmaz durduruyordu (2026-12-15, iPhone 12 Pro): kuzey CoreMotion'dan (Tarayici).
        c.worldAlignment = .gravity
        c.frameSemantics.insert(.sceneDepth)
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            // Taranan yüzeyler ekranda tel kafes olarak görünür: nereyi taradığını görürsün.
            c.sceneReconstruction = .mesh
            v.debugOptions.insert(.showSceneUnderstanding)
        }
        v.session.run(c)
        return v
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct PaylasSayfasi: UIViewControllerRepresentable {
    let ogeler: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: ogeler, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
