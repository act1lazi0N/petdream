"""Tải ảnh thú cưng thật (giấy phép tự do) từ Wikimedia Commons cho 30 hồ sơ seed.

Chạy:  python scripts/scrape_pet_photos.py            # tải ảnh còn thiếu
       python scripts/scrape_pet_photos.py --force    # tải lại toàn bộ

Kết quả:
- src/PetDream.Web/Images/pets/photos/<ma>-<n>.jpg  (vuông 800x800, JPEG)
- src/PetDream.Web/Images/pets/photos/credits.json  (tác giả, giấy phép, nguồn)
- docs/catalog-assets.md                             (bảng ghi nguồn)

Chỉ nhận ảnh CC0 / Public domain / CC BY / CC BY-SA. Mỗi ảnh ghi rõ tác giả và giấy phép.
Cần Pillow: python -m pip install pillow
"""
import argparse
import html
import io
import json
import re
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

from PIL import Image, ImageOps

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "src" / "PetDream.Web" / "Images" / "pets" / "photos"
DOC = ROOT / "docs" / "catalog-assets.md"
API = "https://commons.wikimedia.org/w/api.php"
UA = "PetDreamCatalogScraper/1.0 (educational project; python-urllib)"
SIZE = 800
PER_PET = 2  # ảnh chính + 1 ảnh gallery

# Mã hồ sơ -> (giống, truy vấn Commons, danh sách tên tệp Commons cần bỏ qua)
PETS = {
    "CHO-001": ("Poodle nâu", "brown poodle", []),
    "CHO-002": ("Golden Retriever", "golden retriever puppy", []),
    "CHO-003": ("Corgi", "pembroke welsh corgi", []),
    "CHO-004": ("Husky", "siberian husky portrait", ["File:Keeshond Siberian Husky crossbreed puppy.jpg", "File:Inzell 2017 Kat A1 ZBYSZEK Kunert -9513.jpg"]),
    "CHO-005": ("Phốc Sóc", "pomeranian dog", []),
    "CHO-006": ("Beagle", "beagle dog portrait", []),
    "CHO-007": ("Samoyed", "samoyed dog", []),
    "CHO-008": ("Shiba Inu", "shiba inu dog", []),
    "CHO-009": ("Bulldog Pháp", "french bulldog portrait", ["File:Two French bulldogs swimming in life jackets.jpg", "File:French bulldog in life jacket.jpg"]),
    "CHO-010": ("Border Collie", "border collie dog portrait", []),
    "MEO-001": ("Anh lông ngắn", "british shorthair cat", []),
    "MEO-002": ("Ba Tư", "persian longhair cat", ["File:Cat playing with a lizard.jpg", "File:Astrolabe-Persian-18C.jpg", "File:Traditional Persian with a 'ABSCESS SWELLING' on chin.'THE BEARDED LADY CAT..jpg"]),
    "MEO-003": ("Scottish Fold", "scottish fold cat", ["File:Scottish fold cat named Oreo.jpg"]),
    "MEO-004": ("Xiêm", "siamese cat", ["File:Naro, blue-eyed cross-siamese cat, at Josselin 04.jpg"]),
    "MEO-005": ("Mèo ta vàng", "orange tabby kitten", ["File:Tabby cats of Ōizumi Ryokuchi Park, January 2019 - 8816.jpg", "File:Ginger cat on the street07.jpg", "File:Ginger cat on the street.jpg"]),
    "MEO-006": ("Maine Coon", "maine coon cat", []),
    "MEO-007": ("Ragdoll", "ragdoll cat", []),
    "MEO-008": ("Mèo ta đen", "black cat yellow eyes", ["File:Cat November 2010-1a.jpg", "File:Felis catus-cat on snow.jpg"]),
    "MEO-009": ("Mèo tam thể", "calico cat", []),
    "MEO-010": ("Bengal", "bengal cat", []),
    "HAMSTER-001": ("Syrian vàng", "golden syrian hamster", ["File:Baby Hamster - 2 Weeks Old.jpg"]),
    "HAMSTER-002": ("Winter White", "winter white dwarf hamster", []),
    "HAMSTER-003": ("Roborovski", "roborovski hamster", []),
    "HAMSTER-004": ("Campbell", "campbell dwarf hamster", []),
    "HAMSTER-005": ("Syrian kem", "cream syrian hamster", []),
    "HAMSTER-006": ("Syrian đen trắng", "syrian hamster pet", []),
    "HAMSTER-007": ("Roborovski nâu", "Phodopus roborovskii", []),
    "HAMSTER-008": ("Winter White ngọc trai", "Phodopus sungorus pearl", []),
    "HAMSTER-009": ("Syrian chocolate", "Mesocricetus auratus hamster", []),
    "HAMSTER-010": ("Campbell xám trắng", "Phodopus campbelli", []),
}

LICENSE_OK = re.compile(r"^(CC0|Public domain|PD|CC BY(-SA)? [0-9.]+)", re.I)
BAD_WORDS = re.compile(r"skull|skeleton|drawing|illustration|stamp|map|logo|statue|toy|dead|astrolabe|carpet|rug|x-ray|svg", re.I)


def api(params):
    params = dict(params, format="json", formatversion="2")
    url = API + "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def strip_html(value):
    return html.unescape(re.sub(r"<[^>]+>", "", value or "")).strip()


