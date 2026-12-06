#!/usr/bin/env python3
"""Train compact luma restorers and run Phase B loss ablation gates."""

import argparse
import json
import math
import random
from dataclasses import dataclass
from functools import lru_cache
from pathlib import Path

import cv2
import numpy as np
import torch
from torch import nn
from torch.nn import functional as F
from torch.utils.data import DataLoader, Dataset

from clamp_first import clamp_output, clamp_penalty, local_envelope, margin_for
from probe_luma import load_probe_luma, map_model_to_probe_domain
from metrics import top1_gradient_2d
ROOT = Path(__file__).resolve().parents[3]
DATASET = ROOT / ".omp/research/restoration/restoration-b/dataset"
DATASET_ROOT = DATASET
BASELINES = ROOT / ".omp/research/restoration/restoration-b/task4-baselines/baselines.json"
OUTPUT = ROOT / ".omp/research/restoration/restoration-b/task4-training"
WIDTH, HEIGHT = 1920, 1080
LIMITED_MAX = 219.0
LIMITED_OFFSET = 16.0
OVERSHOOT_LIMIT = 2.0 / 255.0


def set_dataset_root(root):
    global DATASET_ROOT
    DATASET_ROOT = Path(root).resolve()
    cached_y.cache_clear()


def resolve_y(path):
    candidate = Path(path)
    return candidate if candidate.is_absolute() else DATASET_ROOT / candidate

@dataclass(frozen=True)
class Pair:
    id: str
    role: str
    scene: str
    qp: int
    frames: int
    gt: tuple
    degraded: tuple
    text_roi: tuple


def safe_name(value):
    return value.replace("/", "_").replace(" ", "_")


def read_y(path):
    data = np.fromfile(resolve_y(path), dtype=np.uint8)
    if data.size != WIDTH * HEIGHT:
        raise ValueError(f"{path}: {data.size} Y bytes")
    return data.reshape(HEIGHT, WIDTH)


@lru_cache(maxsize=128)
def cached_y(path):
    return read_y(path)



def norm_limited(code):
    return np.clip((code.astype(np.float32) - LIMITED_OFFSET) / LIMITED_MAX, 0.0, 1.0)


def denorm_limited(value):
    return np.clip(np.round(value * LIMITED_MAX + LIMITED_OFFSET), 0, 255).astype(np.uint8)


def load_pairs(manifest, role, root=None):
    if isinstance(manifest, (str, Path)):
        manifest_path = Path(manifest).resolve()
        data = json.loads(manifest_path.read_text())
        set_dataset_root(root or manifest_path.parent)
    else:
        data = manifest
        set_dataset_root(root or DATASET)
    result = []
    for pair in data["pairs"]:
        if pair["role"] != role:
            continue
        result.append(Pair(
            id=pair["id"], role=pair["role"], scene=pair["scene"], qp=pair["qp"],
            frames=pair["frames"], gt=tuple(pair["gt"]), degraded=tuple(pair["degraded"]),
            text_roi=tuple(pair.get("text_roi") or (40, 60, 900, 300))))
    return result


def load_baselines(path, manifest_path):
    baselines = json.loads(Path(path).read_text())
    recorded = baselines.get("manifest")
    if not recorded or Path(recorded).resolve() != Path(manifest_path).resolve():
        raise ValueError(f"baselines manifest mismatch: {recorded} != {manifest_path}")
    return baselines








def random_crop(a, b, patch, rng):
    y = int(rng.integers(0, a.shape[0] - patch + 1))
    x = int(rng.integers(0, a.shape[1] - patch + 1))
    a = a[y:y + patch, x:x + patch].copy()
    b = b[y:y + patch, x:x + patch].copy()
    if rng.random() < 0.5:
        a, b = np.fliplr(a), np.fliplr(b)
    if rng.random() < 0.5:
        a, b = np.flipud(a), np.flipud(b)
    turns = int(rng.integers(0, 4))
    if turns:
        a, b = np.rot90(a, turns), np.rot90(b, turns)
    return a, b


