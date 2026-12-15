"""Taramadan zemin, tavan ve duvar düzlemlerini bulur; oda ölçülerini çıkarır.

Saf Python (numpy yok); her adım açık. Varsayımlar ve gerekçeleri:
  - ARKit dünya ekseninde y yukarı (worldAlignment = .gravity), yani zemin/tavan y = sabit'e yakın,
    duvarlar düşey. Bunu varsaymıyoruz, ölçüp eğimi raporluyoruz.
  - Duvarlar birbirine dik (dikdörtgen oda). Duvarlar ayrı ayrı oturtuluyor ve aralarındaki açı raporlanıyor.

Kullanım: python3 oda_duzlem.py tarama.ply [cikti.json]
"""
import json
import math
import struct
import sys
from collections import Counter

ADIM = 10          # her 10. noktayı al (2.5 M → 250 k), hesap hızlı kalsın
BANT = 0.03        # bir düzleme ait sayılacak nokta: düzleme ≤ 3 cm


def oku(yol):
    veri = open(yol, "rb").read()
    bas = veri.index(b"end_header\n") + len(b"end_header\n")
    n = int(veri.split(b"element vertex ")[1].split(b"\n")[0])
    p = []
    for k, (x, y, z, _r, _g, _b) in enumerate(struct.iter_unpack("<fffBBB", veri[bas:bas + n * 15])):
        if k % ADIM == 0:
            p.append((x, y, z))
    return n, p


def tepe(degerler, kova, alt=None, ust=None):
    """1B histogramda en kalabalık kovanın merkezi ve sayısı."""
    h = Counter(math.floor(v / kova) for v in degerler
                if (alt is None or v >= alt) and (ust is None or v <= ust))
    i, sayi = h.most_common(1)[0]
    return (i + 0.5) * kova, sayi


def coz3(A, b):
    """3×3 doğrusal sistem, Cramer kuralı."""
    def det(M):
        return (M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1])
                - M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0])
                + M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0]))
    D = det(A)
    sonuc = []
    for j in range(3):
        M = [row[:] for row in A]
        for i in range(3):
            M[i][j] = b[i]
        sonuc.append(det(M) / D)
    return sonuc


def yatay_duzlem(p, y0):
    """y ≈ y0 bandındaki noktalara y = a·x + b·z + c en küçük kareler.
    Normal denklemler: [Σxx Σxz Σx; Σxz Σzz Σz; Σx Σz n] [a b c]ᵀ = [Σxy Σzy Σy]ᵀ"""
    q = [t for t in p if abs(t[1] - y0) <= BANT]
    for _ in range(2):  # oturt, bandı yeni düzleme göre yeniden seç
        Sxx = sum(x * x for x, _, _ in q); Szz = sum(z * z for _, _, z in q)
        Sxz = sum(x * z for x, _, z in q); Sx = sum(x for x, _, _ in q); Sz = sum(z for _, _, z in q)
        Sxy = sum(x * y for x, y, _ in q); Szy = sum(z * y for _, y, z in q); Sy = sum(y for _, y, _ in q)
        a, b, c = coz3([[Sxx, Sxz, Sx], [Sxz, Szz, Sz], [Sx, Sz, len(q)]], [Sxy, Szy, Sy])
        q = [t for t in p if abs(t[1] - (a * t[0] + b * t[2] + c)) <= BANT]
    art = [t[1] - (a * t[0] + b * t[2] + c) for t in q]
    rms = math.sqrt(sum(e * e for e in art) / len(art))
    egim = math.degrees(math.atan(math.hypot(a, b)))
    return {"a": a, "b": b, "c": c, "nokta": len(q), "rms_mm": rms * 1000, "egim_derece": egim}


def keskinlik(uv, kova=0.02):
    """Histogramın kareler toplamı: noktalar az sayıda kovada toplandıkça büyür."""
    h = Counter(math.floor(v / kova) for v in uv)
    return sum(c * c for c in h.values())


def duvar_yonu(xz):
    """Dikdörtgen odada duvarlar iki dik yönde. θ açısıyla döndürünce duvar noktaları
    tek kovalarda toplanır: u = x·cosθ + z·sinθ ve v = −x·sinθ + z·cosθ histogramları en keskin olur."""
    def skor(t):
        c, s = math.cos(t), math.sin(t)
        return (keskinlik([x * c + z * s for x, z in xz])
                + keskinlik([-x * s + z * c for x, z in xz]))
    en = max((math.radians(d / 2) for d in range(0, 180)), key=skor)          # 0.5° adım
    en = max((en + math.radians(d / 20) for d in range(-10, 11)), key=skor)    # 0.05° adım
    return en


