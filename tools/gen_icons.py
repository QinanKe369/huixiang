# -*- coding: utf-8 -*-
"""生成回响 App 全套启动图标（包豪斯侧脸·定稿版）
构图：米纸底 + 大圆三色面(紫/金上半、红下半) + 金面上米色圆点眼 + 赭米方块配重 + 天青绿底弧
输出 assets/brand/mipmap-*/：ic_launcher(圆角方), ic_launcher_round(圆), ic_bg(自适应底), ic_fg(自适应前层)
"""
import os
from PIL import Image, ImageDraw

# 设计坐标基于 160x160 单位
C = dict(bg=(240, 233, 220), red=(191, 65, 54), purple=(92, 78, 125),
         gold=(201, 162, 39), eye=(240, 233, 220), sq=(201, 185, 153),
         teal=(143, 191, 181))

def draw_face(d, s):
    """在 draw 上按缩放系数 s 画定稿构图（160 单位坐标系）"""
    f = lambda v: v * s
    # 天青绿底弧（下半圆）
    d.pieslice([f(42), f(78), f(118), f(154)], 0, 180, fill=C['teal'])
    # 大圆：红底
    d.ellipse([f(34), f(20), f(126), f(112)], fill=C['red'])
    # 左上四分之一紫
    d.pieslice([f(34), f(20), f(126), f(112)], 180, 270, fill=C['purple'])
    # 右上四分之一金
    d.pieslice([f(34), f(20), f(126), f(112)], 270, 360, fill=C['gold'])
    # 眼睛：金面上的米色圆点
    d.ellipse([f(94), f(37), f(108), f(51)], fill=C['eye'])
    # 配重方块：赭米色
    d.rectangle([f(116), f(86), f(130), f(100)], fill=C['sq'])

def legacy_icon(size, round_mask=False):
    ss = 4  # 超采样抗锯齿
    big = size * ss
    unit = big / 160.0
    img = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # 米纸底圆角方
    r = 20 * unit
    d.rounded_rectangle([0, 0, big, big], radius=r, fill=C['bg'])
    draw_face(d, unit)
    if round_mask:
        mask = Image.new('L', (big, big), 0)
        ImageDraw.Draw(mask).ellipse([0, 0, big, big], fill=255)
        img.putalpha(mask)
    return img.resize((size, size), Image.LANCZOS)

def adaptive_fg(size):
    """自适应前层：构图居中，留安全区（内容占约 61%）"""
    ss = 4
    big = size * ss
    img = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    # 构图在 160 单位里横跨 x:34-130, y:20-154 → 内容框约 96x134
    # 让内容高度 = size*0.61
    unit = (big * 0.61) / 134.0
    # 构图中心 (82, 87)（x 中点 (34+130)/2, y 中点 (20+154)/2）
    cx, cy = big / 2, big / 2
    ox = cx - 82 * unit
    oy = cy - 87 * unit
    face = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    ImageDraw.Draw(face).translate = None  # placeholder, use offset draw below
    df = ImageDraw.Draw(face)
    # 在偏移后的坐标系里画
    class _Off:
        def __init__(self, draw, ox, oy): self.d, self.ox, self.oy = draw, ox, oy
        def pieslice(self, b, a1, a2, fill): self.d.pieslice([b[0]+self.ox, b[1]+self.oy, b[2]+self.ox, b[3]+self.oy], a1, a2, fill=fill)
        def ellipse(self, b, fill): self.d.ellipse([b[0]+self.ox, b[1]+self.oy, b[2]+self.ox, b[3]+self.oy], fill=fill)
        def rectangle(self, b, fill): self.d.rectangle([b[0]+self.ox, b[1]+self.oy, b[2]+self.ox, b[3]+self.oy], fill=fill)
    draw_face(_Off(df, ox, oy), unit)
    img.alpha_composite(face)
    return img.resize((size, size), Image.LANCZOS)

def adaptive_bg(size):
    return Image.new('RGBA', (size, size), C['bg'] + (255,))

OUT = os.path.join(os.path.dirname(__file__), '..', 'assets', 'brand')
densities = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}
base_legacy = 48
base_adaptive = 108
for name, mult in densities.items():
    p = os.path.join(OUT, f'mipmap-{name}')
    os.makedirs(p, exist_ok=True)
    legacy_icon(round(base_legacy * mult), False).save(os.path.join(p, 'ic_launcher.png'))
    legacy_icon(round(base_legacy * mult), True).save(os.path.join(p, 'ic_launcher_round.png'))
    adaptive_fg(round(base_adaptive * mult)).save(os.path.join(p, 'ic_fg.png'))
    adaptive_bg(round(base_adaptive * mult)).save(os.path.join(p, 'ic_bg.png'))
    print(f'mipmap-{name}: done')
print('ALL OK')