class PatchDataset(Dataset):
    def __init__(self, pairs, patch, steps, batch, patches_per_frame, seed):
        self.pairs = pairs
        self.patch = patch
        self.patches_per_frame = patches_per_frame
        self.rng = np.random.default_rng(seed)
        self.entries = [(pair, index) for pair in pairs
                        for index in range(pair.frames)] * patches_per_frame
        self.length = steps * batch

    def __len__(self):
        return self.length

    def __getitem__(self, index):
        pair, frame = self.entries[int(self.rng.integers(0, len(self.entries)))]
        degraded = cached_y(pair.degraded[frame])
        clean = cached_y(pair.gt[frame])
        degraded, clean = random_crop(degraded, clean, self.patch, self.rng)
        return (torch.from_numpy(norm_limited(degraded)).unsqueeze(0),
                torch.from_numpy(norm_limited(clean)).unsqueeze(0))


class ResidualCNN(nn.Module):
    """No BatchNorm; 3x3 convolutions only; residual output at full strength."""

    def __init__(self, arch, clamp_mode="none"):
        super().__init__()
        self.clamp_mode = clamp_mode
        channels = {"tiny": 16, "base": 24, "base5": 24, "wide": 32}[arch]
        depth = {"tiny": 3, "base": 4, "base5": 5, "wide": 6}[arch]
        layers = []
        for index in range(depth - 1):
            incoming = 1 if index == 0 else channels
            layers += [nn.Conv2d(incoming, channels, 3, padding=1), nn.ReLU(inplace=True)]
        self.body = nn.Sequential(*layers)
        self.head = nn.Conv2d(channels, 1, 3, padding=1)
        nn.init.normal_(self.head.weight, mean=0.0, std=0.01)
        nn.init.zeros_(self.head.bias)

    def forward_raw(self, x):
        return x + self.head(self.body(x))

    def clamp_prediction(self, x, raw):
        if self.clamp_mode == "none":
            return raw
        lo, hi = local_envelope(x)
        margin = margin_for(self.clamp_mode, lo, hi)
        return clamp_output(raw, lo, hi, margin)

    def penalty(self, x, raw):
        if self.clamp_mode == "none":
            return raw.new_zeros(())
        lo, hi = local_envelope(x)
        margin = margin_for(self.clamp_mode, lo, hi)
        return 0.05 * clamp_penalty(raw, lo, hi, margin)

    def forward(self, x):
        return self.clamp_prediction(x, self.forward_raw(x))


def checkpoint_payload(state_dict, args, best_epoch, best_score):
    return {"state_dict": state_dict, "arch": args.arch, "loss": args.loss,
            "clampMode": args.clamp_mode, "bestEpoch": best_epoch,
            "bestValPsnrNorm": best_score}


def model_from_checkpoint(checkpoint, device):
    model = ResidualCNN(checkpoint["arch"], checkpoint.get("clampMode", "none")).to(device)
    model.load_state_dict(checkpoint["state_dict"])
    return model




def _sobel(kernel_x, device, dtype):
    return torch.as_tensor(kernel_x, device=device, dtype=dtype).view(1, 1, 3, 3) / 4.0


def gradient_loss(pred, target):
    kx = _sobel([[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]], pred.device, pred.dtype)
    ky = _sobel([[-1, -2, -1], [0, 0, 0], [1, 2, 1]], pred.device, pred.dtype)
    px = F.conv2d(pred, kx, padding=1)
    py = F.conv2d(pred, ky, padding=1)
    tx = F.conv2d(target, kx, padding=1)
    ty = F.conv2d(target, ky, padding=1)
    return (px - tx).abs().mean() + (py - ty).abs().mean()


def laplacian_loss(pred, target):
    kernel = torch.as_tensor([[0, 1, 0], [1, -4, 1], [0, 1, 0]],
                             device=pred.device, dtype=pred.dtype).view(1, 1, 3, 3) / 4.0
    return (F.conv2d(pred, kernel, padding=1)
            - F.conv2d(target, kernel, padding=1)).abs().mean()


def compute_loss(pred, target, loss_name, gradient_weight=0.0):
    residual = pred - target
    if loss_name == "l1":
        return residual.abs().mean()
    if loss_name == "charbonnier":
        return torch.sqrt(residual * residual + 1e-6).mean()
    if loss_name == "l1_gradient":
        return residual.abs().mean() + 0.1 * gradient_loss(pred, target)
    if loss_name == "l1_highfreq":
        return residual.abs().mean() + gradient_weight * (
            gradient_loss(pred, target) + laplacian_loss(pred, target))
    raise ValueError(loss_name)




def make_cosine_scheduler(optimizer, epochs):
    return torch.optim.lr_scheduler.CosineAnnealingLR(
        optimizer, T_max=max(1, epochs), eta_min=0.0)

