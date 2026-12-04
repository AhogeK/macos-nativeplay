"""Dataset contract for Phase B restoration data.

All generated data is SDR 1080p. Luma is stored as limited-range BT.709 420v Y bytes [16, 235]
and interpreted as (code - 16) / 219 in [0, 1]. Gate 0 bytes configure degradation only.
"""

from pathlib import Path

WIDTH = 1920
HEIGHT = 1080
FRAME_RATE = 60

SCENES = ("hud_text", "saturated_ui", "dark_gradient", "motion_vegetation")

# Tears of Steel 4K PNG shots; train and validation use disjoint shots and motion seeds.
TOS_SOURCES = {
    "train": {
        "hud_text": {
            "train_hud_text_00": "04_thom_newspaper.png",
            "train_hud_text_01": "02_dome.png",
            "train_hud_text_02": "03_captain_brain.png",
            "train_hud_text_03": "07_thom_church.png",
        },
        "saturated_ui": {
            "train_saturated_ui_00": "09_capt_thom_djengis.png",
            "train_saturated_ui_01": "08_captain_thom.png",
            "train_saturated_ui_02": "14_captain.png",
            "train_saturated_ui_03": "24_captain_djengis.png",
        },
        "dark_gradient": {
            "train_dark_gradient_00": "12_celia.png",
            "train_dark_gradient_01": "15_scientists.png",
            "train_dark_gradient_02": "17_techhead.png",
            "train_dark_gradient_03": "29_barley.png",
        },
        "motion_vegetation": {
            "train_motion_vegetation_00": "23_barley_explosion.png",
            "train_motion_vegetation_01": "05_thom_barley.png",
            "train_motion_vegetation_02": "06_barley.png",
            "train_motion_vegetation_03": "19_barley_shooting.png",
        },
    },
    "validation": {
        "hud_text": {
            "val_hud_text_00": "18_celia.png",
            "val_hud_text_01": "25_thom_robot.png",
        },
        "saturated_ui": {
            "val_saturated_ui_00": "21_scientists_church.png",
            "val_saturated_ui_01": "28_credit.png",
        },
        "dark_gradient": {
            "val_dark_gradient_00": "01_thom_celia_bridge.png",
            "val_dark_gradient_01": "20_scientist.png",
        },
        "motion_vegetation": {
            "val_motion_vegetation_00": "26_thom_robot.png",
            "val_motion_vegetation_01": "10_thom_robot.png",
        },
    },
}
OVERLAY_SOURCES = {
    "hud_text": {role: f"hud_{'train' if role == 'train' else 'val'}_overlay.png"
                 for role in ("train", "validation")},
    "saturated_ui": {role: f"ui_{'train' if role == 'train' else 'val'}_overlay.png"
                     for role in ("train", "validation")},
}
MOTION_SEEDS = {"train": 7, "validation": 11}
TEXT_ROIS = {
    "train": {
        "hud_text": (120, 250, 800, 300),
        "saturated_ui": (160, 230, 1200, 360),
    },
    "validation": {
        "hud_text": (1140, 250, 780, 300),
        "saturated_ui": (300, 230, 1200, 360),
    },
}

PILOT_LIMITS = (
    "Expanded pilot for data-contract and loss-ablation validation. Twenty-four distinct "
    "Tears of Steel 4K shots (16 train, 8 validation) are animated by short pans with four "
    "QP bands. Two high-seed clips pan into letterboxed source regions, leaving 13/16 unique "
    "GT frames and 14-15/16 unique decoded frames; this is a pilot limitation. Motion is still "
    "constant per shot and 8-bit banding sources are not guaranteed; expand with real captures "
    "before a runtime neural candidate is reconsidered."
)

# Low-latency x265 proxy: all-P, no lookahead, no scene-cut reordering. The four QP bands cover
# mild to severe quantization; they are not a model conditioning signal.
DEGRADATIONS = (
    {"name": "light", "qp": 22},
    {"name": "medium", "qp": 28},
    {"name": "heavy", "qp": 34},
    {"name": "severe", "qp": 40},
)

SOFTENING_SIGMA = {
    "light": (0.35, 0.40),
    "medium": (0.47, 0.53),
    "heavy": (0.56, 0.62),
    "severe": (0.66, 0.72),
}


def softening_sigma(band_name, seed):
    """Return a deterministic Gaussian sigma inside the band's closed interval."""
    low, high = SOFTENING_SIGMA[band_name]
    fraction = (int(seed) * 37 % 101) / 100.0
    return low + fraction * (high - low)


X265_LOW_LATENCY = (
    "bframes=0:rc-lookahead=0:b-adapt=0:scenecut=0:"
    "keyint=60:min-keyint=60:open-gop=0"
)

SPLITS = {
    "train": {scene: tuple(f"train_{scene}_{index:02d}" for index in range(4))
              for scene in SCENES},
    "validation": {scene: tuple(f"val_{scene}_{index:02d}" for index in range(2))
                   for scene in SCENES},
    "heldout": {
        "hud_text": ("scene1-hud",),
        "saturated_ui": ("scene2-saturated-ui",),
        "dark_gradient": ("scene3-dark",),
        "motion_vegetation": ("scene4-motion",),
    },
}

BASELINE = {
    "arm": "Classic + Clamped CAS",
    "cas_second_pass_ms_min": 0.188,
    "cas_second_pass_ms_max": 0.257,
    "hevc_top1_gradient": 0.6081,
}

def degradation_args(band):
    """FFmpeg arguments for one low-latency HEVC degradation band."""
    return [
        "-c:v", "libx265",
        "-preset", "veryfast",
        "-qp", str(band["qp"]),
        "-pix_fmt", "yuv420p",
        "-color_range", "tv",
        "-colorspace", "bt709",
        "-color_primaries", "bt709",
        "-color_trc", "bt709",
        "-x265-params", X265_LOW_LATENCY,
    ]


def split_plan():
    return {role: {scene: list(clips) for scene, clips in groups.items()}
            for role, groups in SPLITS.items()}


def gate0_profile(path):
    """Summarize a packets.jsonl dump without exposing byte count as a model feature."""
    import json
    import statistics

    rows = [json.loads(line) for line in Path(path).read_text().splitlines() if line.strip()]
    sizes = [int(row["bytes"]) for row in rows]
    nal_types = sorted({int(nal) for row in rows for nal in row.get("nalTypes", [])})
    return {
        "frames": len(rows),
        "bytes_median": statistics.median(sizes),
        "bytes_p90": sorted(sizes)[max(0, int(len(sizes) * 0.9) - 1)],
        "bytes_max": max(sizes),
        "nal_types": nal_types,
        "irap_frames": sum(1 for row in rows if row.get("isIRAP")),
        "idr_frames": sum(1 for row in rows if row.get("isIDR")),
    }
