# LiDAR Tarayıcı

LiDAR'lı iPhone/iPad (12 Pro ve sonrası) ile renkli nokta bulutu toplar.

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
Başla → yavaşça yürü. Ekrandaki tel kafes taranan yüzeyleri gösterir. → Durdur → Kaydet → Dosyalar'a kaydet ya da AirDrop.
