# @title 3. 6 Veritabanı Tam Nadir Engel Hasadı + Çift Dev Öğretmen (YOLO11x & YOLOv8x-OIV7) + RFS Dengeleme (Drive Önbellekli)
import csv, json, os, random, shutil, subprocess, tarfile, time, urllib.parse, urllib.request, zipfile
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import cv2, numpy as np, torch
from ultralytics import YOLO

random.seed(2026); np.random.seed(2026)
DRIVE_ROOT = Path('/content/drive/MyDrive/blindvision_training_v3')
DS_TAR_CACHE = DRIVE_ROOT / 'bv40_v3_dataset_cache.tar'
RAW_DIR = Path('/content/raw')
OUT_DIR = Path('/content/bv40_v3')

BV40_CLASSES = [
    'merdiven', 'kapi', 'pencere', 'masa', 'sandalye', 'koltuk', 'raf', 'dolap',
    'yatak', 'korkuluk', 'direk', 'trafik_isigi', 'dur_tabelasi', 'cop_kutusu',
    'insan', 'araba', 'otobus', 'kamyon', 'bisiklet', 'motosiklet', 'kopek',
    'kedi', 'canta', 'kutu', 'sise', 'bardak', 'ekran_cihaz', 'bitki_agac',
    'yaya_kirmizi', 'yaya_yesil',
    'cukur', 'su_birikintisi', 'bozuk_yol', 'su_kanali', 'yaya_gecidi',
    'bariyer', 'yol_engeli', 'el_arabasi', 'engel', 'yon_donus',
]

def log(msg): print(f'[{time.strftime("%H:%M:%S")}] {msg}', flush=True)

if (OUT_DIR / 'bv40_v3.yaml').exists():
    log('[SKIP] Veri seti zaten /content/bv40_v3 içinde hazır!')
elif DS_TAR_CACHE.exists() and DS_TAR_CACHE.stat().st_size > 200_000_000:
    log(f'[CACHE] Google Drive önbelleğinden veri seti açılıyor ({DS_TAR_CACHE.stat().st_size/1e9:.2f} GB)...')
    with tarfile.open(DS_TAR_CACHE, 'r') as tf:
        tf.extractall('/content')
    log('[OK] Veri seti Drive önbelleğinden 30 saniyede geri yüklendi!')