@torch.no_grad()
def validate_full(model, pairs, device, frames=(0, 5)):
    """Full-frame PSNR blended with text-ROI PSNR; no center-only screen."""
    model.eval()
    scores = []
    for pair in pairs:
        for frame in frames:
            degraded = norm_limited(cached_y(pair.degraded[frame]))
            clean = norm_limited(cached_y(pair.gt[frame]))
            tensor = torch.from_numpy(np.ascontiguousarray(degraded)).unsqueeze(0).unsqueeze(0)
            predicted = model(tensor.to(device)).squeeze().cpu().numpy().clip(0.0, 1.0)
            whole = psnr_db(predicted, clean)
            x, y, w, h = pair.text_roi
            roi = psnr_db(predicted[y:y + h, x:x + w], clean[y:y + h, x:x + w])
            scores.append(0.7 * whole + 0.3 * roi)
    model.train()
    return float(np.mean(scores))


def select_validation_pairs(pairs):
    """One pair per scene and QP band: full-frame + text ROI, no center-only screen."""
    scenes = list(dict.fromkeys(pair.scene for pair in pairs))
    qps = sorted({pair.qp for pair in pairs})
    return [next(pair for pair in pairs if pair.scene == scene and pair.qp == qp)
            for scene in scenes for qp in qps]


@torch.no_grad()
def predict_full(model, luma, device):
    tensor = torch.from_numpy(np.ascontiguousarray(luma)).unsqueeze(0).unsqueeze(0).to(device)
    return model(tensor).squeeze(0).squeeze(0).cpu().numpy().clip(0.0, 1.0).astype(np.float32)



def psnr_db(candidate, reference, peak=1.0):
    rmse = float(np.sqrt(np.mean((candidate.astype(np.float64) - reference) ** 2)))
    return 20.0 * math.log10(peak / rmse) if rmse > 0 else 99.0

def local_overshoot(candidate, reference, roi, peak=LIMITED_MAX):
    kernel = np.ones((3, 3), np.uint8)
    lo = cv2.erode(reference, kernel)
    hi = cv2.dilate(reference, kernel)
    over = np.maximum(candidate - hi, lo - candidate)
    x, y, w, h = roi
    region = over[y:y + h, x:x + w]
    return {
        "fractionOver2Codes": float(np.mean(region > OVERSHOOT_LIMIT)),
        "maxCodes": float(np.max(region) * peak),
    }


def ssim(candidate, reference):
    c1, c2 = 0.01 ** 2, 0.03 ** 2
    kernel = (11, 11)
    ma = cv2.GaussianBlur(candidate, kernel, 1.5)
    mb = cv2.GaussianBlur(reference, kernel, 1.5)
    va = cv2.GaussianBlur(candidate * candidate, kernel, 1.5) - ma * ma
    vb = cv2.GaussianBlur(reference * reference, kernel, 1.5) - mb * mb
    cov = cv2.GaussianBlur(candidate * reference, kernel, 1.5) - ma * mb
    return float(np.mean(((2 * ma * mb + c1) * (2 * cov + c2)) /
                         ((ma * ma + mb * mb + c1) * (va + vb + c2))))




AGGREGATE_KEYS = ("psnrOff", "psnrCasDirect", "psnrModel",
                  "psnrOffProbe", "psnrCasProbe", "psnrModelProbe",
                  "maeOff", "maeCasDirect", "maeModel",
                  "maeOffProbe", "maeCasProbe", "maeModelProbe",
                  "ssimOff", "ssimCasDirect", "ssimModel",
                  "ssimOffProbe", "ssimCasProbe", "ssimModelProbe",
                  "edgeOff", "edgeGt", "edgeCasDirect", "edgeModel",
                  "edgeOffProbe", "edgeGtProbe", "edgeCasProbe", "edgeModelProbe",
                  "overshootFrac", "overshootMax",
                  "ringingFrac", "ringingMaxCodes", "envelopeFrac", "envelopeMaxCodes")


def aggregate(rows):
    return {key: float(np.mean([row[key] for row in rows])) for key in AGGREGATE_KEYS}





def baseline_frame_plan(baseline, frames_per_pair, full_eval):
    """Map baseline PNG positions to original manifest frame numbers."""
    frame_indices = baseline.get("frameIndices", list(range(len(baseline["offPng"]))))
    available = len(frame_indices)
    locals_ = (range(available) if full_eval
               else [i * available // max(1, frames_per_pair)
                     for i in range(min(frames_per_pair, available))])
    return [(local, frame_indices[local]) for local in locals_]

