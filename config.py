"""
Türk Lirası madeni para ve banknot (kağıt para) fiziksel özellikleri ve sistem ayarları.

- Madeni paralar: T.C. Darphane resmi çap ve alaşım/renk özellikleri.
- Banknotlar: T.C. Merkez Bankası (TCMB) E9 Emisyon Grubu resmi boyut (mm) ve baskın renkleri.
"""

from dataclasses import dataclass
from typing import Dict, List, Tuple


@dataclass(frozen=True)
class CoinSpec:
    """Tek bir madeni para kupürünün fiziksel ve görsel özellikleri."""

    code: str                 # Örn: "1TL", "50kr"
    label: str                # Ekranda ve Excel'de gösterilecek isim: "1 TL", "50 kr"
    value_tl: float           # TL cinsinden parasal değer
    diameter_mm: float        # Resmi Darphane çapı (mm)
    is_bimetallic: bool       # Çift metalli (iç/dış halka farklı) mi?
    # bimetallic_sign: dış halka - iç çekirdek sarılık (CIE Lab b*) farkı beklentisi
    #   +1: Dış halka sarı/pirinç, iç göbek gümüş (1 TL, 5 TL)
    #   -1: Dış halka gümüş, iç göbek sarı/pirinç (50 kr)
    #    0: Tek renkli (monometalik)
    bimetallic_sign: int
    # expected_warmth: genel sarılık/pirinç beklentisi (+1: sarı/pirinç, -1: gümüş, 0: karışık/bimetalik)
    expected_warmth: int
    draw_color_bgr: Tuple[int, int, int]  # Ekranda çizim rengi (BGR)


@dataclass(frozen=True)
class BanknoteSpec:
    """Tek bir Türk Lirası banknotunun (E9) fiziksel boyut ve renk özellikleri."""

    code: str                 # Excel/özet kupür kodu: "5TL", "10TL", "20TL", "50TL", "100TL", "200TL"
    label: str                # Ekranda gösterilecek etiket: "10 TL", "200 TL" vb.
    value_tl: float           # TL cinsinden parasal değer
    width_mm: float           # Kısa kenar (mm)
    length_mm: float          # Uzun kenar (mm)
    hue_deg: float            # Baskın mürekkep rengi (standart 0-360 derece HSV Hue)
    hue_sigma_deg: float      # Renk tonu toleransı (derece)
    draw_color_bgr: Tuple[int, int, int]  # Ekranda çizim rengi (BGR)


@dataclass(frozen=True)
class DenominationInfo:
    """Excel ve arayüz dökümünde kullanılan birleşik kupür meta verisi."""

    code: str
    label: str
    value_tl: float
    kind: str  # "coin", "both", "banknote"
    draw_color_bgr: Tuple[int, int, int]


# Güncel tedavüldeki 6 Türk Lirası madeni parası (küçükten büyüğe)
COIN_SPECS: List[CoinSpec] = [
    CoinSpec(
        code="5kr",
        label="5 kr",
        value_tl=0.05,
        diameter_mm=17.50,
        is_bimetallic=False,
        bimetallic_sign=0,
        expected_warmth=1,
        draw_color_bgr=(180, 130, 255),
    ),
    CoinSpec(
        code="10kr",
        label="10 kr",
        value_tl=0.10,
        diameter_mm=18.50,
        is_bimetallic=False,
        bimetallic_sign=0,
        expected_warmth=1,
        draw_color_bgr=(255, 190, 80),
    ),
    CoinSpec(
        code="25kr",
        label="25 kr",
        value_tl=0.25,
        diameter_mm=20.50,
        is_bimetallic=False,
        bimetallic_sign=0,
        expected_warmth=-1,
        draw_color_bgr=(230, 230, 230),
    ),
    CoinSpec(
        code="50kr",
        label="50 kr",
        value_tl=0.50,
        diameter_mm=23.85,
        is_bimetallic=True,
        bimetallic_sign=-1,   # Dış halka gümüş, iç göbek sarı
        expected_warmth=0,
        draw_color_bgr=(80, 220, 255),
    ),
    CoinSpec(
        code="1TL",
        label="1 TL",
        value_tl=1.00,
        diameter_mm=26.15,
        is_bimetallic=True,
        bimetallic_sign=1,    # Dış halka sarı, iç göbek gümüş
        expected_warmth=0,
        draw_color_bgr=(80, 255, 120),
    ),
    CoinSpec(
        code="5TL",
        label="5 TL",
        value_tl=5.00,
        diameter_mm=28.15,
        is_bimetallic=True,
        bimetallic_sign=1,    # Dış halka sarı, iç göbek gümüş
        expected_warmth=0,
        draw_color_bgr=(220, 120, 255),
    ),
]