def candidates(query, skip):
    data = api({
        "action": "query", "generator": "search", "gsrnamespace": 6, "gsrlimit": 40,
        "gsrsearch": f"{query} filetype:bitmap",
        "prop": "imageinfo", "iiprop": "url|size|mime|extmetadata", "iiurlwidth": 1000,
    })
    pages = sorted(data.get("query", {}).get("pages", []), key=lambda p: p.get("index", 0))
    for page in pages:
        title = page["title"]
        if title in skip or BAD_WORDS.search(title):
            continue
        info = (page.get("imageinfo") or [{}])[0]
        if info.get("mime") != "image/jpeg" or min(info.get("width", 0), info.get("height", 0)) < 600:
            continue
        meta = info.get("extmetadata", {})
        lic = strip_html(meta.get("LicenseShortName", {}).get("value"))
        if not LICENSE_OK.match(lic):
            continue
        ratio = info["width"] / info["height"]
        if not 0.6 <= ratio <= 1.9:
            continue
        yield {
            "title": title,
            "thumb": info.get("thumburl") or info["url"],
            "page": info.get("descriptionurl"),
            "author": strip_html(meta.get("Artist", {}).get("value"))[:120] or "Không rõ",
            "license": lic,
        }


def download_square(url, dest):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                raw = r.read()
            break
        except urllib.error.HTTPError as e:
            if e.code != 429 or attempt == 3:
                raise
            time.sleep(5 * (attempt + 1))
    img = ImageOps.exif_transpose(Image.open(io.BytesIO(raw))).convert("RGB")
    # Cắt vuông, lệch lên trên một chút vì mặt thú cưng thường nằm phần trên ảnh.
    img = ImageOps.fit(img, (SIZE, SIZE), Image.LANCZOS, centering=(0.5, 0.4))
    img.save(dest, "JPEG", quality=84, optimize=True, progressive=True)


def write_doc(credits):
    lines = [
        "# Ảnh thú cưng catalog",
        "",
        "Ảnh chụp thật lấy từ [Wikimedia Commons](https://commons.wikimedia.org/) bằng "
        "`scripts/scrape_pet_photos.py`, chỉ nhận giấy phép CC0, Public domain, CC BY hoặc CC BY-SA. "
        "Ảnh được cắt vuông 800×800 và lưu trong `src/PetDream.Web/Images/pets/photos/`. "
        "Đây là ảnh minh họa giống loài, không phải ảnh chụp các cá thể trong hồ sơ demo.",
        "",
        "Khi dùng lại ảnh phải giữ ghi nguồn bên dưới (yêu cầu của giấy phép CC BY / CC BY-SA).",
        "",
        "| Tệp | Hồ sơ | Tác giả | Giấy phép | Nguồn |",
        "| --- | --- | --- | --- | --- |",
    ]
    for c in credits:
        author = c["author"].replace("|", "/")
        lines.append(f"| `{c['file']}` | {c['ma']} · {c['giong']} | {author} | {c['license']} | [{c['title']}]({c['page']}) |")
    lines += [
        "",
        "Ảnh do quản trị tải lên được lưu riêng trong `App_Data/Uploads` (xem README gốc).",
        "",
    ]
    with DOC.open("w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))


def save(credit_path, credits):
    ordered = [credits[k] for k in sorted(credits)]
    with credit_path.open("w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(ordered, ensure_ascii=False, indent=2) + "\n")
    return ordered


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--force", action="store_true", help="tải lại cả ảnh đã có")
    ap.add_argument("--only", nargs="*", help="chỉ tải các mã hồ sơ này, ví dụ CHO-001")
    args = ap.parse_args()

    OUT.mkdir(parents=True, exist_ok=True)
    credit_path = OUT / "credits.json"
    credits = {c["file"]: c for c in json.loads(credit_path.read_text("utf-8"))} if credit_path.exists() else {}
    used = {c["title"] for c in credits.values()}
    failed = []

    for ma, (giong, query, skip) in PETS.items():
        if args.only and ma not in args.only:
            continue
        files = [f"{ma.lower()}-{i + 1}.jpg" for i in range(PER_PET)]
        if not args.force and all((OUT / f).exists() and f in credits for f in files):
            continue
        for f in files:
            if credits.get(f):
                used.discard(credits[f]["title"])
        try:
            picks = [c for c in candidates(query, set(skip)) if c["title"] not in used][:PER_PET]
        except Exception as e:  # noqa: BLE001 - báo lỗi mạng rồi chạy tiếp hồ sơ khác
            failed.append(f"{ma}: {e}")
            continue
        if len(picks) < PER_PET:
            failed.append(f"{ma}: chỉ tìm được {len(picks)} ảnh cho '{query}'")
        for f, pick in zip(files, picks):
            try:
                download_square(pick["thumb"], OUT / f)
            except Exception as e:  # noqa: BLE001
                failed.append(f"{ma}/{f}: {e}")
                continue
            used.add(pick["title"])
            credits[f] = dict(pick, file=f, ma=ma, giong=giong)
            print(f"  {f:<22} <- {pick['title']} ({pick['license']})")
            time.sleep(1.0)  # lịch sự với máy chủ Commons
        save(credit_path, credits)

    ordered = save(credit_path, credits)
    write_doc(ordered)
    print(f"\nĐã có {len(ordered)} ảnh trong {OUT.relative_to(ROOT)}")
    if failed:
        print("Cảnh báo:\n  " + "\n  ".join(failed))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
