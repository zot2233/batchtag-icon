# v3: 系统原生文件夹编译图直接贴 + SF Symbols tag.fill 矢量标签
# 形状、渐变、底部细纹全用系统原图，不再自绘或去带；只叠加标签
from PIL import Image
import numpy as np, os

C = 1024
OUT = "Assets3"
os.makedirs(OUT, exist_ok=True)

# 系统原生文件夹原图（GenericFolderIcon 1024），自带浅蓝渐变/白条/圆角
# 2026-11-29 诊断：本文件与 CoreTypes GenericFolderIcon.icns 的 ic10 块逐字节一致。
# 底部细纹为系统自带；deband 单行下拉会制造竖向条纹+角部渗色，已废除，禁再抹。
FOLDER = Image.open("sys_folder_original_1024.png").convert("RGBA")
# 缩放系统原图到参考留白比例（左右各 29/226 ≈ 0.128），避免 squircle 裁切
_orig = FOLDER
_ys, _xs = np.where(np.array(_orig)[:, :, 3] > 200)
_ow = _xs.max() - _xs.min() + 1
# 按 iPhone 参考图：文件夹宽占内容区 98.7%，内容区≈画布 80%
_target_w = int(C * 0.794)
_scale = _target_w / _ow
_nw, _nh = int(_ow * _scale), int((_ys.max() - _ys.min() + 1) * _scale)
_scaled = _orig.crop((_xs.min(), _ys.min(), _xs.max() + 1, _ys.max() + 1)).resize((_nw, _nh), Image.LANCZOS)
FOLDER = Image.new("RGBA", (C, C), (0, 0, 0, 0))
FOLDER.alpha_composite(_scaled, ((C - _nw) // 2, (C - _nh) // 2))

fa = np.array(FOLDER)
fys, fxs = np.where(fa[:, :, 3] > 200)
FX0, FX1, FY0, FY1 = fxs.min(), fxs.max(), fys.min(), fys.max()
FW, FH = FX1 - FX0 + 1, FY1 - FY0 + 1

# 矢量标签源（SF Symbols tag.fill 系统渲染，1024）
TAG_SRC = Image.open("矢量标签_sys.png").convert("RGBA")


def make_tag(color, ref_w_ratio=0.417):  # cx/cy 死参已删(审查P3 2026-11-29)：从未被引用，几何固定锚定文件夹 bbox
    """按参考比例生成标签层：宽=文件夹宽*0.417，精灵偏心已反推校正"""
    src = TAG_SRC
    a = np.array(src)[:, :, 3]
    ys, xs = np.where(a > 8)
    src = src.crop((xs.min(), ys.min(), xs.max() + 1, ys.max() + 1))
    # 矢量源接近正方形；精灵实心占比高，不再需要 1.5 倍补偿
    TW = int(ref_w_ratio * FW)
    TH = int(TW * src.height / src.width)
    t = src.resize((TW, TH), Image.LANCZOS)
    arr = np.array(t)
    arr[:, :, 0], arr[:, :, 1], arr[:, :, 2] = color
    t = Image.fromarray(arr, "RGBA")
    cv = Image.new("RGBA", (C, C), (0, 0, 0, 0))
    # 精灵内部偏心反推：目标中心 0.498/0.596 -> 贴图参数 0.379/0.666
    cx = int(FX0 + 0.499 * FW)
    cy = int(FY0 + 0.599 * FH)
    # 2026-11-29：不再把阴影画进 PNG——手画阴影(blur8/offset+7/16%)撑大图层不透明边界，
    # 玻璃底板/选择框因此比标签大一圈且不等比；组阴影(icon.json shadow neutral 0.35)接管。
    cv.alpha_composite(t, (cx - t.width // 2, cy - t.height // 2))
    return cv


def recolor(folder, mode):
    """按外观重着色系统原图：light 原样；dark 深蓝亮蓝；mono 灰阶"""
    a = np.array(folder).astype(float)
    if mode == "light":
        return folder
    lum = (a[:, :, :3] * np.array([0.299, 0.587, 0.114])).sum(2)
    if mode == "mono":
        # 系统单色观感：浅灰蓝 -> 灰白，折页/面板分层
        gray = np.clip(120 + lum * 0.45, 0, 235)
        a[:, :, 0] = gray * 0.99
        a[:, :, 1] = gray
        a[:, :, 2] = np.clip(gray * 1.03, 0, 255)
    elif mode == "dark":
        # 深蓝渐变：亮部保留亮蓝，整体压暗偏深蓝
        a[:, :, 0] = np.clip(lum * 0.06, 0, 255)
        a[:, :, 1] = np.clip(20 + lum * 0.52, 0, 255)
        a[:, :, 2] = np.clip(60 + lum * 0.76, 0, 255)
    return Image.fromarray(np.clip(a, 0, 255).astype(np.uint8), "RGBA")


def save(prefix, card_rgb, folder, tag_color, mode="light"):
    im = Image.new("RGBA", (C, C), tuple(card_rgb) + (255,))
    im.save(f"{OUT}/{prefix}card.png")
    # light 只保存保持宽高比缩放后的系统原图；dark/mono 才进入 recolor。
    folder_image = folder if mode == "light" else recolor(folder, mode)
    folder_image.save(f"{OUT}/{prefix}folder_back.png")
    Image.new("RGBA", (C, C), (0, 0, 0, 0)).save(f"{OUT}/{prefix}folder_front.png")
    make_tag(tag_color).save(f"{OUT}/{prefix}tag.png")


def save_previews():
    """按 card、folder_back、folder_front、tag 顺序合成 1024 RGBA 预览。"""
    os.makedirs("out", exist_ok=True)
    for mode, prefix in (("l", "l_"), ("d", "d_"), ("m", "m_")):
        preview = Image.new("RGBA", (C, C), (0, 0, 0, 0))
        for layer in ("card", "folder_back", "folder_front", "tag"):
            with Image.open(f"{OUT}/{prefix}{layer}.png") as image:
                preview.alpha_composite(image.convert("RGBA"))
        preview.save(f"out/v5_preview_{mode}.png")

    with Image.open(f"{OUT}/l_folder_back.png") as folder:
        bbox = folder.convert("RGBA").getbbox()
        if bbox is None:
            raise ValueError("light folder has no visible pixels")
        folder.crop(bbox).save("out/v5_crop_l.png")
        print("crop bbox", bbox, "size", (bbox[2] - bbox[0], bbox[3] - bbox[1]))


# 浅色/深色：标签色已锁定（用户 2026-11-29 定稿系统蓝族；灰蓝试验作废）
save("l_", (255, 255, 255), FOLDER, (0x0A, 0x84, 0xFF))
save("d_", (0x1C, 0x1C, 0x1E), FOLDER, (0x5E, 0xC8, 0xFF), "dark")
# 单色：系统原图 + 中灰标签（123,124,128＝旧灰蓝亮度映射，浅灰文件夹上可读；2026-11-29 可读性优化，原近白 0xE8E8EC）
save("m_", (0x20, 0x20, 0x22), FOLDER, (123, 124, 128), "mono")

save_previews()
print("ok FW,FH", FW, FH, "bbox", FX0, FY0, FX1, FY1)
