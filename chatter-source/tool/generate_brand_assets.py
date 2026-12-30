from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "android" / "app" / "src" / "main" / "res"
SIZES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}

def make_icon(size=1024):
    scale = 2
    n = size * scale
    im = Image.new("RGB", (n, n))
    px = im.load()
    for y in range(n):
        for x in range(n):
            t = (x / n * .58 + y / n * .42)
            px[x, y] = (int(5 + 108 * t), int(112 - 105 * t), int(255 - 20 * t))
    d = ImageDraw.Draw(im)
    d.ellipse((n*.31,n*.13,n*.91,n*.72), fill=(0,202,239))
    d.polygon([(n*.69,n*.61),(n*.91,n*.72),(n*.76,n*.48)], fill=(0,202,239))
    d.ellipse((n*.09,n*.22,n*.77,n*.80), fill=(255,255,255))
    d.polygon([(n*.19,n*.68),(n*.12,n*.91),(n*.39,n*.77)], fill=(255,255,255))
    for x in (.30,.43,.56):
        r=n*.032
        d.ellipse((n*x-r,n*.50-r,n*x+r,n*.50+r), fill=(23,53,238))
    d.arc((n*.58,n*.49,n*.88,n*.82), 180, 360, fill=(255,255,255), width=int(n*.055))
    d.rounded_rectangle((n*.56,n*.66,n*.91,n*.91), radius=int(n*.055), fill=(255,255,255))
    d.ellipse((n*.705,n*.735,n*.765,n*.795), fill=(23,53,238))
    d.polygon([(n*.718,n*.78),(n*.752,n*.78),(n*.77,n*.85),(n*.70,n*.85)], fill=(23,53,238))
    return im.resize((size,size), Image.Resampling.LANCZOS)

def font(size, bold=False):
    candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation2/LiberationSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf",
    ]
    for candidate in candidates:
        if Path(candidate).exists():
            return ImageFont.truetype(candidate, size)
    return ImageFont.load_default()

def make_feature_graphic():
    width, height = 1024, 500
    image = Image.new("RGB", (width, height))
    pixels = image.load()
    for y in range(height):
        for x in range(width):
            t = min(1.0, .72 * x / width + .28 * y / height)
            pixels[x, y] = (int(8 + 45*t), int(25 + 20*t), int(94 + 132*t))
    draw = ImageDraw.Draw(image)
    draw.ellipse((720, -110, 1130, 300), fill=(0, 157, 220))
    draw.ellipse((790, 230, 1120, 560), fill=(84, 69, 226))
    draw.rounded_rectangle((640, 122, 960, 370), radius=48, fill=(255,255,255))
    draw.rounded_rectangle((740, 55, 986, 235), radius=44, fill=(0,205,231))
    draw.polygon([(785,205),(754,265),(840,222)], fill=(0,205,231))
    draw.polygon([(875,335),(930,394),(925,335)], fill=(255,255,255))
    for x in (725, 785, 845):
        draw.ellipse((x, 224, x+24, 248), fill=(31,55,192))
    draw.rounded_rectangle((700, 278, 900, 300), radius=11, fill=(219,227,250))
    draw.rounded_rectangle((700, 316, 858, 338), radius=11, fill=(219,227,250))
    draw.text((64, 55), "MICKEY CHATBOX", font=font(22, True), fill=(184,230,255))
    draw.text((64, 138), "Your conversations.", font=font(48, True), fill=(255,255,255))
    draw.text((64, 202), "Your space.", font=font(54, True), fill=(255,255,255))
    draw.text((68, 315), "On-device chat history", font=font(25, True), fill=(255,255,255))
    draw.text((68, 360), "User-controlled backups", font=font(25, True), fill=(210,229,255))
    return image

icon = make_icon()
for density, size in SIZES.items():
    folder = RES / f"mipmap-{density}"
    folder.mkdir(parents=True, exist_ok=True)
    icon.resize((size,size), Image.Resampling.LANCZOS).save(folder / "ic_launcher.png", optimize=True)
assets = ROOT / "assets"
assets.mkdir(parents=True, exist_ok=True)
icon.resize((512,512), Image.Resampling.LANCZOS).save(assets / "chatter-icon.png", optimize=True)
store = ROOT / "store"
store.mkdir(parents=True, exist_ok=True)
icon.resize((512,512), Image.Resampling.LANCZOS).convert("RGBA").save(store / "google-play-icon-512.png", optimize=True)
make_feature_graphic().save(store / "google-play-feature-graphic.png", optimize=True)
print("Generated Android launcher icons plus 512x512 Play icon and 1024x500 feature graphic.")

# iPhone/iPad browser Home Screen icons and PWA manifest.
web_icons = ROOT / "web" / "icons"
web_icons.mkdir(parents=True, exist_ok=True)
icon.resize((192,192), Image.Resampling.LANCZOS).save(web_icons / "Icon-192.png", optimize=True)
icon.resize((512,512), Image.Resampling.LANCZOS).save(web_icons / "Icon-512.png", optimize=True)
icon.resize((180,180), Image.Resampling.LANCZOS).save(web_icons / "apple-touch-icon.png", optimize=True)
(web_icons.parent / "manifest.json").write_text(
    """{
  "name": "Mickey Chatbox",
  "short_name": "Mickey Chatbox",
  "start_url": "./",
  "scope": "./",
  "display": "standalone",
  "orientation": "portrait",
  "background_color": "#f7f7fc",
  "theme_color": "#7167e8",
  "icons": [
    {"src": "icons/Icon-192.png", "sizes": "192x192", "type": "image/png"},
    {"src": "icons/Icon-512.png", "sizes": "512x512", "type": "image/png"}
  ]
}
""",
    encoding="utf-8",
)