def evaluate(model, pairs, baselines, device, frames_per_pair, full_eval):
    entries = {entry["id"]: entry for entry in baselines["entries"]}
    rows = []
    for pair in pairs:
        baseline = entries[pair.id]
        for local, frame in baseline_frame_plan(baseline, frames_per_pair, full_eval):
            clean = norm_limited(cached_y(pair.gt[frame]))
            degraded = norm_limited(cached_y(pair.degraded[frame]))
            predicted = predict_full(model, degraded, device)
            off_probe = load_probe_luma(Path(baseline["offPng"][local]))
            cas = load_probe_luma(Path(baseline["casPng"][local]))
            gt_probe = load_probe_luma(Path(baseline["gtPng"][local]))
            model_probe = map_model_to_probe_domain(predicted, degraded, off_probe)
            over = local_overshoot(predicted, degraded, pair.text_roi)
            ringing = local_overshoot(predicted, clean, pair.text_roi)
            rows.append({
                "id": pair.id, "frame": frame, "qp": pair.qp, "scene": pair.scene,
                "psnrOff": psnr_db(degraded, clean),
                "psnrCasDirect": psnr_db(cas, clean),
                "psnrModel": psnr_db(predicted, clean),
                "psnrOffProbe": psnr_db(off_probe, gt_probe),
                "psnrCasProbe": psnr_db(cas, gt_probe),
                "psnrModelProbe": psnr_db(model_probe, gt_probe),
                "maeOff": float(np.mean(np.abs(degraded - clean)) * LIMITED_MAX),
                "maeCasDirect": float(np.mean(np.abs(cas - clean)) * LIMITED_MAX),
                "maeModel": float(np.mean(np.abs(predicted - clean)) * LIMITED_MAX),
                "maeOffProbe": float(np.mean(np.abs(off_probe - gt_probe)) * LIMITED_MAX),
                "maeCasProbe": float(np.mean(np.abs(cas - gt_probe)) * LIMITED_MAX),
                "maeModelProbe": float(np.mean(np.abs(model_probe - gt_probe)) * LIMITED_MAX),
                "ssimOff": ssim(degraded, clean),
                "ssimCasDirect": ssim(cas, clean),
                "ssimModel": ssim(predicted, clean),
                "ssimOffProbe": ssim(off_probe, gt_probe),
                "ssimCasProbe": ssim(cas, gt_probe),
                "ssimModelProbe": ssim(model_probe, gt_probe),
                "edgeOff": top1_gradient_2d(degraded, pair.text_roi),
                "edgeGt": top1_gradient_2d(clean, pair.text_roi),
                "edgeCasDirect": top1_gradient_2d(cas, pair.text_roi),
                "edgeModel": top1_gradient_2d(predicted, pair.text_roi),
                "edgeOffProbe": top1_gradient_2d(off_probe, pair.text_roi),
                "edgeGtProbe": top1_gradient_2d(gt_probe, pair.text_roi),
                "edgeCasProbe": top1_gradient_2d(cas, pair.text_roi),
                "edgeModelProbe": top1_gradient_2d(model_probe, pair.text_roi),
                "overshootFrac": over["fractionOver2Codes"],
                "overshootMax": over["maxCodes"],
                "ringingFrac": ringing["fractionOver2Codes"],
                "ringingMaxCodes": ringing["maxCodes"],
                "envelopeFrac": over["fractionOver2Codes"],
                "envelopeMaxCodes": over["maxCodes"],
            })
    return {
        "overall": aggregate(rows),
        "qp22": aggregate([row for row in rows if row["qp"] == 22]),
        "qp34Plus": aggregate([row for row in rows if row["qp"] >= 34]),
        "byScene": {scene: aggregate([row for row in rows if row["scene"] == scene])
                    for scene in sorted({row["scene"] for row in rows})},
        "rows": rows,
    }


