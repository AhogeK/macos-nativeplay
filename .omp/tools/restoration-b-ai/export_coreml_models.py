import argparse
from pathlib import Path

import coremltools as ct
import torch
import torch.nn as nn
import torch.nn.functional as F


class GateAModel(nn.Module):
    """Full 1080p 1x graph used only for Gate A timing.

    Input is linear RGB in [not constrained] as a 3-channel Core ML image.
    The graph mirrors the MPSGraph harness: Rec709 luma, PixelUnshuffle(2),
    compact residual body, PixelShuffle(2), local high-contrast HUD attenuation,
    strength blend, and RGB residual add.
    """

    def __init__(self, layers: int, features: int, strength: float = 0.5):
        super().__init__()
        self.layers = layers
        self.features = features
        self.strength = float(strength)
        self.convs = nn.ModuleList()
        input_channels = 4
        for i in range(layers):
            output_channels = 4 if i == layers - 1 else features
            self.convs.append(nn.Conv2d(input_channels, output_channels, 3, padding=1, bias=False))
            input_channels = output_channels

    def forward(self, rgb: torch.Tensor) -> torch.Tensor:
        r, g, b = rgb[:, 0:1], rgb[:, 1:2], rgb[:, 2:3]
        luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        folded = F.pixel_unshuffle(luma, 2)
        t = folded
        for i, conv in enumerate(self.convs):
            t = conv(t)
            if i < self.layers - 1:
                t = F.relu(t)
        residual = F.pixel_shuffle(t, 2)
        local_max = F.max_pool2d(luma, kernel_size=3, stride=1, padding=1)
        edge_step = torch.clamp(local_max - luma - 0.04, 0.0, 0.25)
        attenuation = 1.0 - edge_step
        delta = residual * self.strength * attenuation
        return torch.cat((r + delta, g + delta, b + delta), dim=1)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-dir", required=True)
    parser.add_argument("--strength", type=float, default=0.5)
    parser.add_argument("--iterations", type=int, default=300)
    args = parser.parse_args()

    out = Path(args.output_dir).resolve()
    out.mkdir(parents=True, exist_ok=True)
    configurations = [(5, 24), (6, 24), (6, 32), (8, 24), (8, 32), (8, 48)]

    for layers, features in configurations:
        name = f"gatea_{layers}x{features}"
        torch.manual_seed(layers * 1000 + features)
        model = GateAModel(layers, features, args.strength).eval()
        example = torch.randn(1, 3, 1080, 1920, dtype=torch.float32)
        with torch.no_grad():
            traced = torch.jit.trace(model, example, check_trace=False)
        mlmodel = ct.convert(
            traced,
            inputs=[ct.ImageType(name="input", shape=(1, 3, 1080, 1920), color_layout=ct.colorlayout.RGB, channel_first=True)],
            outputs=[ct.ImageType(name="output", color_layout=ct.colorlayout.RGB)],
            convert_to="mlprogram",
            compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.macOS14,
        )
        path = out / f"{name}.mlpackage"
        mlmodel.save(str(path))
        print(f"saved {path}")


if __name__ == "__main__":
    main()
