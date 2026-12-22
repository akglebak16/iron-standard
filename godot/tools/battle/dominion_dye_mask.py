"""Banner dye masks of the Dominion figures: which pixels are ochre cloth (red) and charcoal fields (green).

Ochre cloth, brass and leather, and the charcoal field and a black hood, share hues, and the painting has grain: a rule per
pixel leaves specks. This tool judges whole regions by their mean colour once, dominion_heraldic_art.gd only mixes by the mask.
Run from the repository root after the Dominion sheets change (numpy, scipy, Pillow):
    python3 godot/tools/battle/dominion_dye_mask.py
"""
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage

ASSETS = Path(__file__).resolve().parents[2] / "apps/godot/visuals/assets"
# sheet, frame width and height, neck line (heads above it are never dyed), smallest cloth region (brass is smaller)
SHEETS = (("dominion_heraldic", 152, 176, 88, 40), ("dominion_heraldic_cavalry", 240, 244, 111, 150))
BODY, HEADLESS, BARE, SHIELD = 0, 3, 8, 9  # rows of a sheet (PARTS and GUARD_PARTS)
SKIPPED_ROWS = (1, 4, 5)  # weapon, head, flash
SMALLEST_FIELD = 80  # the hole of a belt buckle is smaller
COLLAR = 14  # a coat's collar reaches this far above the neck line
HOOD_HUE = 0.074  # charcoal fields are yellower than this, hoods, quilted coats and saddle cloths redder


def smooth(low, high, x):
    t = np.clip((x - low) / (high - low), 0, 1)
    return t * t * (3 - 2 * t)


def hsv(rgb):
    top, low = rgb.max(-1), rgb.min(-1)
    d = top - low + 1e-9
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    hue = np.where(top == r, ((g - b) / d) % 6, np.where(top == g, (b - r) / d + 2, (r - g) / d + 4)) / 6
    return hue, (top - low) / (top + 1e-9), top


def regions(mask, keep):
    labels, count = ndimage.label(mask)
    out = np.zeros(mask.shape, bool)
    for index, box in enumerate(ndimage.find_objects(labels), 1):
        part = labels[box] == index
        if keep(box, part):
            out[box] |= part
    return out


def frame_mask(frame, neck_line, smallest):
    rgb, solid = frame[..., :3], frame[..., 3] > 0
    h, s, v = hsv(rgb)
    ochre = smooth(.066, .080, h) * (1 - smooth(.155, .175, h)) * solid
    cloth = ochre * smooth(.56, .64, s)
    body = regions(cloth > .5, lambda box, part: part.sum() >= smallest and box[0].stop > neck_line + 4)
    cloth *= ndimage.binary_dilation(body, iterations=1)
    dark = solid & (v > .13) & (v < .36) & (s < .36) & (rgb[..., 0] >= rgb[..., 2] - .012)

    def is_field(box, part):
        mean = rgb[box][part].mean(0)
        hue, _, _ = hsv(mean[None])
        return (part & dark[box]).sum() >= SMALLEST_FIELD and HOOD_HUE < hue[0] < .2

    field = regions(ndimage.binary_closing(dark) & solid, is_field)
    trim = field * (1 - cloth)
    # The seam of the two cloths is a mix of ochre and charcoal; brass of that saturation is brighter.
    share = np.clip((s - .125) / .5, 0, 1)
    near = ndimage.binary_dilation(field, iterations=2) & ndimage.binary_dilation(body, iterations=2)
    seam = near * ochre * (1 - smooth(.06, .16, v - (.20 + .42 * share * share))) * np.clip(1 - cloth - trim, 0, 1)
    cloth, trim = cloth + seam * share, trim + seam * (1 - share)
    lines = np.arange(frame.shape[0])[:, None]
    cloth[np.broadcast_to(lines < neck_line - COLLAR, cloth.shape)] = 0
    trim[np.broadcast_to(lines < neck_line, trim.shape)] = 0
    return cloth, trim


def column_masks(frames, neck_line, smallest):
    """Masks of one troop's frames. The figure behind a shield is the bare one: cloth cut in two by the shield is not judged again."""
    masks = {row: np.dstack(frame_mask(frame, neck_line, smallest)) for row, frame in frames.items() if row not in SKIPPED_ROWS}
    if SHIELD in frames and frames[SHIELD][..., 3].any():
        behind = frames[SHIELD][..., 3:] == 0
        masks[BODY] = np.where(behind, masks[BARE], masks[SHIELD])
    same = np.abs(frames[HEADLESS] - frames[BODY]).max(-1, keepdims=True) < .02
    masks[HEADLESS] = np.where(same, masks[BODY], masks[HEADLESS])
    return masks


def main():
    for name, width, height, neck_line, smallest in SHEETS:
        # The four pages differ in faces only: one mask serves them all.
        sheet = np.asarray(Image.open(ASSETS / f"{name}_0.png").convert("RGBA")).astype(float) / 255
        out = np.zeros(sheet.shape[:2] + (3,), np.uint8)
        for column in range(sheet.shape[1] // width):
            boxes = {row: np.s_[row * height:(row + 1) * height, column * width:(column + 1) * width]
                     for row in range(sheet.shape[0] // height)}
            masks = column_masks({row: sheet[box] for row, box in boxes.items()}, neck_line, smallest)
            for row, mask in masks.items():
                out[boxes[row]][..., :2] = np.round(np.clip(mask, 0, 1) * 255)
        Image.fromarray(out).save(ASSETS / f"{name}_dye.png")


if __name__ == "__main__":
    main()
