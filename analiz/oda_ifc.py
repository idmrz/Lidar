"""oda_duzlem.py sonucundan (oda.json) IFC4 yazar; taramayı aynı eksende PCD'ye çevirir.

Eksen dönüşümü (ARKit → oda / IFC):
  ARKit: y yukarı, sağ el.  IFC: Z yukarı, sağ el.
  Duvar yönü θ ile:  u = x·cosθ + z·sinθ,   v = −x·sinθ + z·cosθ
  IFC:  X = u − u₁,   Y = −v − (−v)ₘᵢₙ,   Z = y − y_zemin
  (X, Y) = R(θ)·(x, −z) olduğu için bu bir dönme + öteleme; yansıma yok (det = +1).
  Sonuç: oda köşesi (0, 0, 0), duvarlar X ve Y eksenlerine paralel, zemin Z = 0.

Taramada görünmeyen ve VARSAYILAN tek şey duvar/döşeme kalınlığı (KALINLIK). LiDAR sadece iç yüzü görür;
gövde dışarı doğru eklenir, böylece iç yüzler taramayla birebir aynı kalır.

Kullanım: python3 oda_ifc.py tarama.ply oda.json cikti.ifc cikti.pcd
"""
import json
import math
import struct
import sys
import uuid
from datetime import datetime, timezone

KALINLIK = 0.20  # m, varsayım (taramada duvarın dışı görünmez)


def ifc_guid():
    abc = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$"
    n = uuid.uuid4().int
    s = []
    for _ in range(22):
        s.append(abc[n % 64])
        n //= 64
    return "".join(reversed(s))


def step_metin(t):
    """STEP dizgisi: ASCII dışı harfler \\X2\\hhhh\\X0\\ ile."""
    out = []
    for ch in t:
        if ch == "'":
            out.append("''")
        elif ord(ch) < 128:
            out.append(ch)
        else:
            out.append("\\X2\\%04X\\X0\\" % ord(ch))
    return "'" + "".join(out) + "'"


def r(x):
    return "%.6f" % x


class Yazici:
    def __init__(self):
        self.satirlar = []

    def ekle(self, govde):
        self.satirlar.append(govde)
        return "#%d" % len(self.satirlar)

    def metin(self):
        return "\n".join("#%d=%s;" % (i + 1, s) for i, s in enumerate(self.satirlar))


def kutu(w, ctx, yer, ad, cins, x0, y0, z0, dx, dy, dz):
    """[x0, x0+dx] × [y0, y0+dy] × [z0, z0+dz] kutusu: dikdörtgen profil, Z yönünde ekstrüzyon."""
    nokta = w.ekle("IFCCARTESIANPOINT((%s,%s))" % (r(x0 + dx / 2), r(y0 + dy / 2)))
    yer2 = w.ekle("IFCAXIS2PLACEMENT2D(%s,$)" % nokta)
    profil = w.ekle("IFCRECTANGLEPROFILEDEF(.AREA.,$,%s,%s,%s)" % (yer2, r(dx), r(dy)))
    taban = w.ekle("IFCCARTESIANPOINT((0.,0.,%s))" % r(z0))
    yer3 = w.ekle("IFCAXIS2PLACEMENT3D(%s,$,$)" % taban)
    yon = w.ekle("IFCDIRECTION((0.,0.,1.))")
    kati = w.ekle("IFCEXTRUDEDAREASOLID(%s,%s,%s,%s)" % (profil, yer3, yon, r(dz)))
    sekil = w.ekle("IFCSHAPEREPRESENTATION(%s,'Body','SweptSolid',(%s))" % (ctx, kati))
    urun = w.ekle("IFCPRODUCTDEFINITIONSHAPE($,$,(%s))" % sekil)
    if cins == "duvar":
        return w.ekle("IFCWALL('%s',$,%s,$,$,%s,%s,$,.NOTDEFINED.)" % (ifc_guid(), step_metin(ad), yer, urun))
    if cins == "doseme":
        return w.ekle("IFCSLAB('%s',$,%s,$,$,%s,%s,$,.FLOOR.)" % (ifc_guid(), step_metin(ad), yer, urun))
    return w.ekle("IFCSPACE('%s',$,%s,$,$,%s,%s,$,.ELEMENT.,.INTERNAL.,$)"
                  % (ifc_guid(), step_metin(ad), yer, urun))


