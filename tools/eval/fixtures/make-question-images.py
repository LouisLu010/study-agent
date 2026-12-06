"""Recreate the synthetic Chinese math-question JPEGs used by --multimodal.

Usage: python3 make-question-images.py --font /path/to/CJK-font.ttc
Requires Pillow; no network or external model is used.
"""
import argparse
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--font", default="/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc")
    args = parser.parse_args()
    font = ImageFont.truetype(args.font, 37)
    image = Image.new("RGB", (1500, 415), "white")
    draw = ImageDraw.Draw(image)
    draw.text((48, 35), "已知抛物线 y=x² 与直线 y=mx+2 相交于点 P、Q，", font=font, fill="black")
    prefix = "另有 A("
    line_y = 110
    draw.text((48, line_y), prefix, font=font, fill="black")
    after_prefix = 48 + draw.textlength(prefix, font=font)
    draw.text((after_prefix, line_y), "−1, 1)、B(2, 4)。", font=font, fill="black")
    draw.text((48, 191), "(1) 求 P、Q 的横坐标之和。", font=font, fill="black")
    draw.text((48, 266), "(2) 若 A、B、P、Q 为四个不同的点且共圆，求 m。", font=font, fill="black")
    directory = Path(__file__).parent
    image.save(directory / "concyclic-clear.jpg", quality=95)
    # Deliberately obscure only the sign; the remaining problem is identical.
    obscured = image.copy()
    mask = ImageDraw.Draw(obscured)
    box = draw.textbbox((after_prefix, line_y), "−", font=font)
    mask.rectangle((box[0] - 2, box[1] - 5, box[2], box[3] + 5), fill=(180, 180, 180))
    obscured.save(directory / "concyclic-obscured.jpg", quality=95)


if __name__ == "__main__":
    main()