# Güncel tedavüldeki E9 Türk Lirası banknotları (kağıt paralar)
BANKNOTE_SPECS: List[BanknoteSpec] = [
    BanknoteSpec(
        code="5TL",
        label="5 TL",
        value_tl=5.00,
        width_mm=64.0,
        length_mm=130.0,
        hue_deg=295.0,        # Mor (2013+)
        hue_sigma_deg=32.0,
        draw_color_bgr=(220, 120, 255),
    ),
    BanknoteSpec(
        code="10TL",
        label="10 TL",
        value_tl=10.00,
        width_mm=64.0,
        length_mm=136.0,
        hue_deg=354.0,        # Kırmızı / Gül kurusu
        hue_sigma_deg=22.0,
        draw_color_bgr=(95, 95, 255),
    ),
    BanknoteSpec(
        code="20TL",
        label="20 TL",
        value_tl=20.00,
        width_mm=68.0,
        length_mm=142.0,
        hue_deg=122.0,        # Yeşil
        hue_sigma_deg=30.0,
        draw_color_bgr=(100, 235, 110),
    ),
    BanknoteSpec(
        code="50TL",
        label="50 TL",
        value_tl=50.00,
        width_mm=68.0,
        length_mm=148.0,
        hue_deg=28.0,         # Turuncu
        hue_sigma_deg=20.0,
        draw_color_bgr=(50, 165, 255),
    ),
    BanknoteSpec(
        code="100TL",
        label="100 TL",
        value_tl=100.00,
        width_mm=72.0,
        length_mm=154.0,
        hue_deg=210.0,        # Mavi
        hue_sigma_deg=28.0,
        draw_color_bgr=(255, 175, 70),
    ),
    BanknoteSpec(
        code="200TL",
        label="200 TL",
        value_tl=200.00,
        width_mm=72.0,
        length_mm=160.0,
        hue_deg=308.0,        # Mor / Eflatun-Pembe
        hue_sigma_deg=26.0,
        draw_color_bgr=(230, 110, 230),
    ),
]

COIN_BY_CODE: Dict[str, CoinSpec] = {c.code: c for c in COIN_SPECS}
BANKNOTE_BY_CODE: Dict[str, BanknoteSpec] = {b.code: b for b in BANKNOTE_SPECS}

# Excel ve özet panelinde kullanılacak tüm güncel TL kupürleri (küçükten büyüğe)
ALL_DENOMINATIONS: List[DenominationInfo] = [
    DenominationInfo("5kr", "5 kr", 0.05, "coin", COIN_BY_CODE["5kr"].draw_color_bgr),
    DenominationInfo("10kr", "10 kr", 0.10, "coin", COIN_BY_CODE["10kr"].draw_color_bgr),
    DenominationInfo("25kr", "25 kr", 0.25, "coin", COIN_BY_CODE["25kr"].draw_color_bgr),
    DenominationInfo("50kr", "50 kr", 0.50, "coin", COIN_BY_CODE["50kr"].draw_color_bgr),
    DenominationInfo("1TL", "1 TL", 1.00, "coin", COIN_BY_CODE["1TL"].draw_color_bgr),
    DenominationInfo("5TL", "5 TL", 5.00, "both", COIN_BY_CODE["5TL"].draw_color_bgr),
    DenominationInfo("10TL", "10 TL", 10.00, "banknote", BANKNOTE_BY_CODE["10TL"].draw_color_bgr),
    DenominationInfo("20TL", "20 TL", 20.00, "banknote", BANKNOTE_BY_CODE["20TL"].draw_color_bgr),
    DenominationInfo("50TL", "50 TL", 50.00, "banknote", BANKNOTE_BY_CODE["50TL"].draw_color_bgr),
    DenominationInfo("100TL", "100 TL", 100.00, "banknote", BANKNOTE_BY_CODE["100TL"].draw_color_bgr),
    DenominationInfo("200TL", "200 TL", 200.00, "banknote", BANKNOTE_BY_CODE["200TL"].draw_color_bgr),
]

DENOM_BY_CODE: Dict[str, DenominationInfo] = {d.code: d for d in ALL_DENOMINATIONS}
DENOM_ORDER: List[str] = [d.code for d in ALL_DENOMINATIONS]
COIN_ORDER: List[str] = [c.code for c in COIN_SPECS]

# A4 kağıt standart ölçüleri (mm)
A4_SHORT_MM: float = 210.0
A4_LONG_MM: float = 297.0
A4_ASPECT_RATIO: float = A4_LONG_MM / A4_SHORT_MM  # ~1.4142

# A4 kuş bakışı (warp) çözünürlük ölçeği (piksel / mm)
A4_PIXELS_PER_MM: float = 4.0

# Geçerli madeni para çap aralığı (mm)
# MAX_CANDIDATE_DIAMETER_MM: A5 / B5 defter gibi daha küçük kağıtlarda kalibrasyon
# yapılmadan önce paraların kaybolmaması için ham aday üst sınırıdır.
MIN_COIN_DIAMETER_MM: float = 14.0
MAX_COIN_DIAMETER_MM: float = 31.5
MAX_CANDIDATE_DIAMETER_MM: float = 40.0

# Geçerli banknot boyut aralığı (mm) - gerçek aralık: 64-72 x 130-160 mm
MIN_BANKNOTE_WIDTH_MM: float = 54.0
MAX_BANKNOTE_WIDTH_MM: float = 84.0
MIN_BANKNOTE_LENGTH_MM: float = 114.0
MAX_BANKNOTE_LENGTH_MM: float = 178.0
MIN_BANKNOTE_ASPECT: float = 1.72
MAX_BANKNOTE_ASPECT: float = 2.55

# Madeni para sınıflandırma parametreleri
DIAMETER_SIGMA_MM: float = 0.72
MAX_DIAMETER_ERROR_MM: float = 2.10
COLOR_WEIGHT: float = 0.13

# Banknot sınıflandırma parametreleri
BANKNOTE_LENGTH_SIGMA_MM: float = 4.5
BANKNOTE_WIDTH_SIGMA_MM: float = 3.5
BANKNOTE_COLOR_WEIGHT: float = 0.52

# Stabilite ve otomatik Excel kayıt ayarları
DEFAULT_STABLE_SECONDS: float = 1.5
DEFAULT_MOTION_THRESHOLD: float = 4.8
DEFAULT_EXCEL_FILE: str = "para_kayitlari.xlsx"
DEFAULT_CALIBRATION_FILE: str = "calibration.json"
DEFAULT_PROFILES_FILE: str = "coin_profiles.json"
