# datatocka (iPhone)

datatocka'nın iPhone uygulaması. Açılınca https://datatocka.ru tam ekran gelir (giriş, projeler, model: sitenin tamamı).
Model › Scanner › Scan'e basınca LiDAR kamerası aynı uygulamada, sayfanın üstünde açılır (LiDAR'lı iPhone/iPad, 12 Pro ve sonrası):
Stop → Kaydet (yüklenir, sayfa yeni taramayı gösterir) / Devam / Sil.

Köprü (Sources/Web.swift): sayfa `webkit.messageHandlers.datatocka.postMessage({type:'scan', upload})` gönderir,
uygulama bitince `window`'a `datatocka-scan` olayı (detail.status = saved | cancelled) yollar.
Safari'deki datatocka eski yoldan da açabilir: `lidartarayici://scan?upload=…&return=…`.

Çıktılar:
- `tarama-….ply`: x y z (metre, ARKit dünya ekseni, y yukarı) + r g b, 1 cm voksel
- `tarama-….csv`: işlenen her karenin zamanı, kamera iç parametreleri (fx fy cx cy) ve 4×4 pozu

Hesabın tamamı `Sources/Tarayici.swift` içinde, başındaki açıklamada.

## Derleme
Mac gerekmez. Her push'ta GitHub Actions (macOS) imzasız `LidarTarayici.ipa` üretir.
Actions → son çalışma → Artifacts → `LidarTarayici-ipa`.

## Telefona kurma (Linux)
IPA'yı ücretsiz Apple hesabıyla imzalayıp kuran bir araç gerekir. Örneğin Sideloader (github.com/Dadoum/Sideloader).
Telefonu USB ile bağla (`usbmuxd` kurulu olmalı).
Ardından iPhone'da:
- Ayarlar → Genel → VPN ve Aygıt Yönetimi → geliştiriciye güven
- Ayarlar → Gizlilik ve Güvenlik → Geliştirici Modu → aç

Ücretsiz hesapla kurulum 7 gün geçerli; sonra yeniden kurulur.

## Kullanım
datatocka'da Model › Scanner › Scan → yavaşça yürü. Ekrandaki tel kafes taranan yüzeyleri gösterir. → Stop → Kaydet.
Yükleme düşerse dosyalar telefonda kalır: Tekrar yükle / Paylaş.
