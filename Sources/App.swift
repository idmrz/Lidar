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
                Text(t.izleme).font(.footnote)
                Text(t.durum).font(.footnote)
                HStack(spacing: 12) {
                    Button(t.calisiyor ? "Durdur" : "Başla") {
                        t.calisiyor ? t.durdur() : t.basla()
                    }
                    Button("Kaydet") {
                        t.kaydet { dosyalar in paylasim = Paylasim(dosyalar: dosyalar) }
                    }
                    .disabled(t.noktaSayisi == 0 || t.calisiyor)
                    Button("Sil", role: .destructive) { t.temizle() }
                        .disabled(t.calisiyor)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
            .background(.ultraThinMaterial)
            .cornerRadius(16)
            .padding()
        }
        .sheet(item: $paylasim) { p in PaylasSayfasi(ogeler: p.dosyalar) }
    }
}

struct ARGorunum: UIViewRepresentable {
    let tarayici: Tarayici

    func makeUIView(context: Context) -> ARView {
        let v = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        v.session.delegate = tarayici
        v.session.delegateQueue = tarayici.kuyruk
        let c = ARWorldTrackingConfiguration()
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
