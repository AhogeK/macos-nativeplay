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
        "hud_text": "04_thom_newspaper.png",
        "saturated_ui": "09_capt_thom_djengis.png",
        "dark_gradient": "12_celia.png",
        "motion_vegetation": "23_barley_explosion.png",
    },
    "validation": {
        "hud_text": "18_celia.png",
        "saturated_ui": "21_scientists_church.png",
        "dark_gradient": "01_thom_celia_bridge.png",
        "motion_vegetation": "26_thom_robot.png",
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
    "Pilot for pipeline validation and initial loss ablation. Four 4K stills per split are "
    "animated by a constant 7/11 px horizontal pan, so the encoder can predict much of each P "
    "frame with one global motion vector. The dark-gradient shot is not a guaranteed banded "
    "8-bit source. Expand shots, motion, and real dark-gradient captures before the Task 5 "
    "Clamped CAS duel if Task 4 shows a positive signal."
)

# Low-latency x265 proxy: all-P, no lookahead, no scene-cut reordering. The four QP bands cover
# mild to severe quantization; they are not a model conditioning signal.
DEGRADATIONS = (
    {"name": "light", "qp": 22},
    {"name": "medium", "qp": 28},
    {"name": "heavy", "qp": 34},
    {"name": "severe", "qp": 40},
)

X265_LOW_LATENCY = (
    "bframes=0:rc-lookahead=0:b-adapt=0:scenecut=0:"
    "keyint=60:min-keyint=60:open-gop=0"
)

SPLITS = {
    "train": {scene: (f"train_{scene}_00",) for scene in SCENES},
    "validation": {scene: (f"val_{scene}_00",) for scene in SCENES},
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