def cizgi_oturt(nokta2):
    """2B en küçük kareler doğru (toplam en küçük kareler, PCA): normal = kovaryansın küçük öz vektörü."""
    n = len(nokta2)
    mx = sum(x for x, _ in nokta2) / n; mz = sum(z for _, z in nokta2) / n
    cxx = sum((x - mx) ** 2 for x, _ in nokta2) / n
    czz = sum((z - mz) ** 2 for _, z in nokta2) / n
    cxz = sum((x - mx) * (z - mz) for x, z in nokta2) / n
    # 2×2 simetrik matrisin öz değerleri: λ = (cxx+czz)/2 ± sqrt(((cxx−czz)/2)² + cxz²)
    m = (cxx + czz) / 2; r = math.sqrt(((cxx - czz) / 2) ** 2 + cxz ** 2)
    lk = m - r                                   # küçük öz değer = normal yönündeki varyans
    # (C − λI) n = 0 → n = (cxz, lk − cxx) ya da (lk − czz, cxz)
    nx, nz = (cxz, lk - cxx) if abs(cxz) + abs(lk - cxx) > 1e-12 else (1.0, 0.0)
    L = math.hypot(nx, nz); nx, nz = nx / L, nz / L
    d = nx * mx + nz * mz                         # doğru: nx·x + nz·z = d
    return nx, nz, d, math.sqrt(max(lk, 0.0))


TAM_BOY = 0.90     # duvar: yükseklik dilimlerinin ≥ %90'ında nokta var (yerden tavana)
EN_AZ = 500        # 4 cm kovada en az nokta (gürültü kovası duvar sayılmasın)


def duvarlar(p, zemin_y, tavan_y, aci):
    """Duvar = odanın her iki ucunda, en dıştaki TAM BOY yüzey.
    Gerekçe: duvar yerden tavana uzanır. Daha dışarıda kalan ama tam boy olmayan noktalar
    kapı (yan oda) ya da pencere boşluğudur; mobilya ise duvarın içinde kalır."""
    c, s = math.cos(aci), math.sin(aci)
    H = tavan_y - zemin_y
    dilim_sayisi = math.ceil(H / 0.1)
    ic = [(x, y, z) for x, y, z in p if zemin_y + 0.05 < y < tavan_y - 0.05]
    sonuc = []
    for eksen, f in (("u", lambda x, z: x * c + z * s), ("v", lambda x, z: -x * s + z * c)):
        kova = 0.04
        sayi, dilimler = Counter(), {}
        for x, y, z in ic:
            i = math.floor(f(x, z) / kova)
            sayi[i] += 1
            dilimler.setdefault(i, set()).add(math.floor((y - zemin_y) / 0.1))
        tam = sorted(i for i in sayi
                     if sayi[i] >= EN_AZ and len(dilimler[i]) / dilim_sayisi >= TAM_BOY)
        for i in (tam[0], tam[-1]):
            merkez = (i + 0.5) * kova
            bant = [(x, z) for x, _, z in ic if abs(f(x, z) - merkez) <= kova]
            nx, nz, d, rms = cizgi_oturt(bant)
            for _ in range(2):
                bant = [(x, z) for x, _, z in ic if abs(nx * x + nz * z - d) <= BANT]
                nx, nz, d, rms = cizgi_oturt(bant)
            sonuc.append({"eksen": eksen, "nx": nx, "nz": nz, "d": d, "kova_m": merkez,
                          "nokta": len(bant), "rms_mm": rms * 1000})
    return sonuc


def paralel_mesafe(w1, w2):
    """İki duvar arası: normaller aynı yöne çevrilir, d farkı. Açı farkı da verilir."""
    n1 = (w1["nx"], w1["nz"]); n2 = (w2["nx"], w2["nz"]); d2 = w2["d"]
    if n1[0] * n2[0] + n1[1] * n2[1] < 0:
        n2 = (-n2[0], -n2[1]); d2 = -d2
    aci = math.degrees(math.acos(max(-1, min(1, n1[0] * n2[0] + n1[1] * n2[1]))))
    return abs(d2 - w1["d"]), aci


