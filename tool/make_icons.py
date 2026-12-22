"""Icon app SERENE từ avatar cá voi (tool/make_avatar.py chạy trước).
- iOS: AppIcon = màu Đại dương; AppIcon-<màu> = icon phụ, app đổi theo màu theme.
- Android: icon thường + icon thích ứng (Android 8+).
- Windows: app_icon.ico.
Chạy: python tool/make_avatar.py && python tool/make_icons.py"""
import json
import os

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BRAND = os.path.join(ROOT, 'assets', 'brand')
ALT = ['pink', 'yellow', 'green', 'purple', 'orange']
BG = {'ocean': '#bae6fd'}


def icon(color, size):
    return Image.open(os.path.join(ROOT, 'tool', 'icons', f'icon_{color}.png')).convert('RGB').resize((size, size), Image.LANCZOS)


def rounded(im):
    m = Image.new('L', im.size, 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, im.width - 1, im.height - 1], radius=int(im.width * .225), fill=255)
    out = Image.new('RGBA', im.size, (0, 0, 0, 0))
    out.paste(im.convert('RGBA'), (0, 0), m)
    return out


def save(img, *parts):
    p = os.path.join(ROOT, *parts)
    os.makedirs(os.path.dirname(p), exist_ok=True)
    img.save(p)


# iOS: bộ chính
xc = os.path.join('ios', 'Runner', 'Assets.xcassets')
main = os.path.join(xc, 'AppIcon.appiconset')
for f in os.listdir(os.path.join(ROOT, main)):
    if f.endswith('.png'):
        dim = f[len('Icon-App-'):-len('.png')]
        px = round(float(dim.split('x')[0]) * int(dim.split('@')[1][0]))
        save(icon('ocean', px), main, f)
# iOS: icon phụ (một ảnh 1024, Xcode tự tạo các cỡ)
for c in ALT:
    d = os.path.join(xc, f'AppIcon-{c}.appiconset')
    save(icon(c, 1024), d, 'icon.png')
    with open(os.path.join(ROOT, d, 'Contents.json'), 'w', encoding='utf-8') as fh:
        json.dump({'images': [{'filename': 'icon.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}],
                   'info': {'author': 'xcode', 'version': 1}}, fh, indent=2)

# Android
res = ('android', 'app', 'src', 'main', 'res')
avatar = Image.open(os.path.join(BRAND, 'avatar_ocean.png')).convert('RGBA')
for n, k in {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}.items():
    save(rounded(icon('ocean', int(48 * k))), *res, f'mipmap-{n}', 'ic_launcher.png')
    s = int(108 * k)
    fg = Image.new('RGBA', (s, s), (0, 0, 0, 0))
    a = avatar.copy()
    a.thumbnail((int(s * .62), int(s * .62)), Image.LANCZOS)  # trong vùng an toàn 66/108
    fg.alpha_composite(a, ((s - a.width) // 2, (s - a.height) // 2))
    save(fg, *res, f'mipmap-{n}', 'ic_launcher_foreground.png')
    save(Image.new('RGB', (s, s), BG['ocean']), *res, f'mipmap-{n}', 'ic_launcher_background.png')

# Windows
rounded(icon('ocean', 256)).save(os.path.join(ROOT, 'windows', 'runner', 'resources', 'app_icon.ico'),
                                 sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print('ok')