def main():
    ply, js, ifc_yol, pcd_yol = sys.argv[1:5]
    o = json.load(open(js))
    th = o["duvar_aci_rad"]
    c, s = math.cos(th), math.sin(th)

    # Her duvarın u ya da v eksenindeki konumu: n·(x,z) = d ve n ≈ eksen yönü → konum = d / (n·eksen)
    konum = {"u": [], "v": []}
    for w in o["duvarlar"]:
        ex = (c, s) if w["eksen"] == "u" else (-s, c)
        konum[w["eksen"]].append(w["d"] / (w["nx"] * ex[0] + w["nz"] * ex[1]))
    u1, u2 = sorted(konum["u"])
    v1, v2 = sorted(konum["v"])
    # Y = −v: oda Y aralığı [−v2, −v1]
    X_boy, Y_boy = u2 - u1, v2 - v1
    H = o["yukseklik_m"]
    zemin = o["zemin"]

    # ARKit (x, y, z) → oda (X, Y, Z). Zemin düzlemi hafif eğik (≈0.5°); burada yatay kabul edip
    # oda ortasındaki zemin yüksekliğini kullanıyoruz: Z = y − y_zemin(orta).
    um, vm = (u1 + u2) / 2, (v1 + v2) / 2
    xm, zm = um * c - vm * s, um * s + vm * c
    y0 = zemin["a"] * xm + zemin["b"] * zm + zemin["c"]

    def donustur(x, y, z):
        u = x * c + z * s
        v = -x * s + z * c
        return u - u1, -v + v2, y - y0

    # --- IFC ---
    w = Yazici()
    T = KALINLIK
    birim = [w.ekle("IFCSIUNIT(*,.LENGTHUNIT.,$,.METRE.)"),
             w.ekle("IFCSIUNIT(*,.AREAUNIT.,$,.SQUARE_METRE.)"),
             w.ekle("IFCSIUNIT(*,.VOLUMEUNIT.,$,.CUBIC_METRE.)"),
             w.ekle("IFCSIUNIT(*,.PLANEANGLEUNIT.,$,.RADIAN.)")]
    birimler = w.ekle("IFCUNITASSIGNMENT((%s))" % ",".join(birim))
    sifir = w.ekle("IFCCARTESIANPOINT((0.,0.,0.))")
    eksen = w.ekle("IFCAXIS2PLACEMENT3D(%s,$,$)" % sifir)
    model = w.ekle("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-05,%s,$)" % eksen)
    govde = w.ekle("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,%s,$,.MODEL_VIEW.,$)" % model)
    proje = w.ekle("IFCPROJECT('%s',$,%s,%s,$,$,$,(%s),%s)" % (
        ifc_guid(), step_metin("Ev taraması"),
        step_metin("iPhone 12 Pro LiDAR taramasından otomatik; duvar ve döşeme kalınlığı varsayım %.2f m" % T),
        model, birimler))
    y_site = w.ekle("IFCLOCALPLACEMENT($,%s)" % eksen)
    site = w.ekle("IFCSITE('%s',$,%s,$,$,%s,$,$,.ELEMENT.,$,$,$,$,$)" % (ifc_guid(), step_metin("Arsa"), y_site))
    y_bina = w.ekle("IFCLOCALPLACEMENT(%s,%s)" % (y_site, eksen))
    bina = w.ekle("IFCBUILDING('%s',$,%s,$,$,%s,$,$,.ELEMENT.,$,$,$)" % (ifc_guid(), step_metin("Ev"), y_bina))
    y_kat = w.ekle("IFCLOCALPLACEMENT(%s,%s)" % (y_bina, eksen))
    kat = w.ekle("IFCBUILDINGSTOREY('%s',$,%s,$,$,%s,$,$,.ELEMENT.,0.)" % (ifc_guid(), step_metin("Kat"), y_kat))
    y_el = w.ekle("IFCLOCALPLACEMENT(%s,%s)" % (y_kat, eksen))

    el = [
        # Uzun duvarlar Y = 0 ve Y = Y_boy'un dışında; köşeleri de kaplamak için X yönünde T kadar taşar
        kutu(w, govde, y_el, "Duvar 1", "duvar", -T, -T, 0, X_boy + 2 * T, T, H),
        kutu(w, govde, y_el, "Duvar 2", "duvar", -T, Y_boy, 0, X_boy + 2 * T, T, H),
        # Kısa duvarlar X = 0 ve X = X_boy'un dışında
        kutu(w, govde, y_el, "Duvar 3", "duvar", -T, 0, 0, T, Y_boy, H),
        kutu(w, govde, y_el, "Duvar 4", "duvar", X_boy, 0, 0, T, Y_boy, H),
        kutu(w, govde, y_el, "Zemin döşemesi", "doseme", -T, -T, -T, X_boy + 2 * T, Y_boy + 2 * T, T),
        kutu(w, govde, y_el, "Tavan döşemesi", "doseme", -T, -T, H, X_boy + 2 * T, Y_boy + 2 * T, T),
    ]
    oda = kutu(w, govde, y_el, "Oda", "mahal", 0, 0, 0, X_boy, Y_boy, H)
    w.ekle("IFCRELAGGREGATES('%s',$,$,$,%s,(%s))" % (ifc_guid(), proje, site))
    w.ekle("IFCRELAGGREGATES('%s',$,$,$,%s,(%s))" % (ifc_guid(), site, bina))
    w.ekle("IFCRELAGGREGATES('%s',$,$,$,%s,(%s))" % (ifc_guid(), bina, kat))
    w.ekle("IFCRELAGGREGATES('%s',$,$,$,%s,(%s))" % (ifc_guid(), kat, oda))
    w.ekle("IFCRELCONTAINEDINSPATIALSTRUCTURE('%s',$,$,$,(%s),%s)" % (ifc_guid(), ",".join(el), kat))

    zaman = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")
    with open(ifc_yol, "w", encoding="ascii") as f:
        f.write("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('ViewDefinition [ReferenceView]'),'2;1');\n")
        f.write("FILE_NAME('%s','%s',(''),(''),'oda_ifc.py','oda_ifc.py','');\n" % (ifc_yol.split("/")[-1], zaman))
        f.write("FILE_SCHEMA(('IFC4'));\nENDSEC;\nDATA;\n")
        f.write(w.metin())
        f.write("\nENDSEC;\nEND-ISO-10303-21;\n")

    # --- PCD (ikili): x y z float + rgb (b, g, r, 0 baytları), oda ekseninde ---
    veri = open(ply, "rb").read()
    bas = veri.index(b"end_header\n") + len(b"end_header\n")
    n = int(veri.split(b"element vertex ")[1].split(b"\n")[0])
    govdeb = bytearray()
    for x, y, z, rr, gg, bb in struct.iter_unpack("<fffBBB", veri[bas:bas + n * 15]):
        X, Y, Z = donustur(x, y, z)
        govdeb += struct.pack("<fffBBBB", X, Y, Z, bb, gg, rr, 0)
    with open(pcd_yol, "wb") as f:
        f.write(("# .PCD v0.7 - iPhone LiDAR, oda ekseni (Z yukari, metre)\nVERSION 0.7\n"
                 "FIELDS x y z rgb\nSIZE 4 4 4 4\nTYPE F F F F\nCOUNT 1 1 1 1\n"
                 "WIDTH %d\nHEIGHT 1\nVIEWPOINT 0 0 0 1 0 0 0\nPOINTS %d\nDATA binary\n" % (n, n)).encode())
        f.write(govdeb)

    print(f"Oda (iç yüzler): X {X_boy * 100:.1f} cm × Y {Y_boy * 100:.1f} cm × Z {H * 100:.1f} cm")
    print(f"IFC: {ifc_yol} ({len(w.satirlar)} varlık: 4 duvar, 2 döşeme, 1 mahal)")
    print(f"PCD: {pcd_yol} ({n:,} nokta)")


if __name__ == "__main__":
    main()