def main():
    yol = sys.argv[1]
    n, p = oku(yol)
    print(f"Toplam {n:,} nokta, hesapta {len(p):,} (her {ADIM}. nokta)\n")

    ys = [t[1] for t in p]
    ys_s = sorted(ys)
    alt, ust = ys_s[len(ys_s) // 100], ys_s[len(ys_s) * 99 // 100]
    zemin0, _ = tepe(ys, 0.01, ust=alt + 0.3 * (ust - alt))
    tavan0, _ = tepe(ys, 0.01, alt=ust - 0.3 * (ust - alt))
    zemin = yatay_duzlem(p, zemin0)
    tavan = yatay_duzlem(p, tavan0)

    print("1) Zemin ve tavan: y = a·x + b·z + c (en küçük kareler)")
    for ad, d in (("Zemin", zemin), ("Tavan", tavan)):
        print(f"   {ad}: a={d['a']:+.5f} b={d['b']:+.5f} c={d['c']:+.4f} m | "
              f"{d['nokta']:,} nokta | sapma (RMS) {d['rms_mm']:.1f} mm | eğim {d['egim_derece']:.2f}°")

    aci = duvar_yonu([(x, z) for x, y, z in p if zemin["c"] + 0.3 < y < tavan["c"] - 0.3])
    ws = duvarlar(p, zemin["c"], tavan["c"], aci)
    print(f"\n2) Duvar yönü (histogram keskinliği en büyük): θ = {math.degrees(aci):.2f}°")
    for k, w in enumerate(ws, 1):
        print(f"   Duvar {k} ({w['eksen']}): {w['nx']:+.4f}·x {w['nz']:+.4f}·z = {w['d']:+.4f} m | "
              f"{w['nokta']:,} nokta | sapma (RMS) {w['rms_mm']:.1f} mm")

    # Oda merkezi: dört duvar çizgisinin ortalaması kabaca; yüksekliği orada ölç
    mx = sum(w["nx"] * w["d"] for w in ws) / len(ws)
    mz = sum(w["nz"] * w["d"] for w in ws) / len(ws)
    yuk = (tavan["a"] * mx + tavan["b"] * mz + tavan["c"]) - (zemin["a"] * mx + zemin["b"] * mz + zemin["c"])
    u_mesafe, u_aci = paralel_mesafe(ws[0], ws[1])
    v_mesafe, v_aci = paralel_mesafe(ws[2], ws[3])
    dik = math.degrees(math.acos(abs(ws[0]["nx"] * ws[2]["nx"] + ws[0]["nz"] * ws[2]["nz"])))

    print("\n3) Ölçüler")
    print(f"   Tavan yüksekliği : {yuk * 100:.1f} cm")
    print(f"   Duvar 1–2 arası  : {u_mesafe * 100:.1f} cm (iki duvar arası açı {u_aci:.2f}°)")
    print(f"   Duvar 3–4 arası  : {v_mesafe * 100:.1f} cm (iki duvar arası açı {v_aci:.2f}°)")
    print(f"   Duvar 1 ile 3 arası açı: {dik:.2f}° (dik olsa 90°)")

    if len(sys.argv) > 3:   # şerit metre: uzun,kısa,yükseklik (cm)
        s_uzun, s_kisa, s_yuk = (float(v) for v in sys.argv[3].split(","))
        uzun, kisa = max(u_mesafe, v_mesafe) * 100, min(u_mesafe, v_mesafe) * 100
        print("\n4) Şerit metreyle karşılaştırma (tarama − şerit)")
        for ad, t, m in (("Uzun kenar", uzun, s_uzun), ("Kısa kenar", kisa, s_kisa),
                         ("Yükseklik", yuk * 100, s_yuk)):
            print(f"   {ad:10}: tarama {t:6.1f} cm | şerit {m:6.1f} cm | fark {t - m:+5.1f} cm "
                  f"({(t - m) / m * 100:+.2f} %)")

    sonuc = {"zemin": zemin, "tavan": tavan, "duvar_aci_rad": aci, "duvarlar": ws,
             "yukseklik_m": yuk, "u_mesafe_m": u_mesafe, "v_mesafe_m": v_mesafe}
    if len(sys.argv) > 2:
        json.dump(sonuc, open(sys.argv[2], "w"), indent=2)


if __name__ == "__main__":
    main()