def train_one(args):
    manifest_path = Path(args.manifest).resolve()
    train_pairs = load_pairs(manifest_path, "train")
    validation_pairs = load_pairs(manifest_path, "validation")
    validation_sample = select_validation_pairs(validation_pairs)
    baselines = load_baselines(args.baselines, manifest_path)
    random.seed(args.seed)
    np.random.seed(args.seed)
    torch.manual_seed(args.seed)
    device = torch.device(args.device if args.device != "auto" else
                          ("mps" if torch.backends.mps.is_available() else "cpu"))
    model = ResidualCNN(args.arch).to(device)
    optimizer = torch.optim.Adam(model.parameters(), lr=args.lr)
    scheduler = make_cosine_scheduler(optimizer, args.epochs)
    dataset = PatchDataset(train_pairs, args.patch, args.steps, args.batch,
                           args.patches_per_frame, args.seed)
    loader = DataLoader(dataset, batch_size=args.batch, shuffle=False, num_workers=0,
                        drop_last=False)
    run_dir = Path(args.output) / "runs" / args.name
    run_dir.mkdir(parents=True, exist_ok=True)

    best_score = -float("inf")
    best_epoch = -1
    best_state = None
    stale = 0
    history = []
    for epoch in range(1, args.epochs + 1):
        model.train()
        total = 0.0
        batches = 0
        for source, target in loader:
            source = source.to(device)
            target = target.to(device)
            optimizer.zero_grad(set_to_none=True)
            raw = model.forward_raw(source)
            prediction = model.clamp_prediction(source, raw)
            loss = compute_loss(prediction, target, args.loss, args.gradient_weight)
            loss = loss + model.penalty(source, raw)
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            optimizer.step()
            total += float(loss.detach().cpu())
            batches += 1
        scheduler.step()
        score = validate_full(model, validation_sample, device,
                              frames=tuple(range(min(args.val_frames,
                                                     validation_sample[0].frames))))
        history.append({"epoch": epoch, "trainLoss": total / max(1, batches),
                        "valPsnrNorm": score})
        print(f"{args.name}: epoch {epoch} loss {total / max(1, batches):.5f} "
              f"val {score:.3f} dB", flush=True)
        if score > best_score + 0.0005:
            best_score, best_epoch = score, epoch
            best_state = {key: value.detach().cpu().clone()
                          for key, value in model.state_dict().items()}
            stale = 0
        else:
            stale += 1
            if stale >= args.patience:
                break
    model.load_state_dict(best_state)
    payload = checkpoint_payload(best_state, args, best_epoch, best_score)
    torch.save(payload, run_dir / "weights.pt")
    report = evaluate(model, validation_pairs, baselines, device,
                      args.eval_frames, args.full_eval)
    config = dict(vars(args))
    config["device"] = str(device)
    config["parameters"] = sum(parameter.numel() for parameter in model.parameters())
    report.update({"config": config, "bestEpoch": best_epoch,
                   "bestValPsnrNorm": best_score, "history": history})
    (run_dir / "metrics.json").write_text(json.dumps(report, indent=2) + "\n")
    summary = {key: report["overall"][key] for key in
               ("psnrOff", "psnrOffProbe", "psnrCasProbe", "psnrModelProbe",
                "psnrModel", "ssimCasProbe", "ssimModelProbe", "ssimModel",
                "edgeGt", "edgeCasProbe", "edgeModelProbe", "edgeModel",
                "overshootFrac", "overshootMax")}
    summary.update({"bestEpoch": best_epoch, "bestValPsnrNorm": best_score,
                    "parameters": config["parameters"]})
    (run_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(json.dumps(summary, indent=2), flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", default=str(DATASET / "dataset.json"))
    parser.add_argument("--baselines", default=str(BASELINES))
    parser.add_argument("--output", default=str(OUTPUT))
    parser.add_argument("--name", default="run")
    parser.add_argument("--arch", choices=("tiny", "base", "base5", "wide"), default="base")
    parser.add_argument("--loss", choices=("charbonnier", "l1", "l1_gradient", "l1_highfreq"),
                        default="charbonnier")
    parser.add_argument("--gradient-weight", type=float, default=0.0)
    parser.add_argument("--clamp-mode", choices=("none", "zero", "gated", "constant"),
                        default="none")
    parser.add_argument("--epochs", type=int, default=6)
    parser.add_argument("--steps", type=int, default=100)
    parser.add_argument("--batch", type=int, default=16)
    parser.add_argument("--patch", type=int, default=128)
    parser.add_argument("--patches-per-frame", type=int, default=2)
    parser.add_argument("--lr", type=float, default=2e-4)
    parser.add_argument("--val-frames", type=int, default=2)
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--patience", type=int, default=2)
    parser.add_argument("--eval-frames", type=int, default=8)
    parser.add_argument("--full-eval", action="store_true")
    parser.add_argument("--device", default="auto")
    train_one(parser.parse_args())


if __name__ == "__main__":
    main()
