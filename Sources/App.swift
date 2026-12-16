import SwiftUI
import ARKit
import RealityKit

/// datatocka iPhone uygulaması: datatocka sitesi tam ekran (Web.swift); Model › Scanner › Scan'de LiDAR kamerası
/// sitenin üstünde açılır (TaramaEkrani). Stop → Kaydet (yükle, sayfaya dön) / Sil.
@main
struct DatatockaApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup { KokEkran() }
    }
}

struct KokEkran: View {
    @StateObject private var kopru = Kopru()

    var body: some View {
        WebGorunum(kopru: kopru)
            .background(Color(red: 0.024, green: 0.027, blue: 0.031).ignoresSafeArea())
            .fullScreenCover(item: $kopru.gorev) { g in
                TaramaEkrani(gorev: g) { kaydedildi in kopru.bitti(g, kaydedildi: kaydedildi) }
            }
            .onOpenURL { url in
                // Safari'deki datatocka'dan (lidartarayici://scan?upload=…&return=…): aynı tarama ekranı.
                guard kopru.gorev == nil, let g = Gorev(url) else { return }
                kopru.gorev = g
            }
    }
}

struct Paylasim: Identifiable {
    let id = UUID()
    let dosyalar: [URL]
}

/// Tarama: açılınca kayıt başlar. Stop → Kaydet / Devam / Sil. Kaydet yükler ve kapanır; yükleme düşerse
/// Tekrar yükle / Paylaş / Sil (dosyalar telefonda kalır).
struct TaramaEkrani: View {
    let gorev: Gorev
    let kapat: (_ kaydedildi: Bool) -> Void

    private enum Asama { case tariyor, karar, yukleniyor, hata }

    @StateObject private var t = Tarayici()
    @State private var asama = Asama.tariyor
    @State private var ilerleme = 0.0
    @State private var dosyalar: [URL] = []
    @State private var geo: String?
    @State private var silSor = false
    @State private var paylasim: Paylasim?

    var body: some View {
        ZStack {
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
                ARGorunum(tarayici: t).ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
                Text("Bu cihazda LiDAR yok.").foregroundColor(.white)
            }
            VStack {
                HStack {
                    Button { silOnay() } label: {
                        Image(systemName: "xmark").font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44).background(.ultraThinMaterial, in: Circle())
                    }
                    .disabled(asama == .yukleniyor)
                    Spacer()
                }
                .padding()
                Spacer()
                panel
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            t.basla()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            t.durdur()
        }
        .confirmationDialog("Tarama silinsin mi?", isPresented: $silSor, titleVisibility: .visible) {
            Button("Sil", role: .destructive) { sil() }
            Button("Vazgeç", role: .cancel) {}
        }
        .sheet(item: $paylasim) { p in PaylasSayfasi(ogeler: p.dosyalar) }
    }

    private var panel: some View {
        VStack(spacing: 8) {
            Text("\(t.noktaSayisi) nokta · \(t.kareSayisi) kare · \(t.fotoSayisi) foto")
                .font(.headline).monospacedDigit()
            Text([t.izleme, t.konumYazisi].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote)
            Text(t.durum).font(.footnote).multilineTextAlignment(.center)
            if asama == .yukleniyor { ProgressView(value: ilerleme).frame(maxWidth: 240) }
            HStack(spacing: 12) {
                switch asama {
                case .tariyor:
                    Button("Stop") { t.durdur(); asama = .karar }
                case .karar:
                    Button("Kaydet") { kaydet() }.disabled(t.noktaSayisi == 0)
                    Button("Devam") { t.basla(); asama = .tariyor }
                    Button("Sil", role: .destructive) { silOnay() }
                case .yukleniyor:
                    EmptyView()
                case .hata:
                    Button("Tekrar yükle") { yukle() }
                    Button("Paylaş") { paylasim = Paylasim(dosyalar: dosyalar) }
                    Button("Sil", role: .destructive) { silOnay() }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
        .cornerRadius(16)
        .padding()
    }

    private func silOnay() {
        if t.noktaSayisi == 0 && dosyalar.isEmpty { sil() } else { silSor = true }
    }

    private func sil() {
        t.durdur()
        t.temizle()
        kapat(false)
    }

    private func kaydet() {
        asama = .yukleniyor
        t.kaydet { sonuc in
            switch sonuc {
            case .success(let (d, g)):
                dosyalar = d
                geo = g
                yukle()
            case .failure:
                asama = .karar   // durum satırında hata yazıyor
            }
        }
    }

    private func yukle() {
        asama = .yukleniyor
        ilerleme = 0
        t.durum = "Yükleniyor…"
        Yukleyici.yukle(dosyalar, taramaAni: t.baslamaAni ?? Date(), geo: geo, adres: gorev.yukleme,
                        ilerleme: { ilerleme = $0 }) { sonuc in
            switch sonuc {
            case .success:
                t.temizle()
                kapat(true)
            case .failure(let hata):
                t.durum = "Yüklenemedi: \(hata.localizedDescription) Dosyalar telefonda kaldı."
                asama = .hata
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

    /// Tarama ekranı kapanınca kamera da kapansın.
    static func dismantleUIView(_ v: ARView, coordinator: ()) { v.session.pause() }
}

struct PaylasSayfasi: UIViewControllerRepresentable {
    let ogeler: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: ogeler, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
