"""Avatar SERENE: cá voi của Whale check-in ôm một chiếc máy ảnh, đủ 6 màu theme.
Xuất: assets/brand/avatar_<màu>.png (nền trong, dùng trong app) và tool/icons/icon_<màu>.png (icon vuông có nền).
Chạy: python tool/make_avatar.py   (cần Pillow)"""
import os
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'tool', 'whale_src')
OUT = os.path.join(ROOT, 'assets', 'brand')
ICONS = os.path.join(ROOT, 'tool', 'icons')

# màu theme: (màu nút chụp / vòng ống kính, nền icon) — lấy từ bảng màu Whale check-in
COLORS = {
    'ocean': ('#0ea5e9', '#bae6fd'),
    'pink': ('#ec4899', '#fbcfe8'),
    'yellow': ('#f59e0b', '#fde68a'),
    'green': ('#22c55e', '#bbf7d0'),
    'purple': ('#8b5cf6', '#ddd6fe'),
    'orange': ('#f97316', '#fed7aa'),
}
CAM = (.36, .457, .51)           # máy ảnh: bề rộng, trái, trên (theo cỡ cá voi)
INK = (27, 34, 56, 255)        # nét viền giống tranh cá voi
CREAM = (255, 248, 236, 255)
GREY = (64, 70, 92, 255)


def hexc(h, a=255):
    h = h.lstrip('#')
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), a)


def camera(size, accent):
    """Máy ảnh hoạt hình, nét viền dày như tranh cá voi. size = chiều rộng (px)."""
    S = 4
    W, H = size * S, int(size * .78) * S
    im = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    lw = int(W * .045)
    top = int(H * .2)
    # gờ kính ngắm + nút chụp
    d.rounded_rectangle([W * .14, top - H * .14, W * .42, top + lw], radius=W * .05, fill=CREAM, outline=INK, width=lw)
    d.rounded_rectangle([W * .66, top - H * .1, W * .84, top + lw], radius=W * .04, fill=hexc(accent), outline=INK, width=lw)
    # thân máy
    d.rounded_rectangle([lw / 2, top, W - lw / 2, H - lw / 2], radius=W * .16, fill=CREAM, outline=INK, width=lw)
    # dải da tối giữa thân
    d.rectangle([lw * 1.55, top + (H - top) * .38, W - lw * 1.55, top + (H - top) * .62], fill=(232, 222, 206, 255))
    # đèn flash
    d.rounded_rectangle([W * .1, top + H * .1, W * .24, top + H * .2], radius=W * .02, fill=(255, 235, 170, 255), outline=INK, width=int(lw * .6))
    # ống kính
    cx, cy, r = W * .52, top + (H - top) * .52, (H - top) * .42
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=GREY, outline=INK, width=lw)
    r2 = r * .7
    d.ellipse([cx - r2, cy - r2, cx + r2, cy + r2], fill=hexc(accent), outline=INK, width=int(lw * .7))
    r3 = r * .42
    d.ellipse([cx - r3, cy - r3, cx + r3, cy + r3], fill=(30, 36, 60, 255))
    # ánh sáng trên kính
    d.ellipse([cx - r2 * .62, cy - r2 * .66, cx - r2 * .12, cy - r2 * .22], fill=(255, 255, 255, 220))
    d.ellipse([cx + r2 * .2, cy + r2 * .2, cx + r2 * .42, cy + r2 * .42], fill=(255, 255, 255, 150))
    return im.resize((W // S, H // S), Image.LANCZOS)


def avatar(color):
    accent, _ = COLORS[color]
    whale = Image.open(os.path.join(SRC, f'{color}.png')).convert('RGBA')
    w, h = whale.size
    pad_top = int(h * .02)
    canvas = Image.new('RGBA', (w, int(h * 1.1) + pad_top), (0, 0, 0, 0))
    canvas.alpha_composite(whale, (0, pad_top))
    cam = camera(int(w * CAM[0]), accent).rotate(8, resample=Image.BICUBIC, expand=True)
    # cá voi "ôm" máy trước vây ngực
    canvas.alpha_composite(cam, (int(w * CAM[1]), int(h * CAM[2])))
    return canvas.crop(canvas.getbbox())


def icon(color, size=1024):
    _, bg = COLORS[color]
    im = Image.new('RGBA', (size, size), hexc(bg))
    av = avatar(color)
    k = size * .8 / av.width
    av = av.resize((int(av.width * k), int(av.height * k)), Image.LANCZOS)
    im.alpha_composite(av, ((size - av.width) // 2, (size - av.height) // 2 + int(size * .03)))
    return im


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for c in COLORS:
        a = avatar(c)
        a.thumbnail((512, 512), Image.LANCZOS)
        a.save(os.path.join(OUT, f'avatar_{c}.png'))
        os.makedirs(ICONS, exist_ok=True)
        icon(c).convert('RGB').save(os.path.join(ICONS, f'icon_{c}.png'))
    print('ok')