else:
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    for sp in ('train', 'val'):
        (OUT_DIR / 'images' / sp).mkdir(parents=True, exist_ok=True)
        (OUT_DIR / 'labels' / sp).mkdir(parents=True, exist_ok=True)

    stats_sources = defaultdict(int)
    colabel_candidates = []

    def box_iou_xywh(a, b):
        ax1, ay1, ax2, ay2 = a[0]-a[2]/2, a[1]-a[3]/2, a[0]+a[2]/2, a[1]+a[3]/2
        bx1, by1, bx2, by2 = b[0]-b[2]/2, b[1]-b[3]/2, b[0]+b[2]/2, b[1]+b[3]/2
        ix1, iy1, ix2, iy2 = max(ax1, bx1), max(ay1, by1), min(ax2, bx2), min(ay2, by2)
        inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
        return 0.0 if inter <= 0 else inter / (a[2]*a[3] + b[2]*b[3] - inter + 1e-6)

    def clean_and_dedup_xywh(boxes):
        by_c = defaultdict(list)
        for c, cx, cy, w, h in boxes:
            cx, cy = max(0.0, min(1.0, float(cx))), max(0.0, min(1.0, float(cy)))
            w, h = max(0.0, min(1.0, float(w))), max(0.0, min(1.0, float(h)))
            if 0.008 <= w and 0.008 <= h and w * h <= 0.96:
                by_c[int(c)].append((cx, cy, w, h))
        out = []
        for c, bl in by_c.items():
            bl.sort(key=lambda b: b[2]*b[3], reverse=True)
            kept = []
            for b in bl:
                if not any(box_iou_xywh(b, k) > 0.72 for k in kept):
                    kept.append(b)
            out.extend((c, *k) for k in kept)
        return out

    def save_sample(img_bgr, boxes, prefix, idx, split=None, needs_colabel=False, allow_empty=False):
        if img_bgr is None or img_bgr.size == 0: return False
        h, w = img_bgr.shape[:2]
        if h < 110 or w < 110: return False
        boxes = clean_and_dedup_xywh(boxes)
        if not boxes and not allow_empty: return False
        if split is None: split = 'val' if (hash(f'{prefix}_{idx}') % 10 == 0) else 'train'
        if max(h, w) > 640:
            s = 640.0 / float(max(h, w))
            img_bgr = cv2.resize(img_bgr, (max(1, int(round(w*s))), max(1, int(round(h*s)))), interpolation=cv2.INTER_AREA)
        fname = f'{prefix}_{idx:06d}'
        img_p = OUT_DIR / 'images' / split / f'{fname}.jpg'
        lbl_p = OUT_DIR / 'labels' / split / f'{fname}.txt'
        ok, enc = cv2.imencode('.jpg', img_bgr, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
        if not ok: return False
        img_p.write_bytes(enc.tobytes())
        lbl_p.write_text('\n'.join([f'{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}' for c, cx, cy, bw, bh in boxes]) + ('\n' if boxes else ''), encoding='utf-8')
        stats_sources[prefix] += 1
        if needs_colabel and boxes: colabel_candidates.append((img_p, lbl_p))
        return True

    # [1/6] CDSet-3434
    log('=== [1/6] CDSet-3434 (Yaya Geçidi & Yol Yön Okları) ===')
    zpath = RAW_DIR / 'CDSet.zip'
    if not zpath.exists(): urllib.request.urlretrieve('https://huggingface.co/datasets/zzd0225/crosswalk-detection-dataset/resolve/main/CDSet.zip', str(zpath))
    with zipfile.ZipFile(zpath) as zf:
        names = set(zf.namelist())
        arrow_items, cw_items = [], []
        for ln in [n for n in names if n.startswith('CDSet/dataset_YOLO_format_3434/labels/') and n.endswith('.txt') and not n.endswith('labels.txt')]:
            txt = zf.read(ln).decode('utf-8', errors='ignore').strip()
            if not txt: continue
            boxes, has_arrow = [], False
            for row in txt.splitlines():
                ps = row.split()
                if len(ps) >= 5:
                    tcid = 34 if int(float(ps[0])) == 0 else 39
                    if tcid == 39: has_arrow = True
                    boxes.append((tcid, float(ps[1]), float(ps[2]), float(ps[3]), float(ps[4])))
            ie = ln.replace('/labels/', '/images/').rsplit('.', 1)[0] + '.jpg'
            if ie in names and boxes: (arrow_items if has_arrow else cw_items).append((ie, boxes, '/test/' in ln))
        random.shuffle(cw_items)
        for idx, (ie, boxes, is_val) in enumerate(arrow_items + cw_items[:1250]):
            save_sample(cv2.imdecode(np.frombuffer(zf.read(ie), dtype=np.uint8), cv2.IMREAD_COLOR), boxes, 'cdset', idx, split=('val' if is_val else 'train'), needs_colabel=True)
        if 'CDSet/binary_testset_1770/negative.txt' in names:
            negs = zf.read('CDSet/binary_testset_1770/negative.txt').decode('utf-8', errors='ignore').splitlines()
            random.shuffle(negs)
            for idx, nf in enumerate(negs[:240]):
                ie = f'CDSet/binary_testset_1770/Images/{nf.strip()}'
                if ie in names: save_sample(cv2.imdecode(np.frombuffer(zf.read(ie), dtype=np.uint8), cv2.IMREAD_COLOR), [], 'cdset_hardneg', idx, allow_empty=True)

    # [2/6] ROD-Dataset Tam Nadir Engel Hasadı
    log('=== [2/6] ROD-Dataset 24.3K Tam Nadir Engel Hasadı ===')
    ROD_MAP = {0:18, 2:15, 3:14, 4:0, 5:10, 6:10, 8:19, 9:13, 10:20, 11:33, 12:27, 13:35, 14:34, 15:17, 16:16, 17:4, 18:36, 19:10, 20:35, 21:27, 22:38, 23:4, 24:38}
    ROD_ULTRA_RARE = {0, 4, 5, 6, 9, 10, 11, 13, 14, 17, 18, 19, 20, 21, 22, 24}
    rod_dir = RAW_DIR / 'rod_yolo'
    if not rod_dir.exists():
        subprocess.run(['git', 'clone', '--depth', '1', 'https://huggingface.co/datasets/Abtinzandi/Obstacle-Detection-Dataset-YOLO', str(rod_dir)], env=dict(os.environ, GIT_LFS_SKIP_SMUDGE='1'), check=True)
    folders_with_rare, rare_records, common_records = set(), [], []
    for sp_name, out_sp in [('train', 'train'), ('valid', 'val'), ('test', 'val')]:
        mcsv = rod_dir / sp_name / 'metadata.csv'
        if not mcsv.exists(): continue
        with open(mcsv, 'r', encoding='utf-8') as f:
            for row in csv.DictReader(f):
                fn = row.get('file_name', '').strip()
                if not fn: continue
                try: bjson = json.loads(row.get('bboxes_yolo', '[]'))
                except Exception: continue
                boxes, oset = [], set()
                for b in bjson:
                    oc = int(b['class_id']); oset.add(oc)
                    if oc in ROD_MAP: boxes.append((ROD_MAP[oc], float(b['x_center']), float(b['y_center']), float(b['width']), float(b['height'])))
                if not boxes: continue
                rel_p = f'{sp_name}/{fn}'; pdir = str(Path(rel_p).parent.as_posix())
                if oset & ROD_ULTRA_RARE: folders_with_rare.add(pdir); rare_records.append((rel_p, boxes, out_sp))
                else: common_records.append((rel_p, pdir, boxes, out_sp))
    flist = sorted(folders_with_rare)
    for st in range(0, len(flist), 8):
        subprocess.run(['git', '-C', str(rod_dir), '-c', 'lfs.concurrenttransfers=32', 'lfs', 'pull', '--include=' + ','.join([f'{d}/*' for d in flist[st:st+8]])], check=False)
    random.shuffle(common_records)
    for idx, (rel_p, boxes, out_sp) in enumerate(rare_records + [(rp, bx, sp) for rp, pd, bx, sp in common_records if pd in folders_with_rare][:600]):
        fp = rod_dir / rel_p
        if fp.exists() and fp.stat().st_size > 1500: save_sample(cv2.imread(str(fp)), boxes, 'rod', idx, split=out_sp, needs_colabel=True)

    # [3/6] RDD2022 + Pothole
    log('=== [3/6] RDD2022 + Pothole Veritabanları ===')
    idx_c = 0
    for rname, repo in [('ryu_pot', 'Ryukijano/Pothole-detection-Yolov8'), ('tuk_pot', 'tuklu/potholes_garbage')]:
        d = RAW_DIR / rname
        if not d.exists():
            subprocess.run(['git', 'clone', '--depth', '1', f'https://huggingface.co/datasets/{repo}', str(d)], env=dict(os.environ, GIT_LFS_SKIP_SMUDGE='1'), check=False)
            subprocess.run(['git', '-C', str(d), '-c', 'lfs.concurrenttransfers=32', 'lfs', 'pull'], check=False)
        imgs = {p.stem: p for p in d.rglob('*') if p.is_file() and p.suffix.lower() in ('.jpg', '.jpeg', '.png') and p.stat().st_size > 1500}
        for lp in d.rglob('*.txt'):
            if lp.stem in imgs:
                boxes = [(30, float(ps[1]), float(ps[2]), float(ps[3]), float(ps[4])) for ln in lp.read_text(encoding='utf-8', errors='ignore').splitlines() for ps in [ln.split()] if len(ps) >= 5]
                if boxes and save_sample(cv2.imread(str(imgs[lp.stem])), boxes, 'pothole_hf', idx_c, needs_colabel=True): idx_c += 1
    rdd_dir = RAW_DIR / 'rdd2022'
    if not rdd_dir.exists(): subprocess.run(['git', 'clone', '--depth', '1', 'https://huggingface.co/datasets/dronefreak/RDD2022', str(rdd_dir)], env=dict(os.environ, GIT_LFS_SKIP_SMUDGE='1'), check=True)
    shard_scores, lbl_by_stem = defaultdict(lambda: [0, 0]), {}
    for lp in (rdd_dir / 'data' / 'labels').rglob('*.txt'):
        if 'Drone' in lp.name: continue
        txt = lp.read_text(encoding='utf-8', errors='ignore').strip()
        if not txt: continue
        cids, boxes = [], []
        for ln in txt.splitlines():
            ps = ln.split()
            if len(ps) >= 5: c = int(float(ps[0])); cids.append(c); boxes.append((30 if c == 3 else 32, float(ps[1]), float(ps[2]), float(ps[3]), float(ps[4])))
        if boxes:
            rd = lp.parent.relative_to(rdd_dir / 'data' / 'labels').as_posix()
            lbl_by_stem[(rd, lp.stem)] = boxes; shard_scores[rd][0 if 3 in cids else 1] += 1
    ranked = sorted(shard_scores.keys(), key=lambda k: shard_scores[k][0]*3 + shard_scores[k][1], reverse=True)[:3]
    if ranked: subprocess.run(['git', '-C', str(rdd_dir), '-c', 'lfs.concurrenttransfers=32', 'lfs', 'pull', '--include=' + ','.join([f'data/images/{s}/*' for s in ranked])], check=False)
    pot_a, crk_a = 0, 0
    items = list(lbl_by_stem.items()); random.shuffle(items); items.sort(key=lambda kv: 0 if any(b[0]==30 for b in kv[1]) else 1)
    for (sdir, stem), boxes in items:
        hp = any(b[0]==30 for b in boxes)
        if (hp and pot_a >= 1100) or ((not hp) and crk_a >= 1100): continue
        ip = rdd_dir / 'data' / 'images' / sdir / f'{stem}.jpg'
        if ip.exists() and ip.stat().st_size > 2000 and save_sample(cv2.imread(str(ip)), boxes, 'rdd2022', idx_c, needs_colabel=True):
            idx_c += 1; pot_a += int(hp); crk_a += int(not hp)

    # [4/6] COCO 2017
    log('=== [4/6] COCO 2017 Yoğun Etiketli Sahneler ===')
    COCO_TO_BV40 = {'person':14,'bicycle':18,'car':15,'motorcycle':19,'bus':16,'truck':17,'traffic light':11,'fire hydrant':10,'stop sign':12,'bench':4,'cat':21,'dog':20,'backpack':22,'handbag':22,'suitcase':22,'bottle':24,'cup':25,'chair':4,'couch':5,'potted plant':27,'bed':8,'dining table':3,'tv':26,'laptop':26,'cell phone':26,'refrigerator':7}
    ann_zip, val_zip = RAW_DIR / 'annotations_trainval2017.zip', RAW_DIR / 'val2017.zip'
    if not ann_zip.exists(): subprocess.run(['curl', '-L', '-sS', '-o', str(ann_zip), 'http://images.cocodataset.org/annotations/annotations_trainval2017.zip'], check=True)
    if not val_zip.exists(): subprocess.run(['curl', '-L', '-sS', '-o', str(val_zip), 'http://images.cocodataset.org/zips/val2017.zip'], check=True)
    with zipfile.ZipFile(ann_zip) as za: inst = json.loads(za.read('annotations/instances_val2017.json').decode('utf-8'))
    cat_map = {c['id']: COCO_TO_BV40[c['name']] for c in inst['categories'] if c['name'] in COCO_TO_BV40}
    img_info = {im['id']: im for im in inst['images']}
    anns_by_img = defaultdict(list)
    for a in inst['annotations']:
        if a.get('iscrowd', 0) == 0 and a['category_id'] in cat_map and a['image_id'] in img_info:
            im = img_info[a['image_id']]; x, y, bw, bh = a['bbox']; W, H = float(im['width']), float(im['height'])
            anns_by_img[a['image_id']].append((cat_map[a['category_id']], (x+bw/2)/W, (y+bh/2)/H, bw/W, bh/H))
    street_bg_pool, neg_c = [], 0
    with zipfile.ZipFile(val_zip) as zv:
        for idx, (iid, im_meta) in enumerate(img_info.items()):
            im = cv2.imdecode(np.frombuffer(zv.read(f"val2017/{im_meta['file_name']}"), dtype=np.uint8), cv2.IMREAD_COLOR)
            if im is None: continue
            boxes = anns_by_img.get(iid, [])
            if boxes:
                save_sample(im, boxes, 'coco', idx, needs_colabel=True)
                if ({b[0] for b in boxes} & {10,11,12,15,16,17}) and len(street_bg_pool) < 1500: street_bg_pool.append((im, list(boxes)))
            elif neg_c < 240 and save_sample(im, [], 'coco_hardneg', neg_c, allow_empty=True): neg_c += 1

    # [5/6] Open Images V6
    log('=== [5/6] Open Images V6 (Mimari, İç Mekan, El Arabası & Zor Negatif Odalar) ===')
    OIV_NAME_TO_BV40 = {'Stairs':0,'Door':1,'Window':2,'Table':3,'Desk':3,'Dining table':3,'Coffee table':3,'Kitchen & dining room table':3,'Countertop':3,'Chair':4,'Office chair':4,'Stool':4,'Bench':4,'Couch':5,'Sofa bed':5,'Studio couch':5,'Loveseat':5,'Shelf':6,'Bookcase':6,'Cabinetry':7,'Wardrobe':7,'Closet':7,'Cupboard':7,'Chest of drawers':7,'Filing cabinet':7,'Bathroom cabinet':7,'Refrigerator':7,'Bed':8,'Fence':9,'Porch':9,'Street light':10,'Traffic sign':10,'Fire hydrant':10,'Traffic light':11,'Stop sign':12,'Waste container':13,'Barrel':13,'Person':14,'Man':14,'Woman':14,'Boy':14,'Girl':14,'Car':15,'Taxi':15,'Van':15,'Bus':16,'Truck':17,'Bicycle':18,'Motorcycle':19,'Dog':20,'Cat':21,'Backpack':22,'Handbag':22,'Suitcase':22,'Briefcase':22,'Luggage and bags':22,'Box':23,'Carton':23,'Bottle':24,'Cup':25,'Coffee cup':25,'Mug':25,'Laptop':26,'Computer monitor':26,'Television':26,'Tablet computer':26,'Mobile phone':26,'Tree':27,'Palm tree':27,'Potted plant':27,'Houseplant':27,'Flowerpot':27,'Cart':37,'Wheelchair':37,'Golf cart':37}
    OIV_HARD_NEGS = {'Window blind','Curtain','Heater','Radiator','Ladder','Mirror','Sink','Toilet','Oven','Washing machine','Ceiling fan'}
    OIV_QUOTAS = {'Stairs':1100,'Door':800,'Window':500,'Shelf':650,'Bookcase':500,'Cabinetry':450,'Wardrobe':400,'Closet':350,'Fence':650,'Porch':350,'Stop sign':500,'Waste container':450,'Box':600,'Carton':450,'Cart':800,'Wheelchair':700,'Golf cart':200,'Dog':400,'Cat':400,'Cup':300,'Mug':250,'Bottle':300,'Bed':350,'Couch':350,'Window blind':180,'Curtain':140,'Heater':120,'Radiator':120,'Ladder':200,'Mirror':100,'Toilet':80}
    cls_csv = RAW_DIR / 'oiv_classes.csv'
    if not cls_csv.exists(): urllib.request.urlretrieve('https://storage.googleapis.com/openimages/v5/class-descriptions-boxable.csv', str(cls_csv))
    mid_to_name = {r[0].strip(): r[1].strip() for r in csv.reader(cls_csv.read_text(encoding='utf-8').splitlines()) if len(r) >= 2}
    wanted_mids = {m for m, n in mid_to_name.items() if n in (set(OIV_NAME_TO_BV40.keys()) | OIV_HARD_NEGS)}
    url = 'https://storage.googleapis.com/openimages/v6/oidv6-train-annotations-bbox.csv'
    hdr = urllib.request.urlopen(urllib.request.Request(url, headers={'Range': 'bytes=0-4095'}), timeout=20).read().split(b'\n', 1)[0].decode('utf-8').strip().split(',')
    i_img, i_lbl, i_x1, i_x2, i_y1, i_y2, i_grp, i_dep = hdr.index('ImageID'), hdr.index('LabelName'), hdr.index('XMin'), hdr.index('XMax'), hdr.index('YMin'), hdr.index('YMax'), hdr.index('IsGroupOf'), hdr.index('IsDepiction')
    cb = 10 * 1024 * 1024
    def scan_c(ci):
        for _ in range(4):
            try: raw = urllib.request.urlopen(urllib.request.Request(url, headers={'Range': f'bytes={ci*cb}-{(ci+1)*cb-1}'}), timeout=35).read(); break
            except Exception: time.sleep(1.0)
        else: return {}
        loc = defaultdict(list)
        for bl in raw.split(b'\n')[1:-1]:
            ps = bl.decode('utf-8', errors='ignore').rstrip('\r').split(',')
            if len(ps) > max(i_grp, i_dep) and ps[i_lbl] in wanted_mids and ps[i_dep] != '1' and ps[i_grp] != '1':
                try:
                    x1, x2, y1, y2 = float(ps[i_x1]), float(ps[i_x2]), float(ps[i_y1]), float(ps[i_y2])
                    if (x2-x1)>=0.012 and (y2-y1)>=0.012: loc[ps[i_img]].append((mid_to_name[ps[i_lbl]], x1, y1, x2, y2))
                except ValueError: pass
        return loc
    merged = defaultdict(list)
    with ThreadPoolExecutor(max_workers=12) as ex:
        for part in ex.map(scan_c, range(68)):
            for iid, rl in part.items(): merged[iid].extend(rl)
    prio = {'Stairs':0,'Cart':0,'Wheelchair':0,'Stop sign':0,'Door':1,'Shelf':1,'Bookcase':1,'Box':1,'Fence':1}
    all_iids = list(merged.keys()); random.shuffle(all_iids); all_iids.sort(key=lambda k: min((prio.get(r[0], 3) for r in merged[k]), default=3))
    seen, selected = defaultdict(int), []
    for iid in all_iids:
        nms = {r[0] for r in merged[iid]}
        if any(OIV_QUOTAS.get(n, 0) > 0 and seen[n] < OIV_QUOTAS[n] for n in nms):
            selected.append(iid)
            for n in nms:
                if n in OIV_QUOTAS: seen[n] += 1
    def dl_oiv(item):
        idx, iid = item
        for _ in range(3):
            try:
                raw = urllib.request.urlopen(f'https://open-images-dataset.s3.amazonaws.com/train/{iid}.jpg', timeout=15).read()
                if len(raw) > 2500: return idx, iid, raw
            except Exception: time.sleep(0.3)
        return idx, iid, None
    with ThreadPoolExecutor(max_workers=36) as ex:
        for idx, iid, raw in ex.map(dl_oiv, enumerate(selected)):
            if raw is None: continue
            im = cv2.imdecode(np.frombuffer(raw, dtype=np.uint8), cv2.IMREAD_COLOR)
            if im is None: continue
            boxes = [(OIV_NAME_TO_BV40[nm], (x1+x2)/2, (y1+y2)/2, x2-x1, y2-y1) for nm, x1, y1, x2, y2 in merged[iid] if nm in OIV_NAME_TO_BV40]
            if boxes: save_sample(im, boxes, 'oiv6', idx, needs_colabel=True)
            else: save_sample(im, [], 'oiv6_hardneg', idx, allow_empty=True)

    # [6/6] Su Birikintisi & Yaya Işıkları
    log('=== [6/6] Su Birikintisi & Türkiye/Avrupa Kırmızı/Yeşil Yaya Işıkları ===')
    for idx in range(900):
        bg, base_b = street_bg_pool[idx % len(street_bg_pool)]
        H, W = bg.shape[:2]; out = bg.copy()
        pw, ph = max(36, min(W-20, int(W*random.uniform(0.18, 0.50)))), max(20, min(int(H*0.36), int(H*random.uniform(0.09, 0.22))))
        cx, cy = int(random.uniform(pw*0.6, max(pw*0.6+1, W-pw*0.6))), int(random.uniform(H*0.64, max(H*0.64+1, H-ph*0.58)))
        ang = np.linspace(0, 2*np.pi, 36, endpoint=False)
        rm = 1.0 + 0.16*np.sin(2*ang+random.uniform(0,6.28)) + 0.11*np.cos(3*ang+random.uniform(0,6.28))
        px_a = np.clip(cx + (pw*0.5)*rm*np.cos(ang), 2, W-3).astype(np.int32)
        py_a = np.clip(cy + (ph*0.5)*rm*np.sin(ang), int(H*0.48), H-3).astype(np.int32)
        x1, x2, y1, y2 = int(px_a.min()), int(px_a.max()), int(py_a.min()), int(py_a.max())
        if (x2-x1)>=28 and (y2-y1)>=14:
            imask = np.zeros((H, W), dtype=np.float32); cv2.fillPoly(imask, [np.stack([px_a, py_a], axis=1)], 1.0)
            wrim = cv2.GaussianBlur(cv2.dilate(imask, np.ones((9,9), np.uint8), iterations=1), (11,11), 3.0)
            isoft = cv2.GaussianBlur(imask, (7,7), 2.0)
            base = out.astype(np.float32) * (1.0 - 0.34*np.clip(wrim - isoft*0.5, 0, 1)[..., None])
            refl = cv2.GaussianBlur(cv2.resize(cv2.flip(bg[:max(30, int(H*0.55)), :], 0), (x2-x1, y2-y1)).astype(np.float32), (5,3), 1.2)
            wtex = refl*0.68 + np.array([200.0, 195.0, 185.0], dtype=np.float32)*0.22
            mroi = isoft[y1:y2, x1:x2][..., None]*0.82
            base[y1:y2, x1:x2] = base[y1:y2, x1:x2]*(1.0-mroi) + wtex*mroi
            pbox = (31, ((x1+x2)/2)/W, ((y1+y2)/2)/H, (x2-x1)/W, (y2-y1)/H)
            save_sample(np.clip(base, 0, 255).astype(np.uint8), [b for b in base_b if box_iou_xywh((b[1],b[2],b[3],b[4]), (pbox[1],pbox[2],pbox[3],pbox[4]))<0.25]+[pbox], 'puddle_street', idx)
    for idx in range(1600):
        bg, base_b = street_bg_pool[(idx*3) % len(street_bg_pool)]
        H, W = bg.shape[:2]; out = bg.copy(); is_g = (idx % 2 == 1); tcid = 29 if is_g else 28
        hp = max(36, int(H*random.uniform(0.08, 0.28))); wp = max(20, int(round(hp*random.uniform(0.44, 0.56))))
        if wp >= W-10 or hp >= H-10: continue
        patch = np.full((hp, wp, 3), int(random.uniform(24, 52)), dtype=np.uint8)
        cxp, cyt, cyb, rp = wp//2, int(hp*0.28), int(hp*0.72), max(6, int(min(wp*0.36, hp*0.18)))
        cv2.circle(patch, (cxp, cyt), rp, (12,12,12), -1); cv2.circle(patch, (cxp, cyb), rp, (12,12,12), -1)
        cc = (30, 240, 40) if is_g else (30, 30, 245); cy_a = cyb if is_g else cyt
        cv2.circle(patch, (cxp, cy_a), rp, cc, -1)
        x0, y0 = random.randint(4, W-wp-4), random.randint(4, max(5, int(H*0.58)-hp))
        out[y0:y0+hp, x0:x0+wp] = patch
        sbox = (tcid, (x0+wp/2)/W, (y0+hp/2)/H, wp/W, hp/H)
        save_sample(out, [b for b in base_b if box_iou_xywh((b[1],b[2],b[3],b[4]), (sbox[1],sbox[2],sbox[3],sbox[4]))<0.20]+[sbox], 'ped_signal', idx)

    # [7/8] Çift Dev Öğretmen (YOLO11x + YOLOv8x-OIV7)
    log(f'=== [7/8] Çift Dev Öğretmen Eş-Etiketleme ({len(colabel_candidates)} kare) ===')
    COCO_ID_TO_BV40 = {0:14,1:18,2:15,3:19,5:16,7:17,9:11,10:10,11:12,13:4,15:21,16:20,24:22,26:22,28:22,39:24,41:25,56:4,57:5,58:27,59:8,60:3,62:26,63:26,67:26,72:7}
    non_coco = [(ip, lp) for ip, lp in colabel_candidates if not ip.name.startswith('coco_')]
    tc = YOLO('yolo11x.pt')
    for st in range(0, len(non_coco), 64):
        batch = non_coco[st:st+64]
        for (ip, lp), r in zip(batch, tc.predict([str(p[0]) for p in batch], imgsz=640, conf=0.48, iou=0.50, device=0, verbose=False)):
            if r.boxes is None or len(r.boxes)==0: continue
            ex_b = [(int(ps[0]), float(ps[1]), float(ps[2]), float(ps[3]), float(ps[4])) for ln in lp.read_text().splitlines() for ps in [ln.split()] if len(ps)>=5]
            chg = False
            for cid, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                if int(cid) in COCO_ID_TO_BV40 and xy[2]>=0.014 and xy[3]>=0.014 and not any(box_iou_xywh(xy, eb[1:])>0.32 for eb in ex_b):
                    ex_b.append((COCO_ID_TO_BV40[int(cid)], float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3]))); chg = True
            if chg: lp.write_text('\n'.join([f'{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}' for c,cx,cy,bw,bh in ex_b])+'\n')
    del tc; torch.cuda.empty_cache()

    OIV_ARCH = {'Stairs':(0,0.58),'Door':(1,0.48),'Window':(2,0.48),'Table':(3,0.48),'Desk':(3,0.48),'Countertop':(3,0.50),'Coffee table':(3,0.48),'Shelf':(6,0.46),'Bookcase':(6,0.46),'Cabinetry':(7,0.46),'Wardrobe':(7,0.46),'Closet':(7,0.46),'Cupboard':(7,0.46),'Chest of drawers':(7,0.46),'Fence':(9,0.48),'Porch':(9,0.50),'Street light':(10,0.48),'Traffic sign':(10,0.48),'Waste container':(13,0.48),'Box':(23,0.46),'Carton':(23,0.46),'Cart':(37,0.46),'Wheelchair':(37,0.46)}
    toiv = YOLO('yolov8x-oiv7.pt')
    omap = {int(oid): OIV_ARCH[onm] for oid, onm in toiv.names.items() if onm in OIV_ARCH}
    for st in range(0, len(colabel_candidates), 64):
        batch = colabel_candidates[st:st+64]
        for (ip, lp), r in zip(batch, toiv.predict([str(p[0]) for p in batch], imgsz=640, conf=0.46, iou=0.50, device=0, verbose=False)):
            if r.boxes is None or len(r.boxes)==0: continue
            ex_b = [(int(ps[0]), float(ps[1]), float(ps[2]), float(ps[3]), float(ps[4])) for ln in lp.read_text().splitlines() for ps in [ln.split()] if len(ps)>=5]
            chg = False
            for cid, cf, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.conf.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                if int(cid) in omap and float(cf)>=omap[int(cid)][1] and xy[2]>=0.015 and xy[3]>=0.015 and not any(box_iou_xywh(xy, eb[1:])>0.32 for eb in ex_b):
                    ex_b.append((omap[int(cid)][0], float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3]))); chg = True
            if chg: lp.write_text('\n'.join([f'{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}' for c,cx,cy,bw,bh in ex_b])+'\n')
    del toiv; torch.cuda.empty_cache()

    # [8/8] Repeat-Factor Balancing & Drive Cache
    cls_cnt, trecs = defaultdict(int), []
    for ip in sorted((OUT_DIR / 'images' / 'train').glob('*.jpg')):
        lp = OUT_DIR / 'labels' / 'train' / f'{ip.stem}.txt'
        cids = set()
        for ln in (lp.read_text().splitlines() if lp.exists() else []):
            ps = ln.split()
            if len(ps)>=5: c = int(ps[0]); cids.add(c); cls_cnt[c] += 1
        trecs.append((ip.as_posix(), cids))
    crep = {c: (3 if cls_cnt[c]<750 else (2 if cls_cnt[c]<1600 else 1)) for c in range(40)}
    blines, cseen = [], 0
    for ips, cids in trecs:
        if not cids: blines.append(ips)
        elif cids.issubset({14, 15}):
            cseen += 1
            if cseen <= 1800: blines.append(ips)
        else: blines.extend([ips] * max(crep[c] for c in cids))
    random.shuffle(blines)
    (OUT_DIR / 'train_balanced.txt').write_text('\n'.join(blines)+'\n')

    vimgs = sorted((OUT_DIR / 'images' / 'val').glob('*.jpg')); random.shuffle(vimgs)
    vcseen, vlines, hn_k = defaultdict(int), [], 0
    for ip in vimgs:
        lp = OUT_DIR / 'labels' / 'val' / f'{ip.stem}.txt'
        cids = {int(ln.split()[0]) for ln in lp.read_text().splitlines() if len(ln.split())>=5} if lp.exists() else set()
        if not cids:
            if hn_k < 160: vlines.append(ip.as_posix()); hn_k += 1
        elif any(vcseen[c] < 140 for c in cids):
            vlines.append(ip.as_posix())
            for c in cids: vcseen[c] += 1
    (OUT_DIR / 'val_clean.txt').write_text('\n'.join(vlines)+'\n')
    (OUT_DIR / 'bv40_v3.yaml').write_text('\n'.join([f'path: {OUT_DIR.as_posix()}', 'train: train_balanced.txt', 'val: val_clean.txt', 'nc: 40', 'names:'] + [f'  {i}: {nm}' for i, nm in enumerate(BV40_CLASSES)])+'\n')
    shutil.rmtree(RAW_DIR, ignore_errors=True)
    log(f'[OK] Veri seti hazır (dengeli_train={len(blines)}, val={len(vlines)})! Google Drive önbelleğine arşivleniyor...')
    with tarfile.open(DS_TAR_CACHE, 'w') as tf:
        tf.add(str(OUT_DIR), arcname='bv40_v3')
    log('[OK] Veri seti Google Drive önbelleğine kaydedildi (bir daha asla yeniden indirilmesine gerek yok!).')