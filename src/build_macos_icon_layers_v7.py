"""v7: 合并前后片为单一文件夹图层，消除 Liquid Glass 在切分边界产生的白色细线。
仅改动文件夹图层的图层结构；标签图层字节级复用 v6；icon.json 渲染参数不变。
"""
import json
import shutil
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path("/Users/pcrzot/WorkBuddy/2026-11-26-21-49-17/outputs")
V6 = ROOT / "iconcomposer" / "AppIcon6.icon"
ICON = ROOT / "iconcomposer" / "AppIcon7.icon"
ASSETS = ICON / "Assets"
ASSETS.mkdir(parents=True, exist_ok=True)

SYSTEM_FOLDER = ROOT / "system_folder.iconset" / "icon_512x512@2x.png"

C = 1024
LEFT, TOP, FW, FH = 131, 213, 762, 598  # 与 v6 完全一致

# 系统原件 + 底部 12% 去横带（与 v6 相同）
src = Image.open(SYSTEM_FOLDER).convert("RGBA")
sa = np.array(src)[:, :, 3]
bbox = Image.fromarray((sa > 200).astype(np.uint8) * 255).getbbox()
folder = src.crop(bbox).resize((FW, FH), Image.LANCZOS)
o = np.array(folder)
rgb = o[:, :, :3].astype(np.uint8).copy()
alpha = o[:, :, 3].astype(np.uint8)
y0 = int(0.88 * FH)
visible = alpha[y0 - 24:y0] > 200
anchor = np.median(rgb[y0 - 24:y0][visible], axis=0).astype(float)
for y in range(y0, FH):
    t = (y - y0) / max(1, FH - 1 - y0)
    base = anchor * (1.0 - 0.06 * t)
    mask = alpha[y] > 0
    rgb[y][mask] = np.clip(base, 0, 255).astype(np.uint8)

# 关键改动：单一文件夹图层，不再按 SPLIT_Y 拆前后片。
# RGB 原样保留系统原图的前后片颜色（上浅下深），alpha 用原图完整轮廓。
folder_layer = Image.fromarray(np.dstack([rgb, alpha]), "RGBA")
canvas = Image.new("RGBA", (C, C), (0, 0, 0, 0))
canvas.alpha_composite(folder_layer, (LEFT, TOP))
canvas.save(ASSETS / "l_folder.png")

# 标签图层字节级复用 v6，绝不改动
shutil.copyfile(V6 / "Assets" / "l_tag.png", ASSETS / "l_tag.png")
Image.new("RGBA", (C, C), (0, 0, 0, 0)).save(ASSETS / "l_card.png")

layers = []
for name, key in [("l_tag.png", "tag"), ("l_folder.png", "folder"),
                  ("l_card.png", "card")]:
    layers.append({
        "glass": False,
        "image-name": name,
        "name": key,
        "opacity": 1.0,
        "position": {"scale": 1, "translation-in-points": [0, 0]},
    })

# 渲染参数与 v6 完全一致
doc = {
    "features": [],
    "fill": {"solid": "srgb:1.00000,1.00000,1.00000,1.00000"},
    "groups": [{
        "blur-material": None,
        "layers": layers,
        "lighting": "individual",
        "name": "内容",
        "shadow": {"kind": "neutral", "opacity": 0.22},
        "specular": True,
        "translucency": {"enabled": True, "value": 0.10},
    }],
    "supported-platforms": {"squares": ["macOS"]},
}
(ICON / "icon.json").write_text(json.dumps(doc, ensure_ascii=False, indent=2), encoding="utf-8")

print("icon:", ICON)
print("folder:", (LEFT, TOP, FW, FH), "layers:", [l["name"] for l in layers])
print("tag layer identical to v6:",
      (V6 / "Assets" / "l_tag.png").read_bytes() == (ASSETS / "l_tag.png").read_bytes())
