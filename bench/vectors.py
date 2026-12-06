"""Generate 5-frame 128-point signed 14-bit complex stimulus and double-precision golden reference."""
from pathlib import Path
import numpy as np

root = Path(__file__).resolve().parents[1]
build_dir = root / "build"
build_dir.mkdir(exist_ok=True)

N = 128
rng = np.random.default_rng(2025)
x = np.zeros((5, N, 2), dtype=np.int64)

# Frame 0: full-scale complex impulse at n = 0
x[0, 0] = [8191, -8192]

# Frame 1: single complex sinusoid at bin 11
n = np.arange(N)
t1 = 2.0 * np.pi * 11.0 * n / N
x[1] = np.rint(6000.0 * np.column_stack((np.cos(t1), np.sin(t1)))).astype(np.int64)

# Frame 2: multi-tone sum (bins 7, 23, 51, 97)
re2 = (
    np.cos(2.0 * np.pi * 7.0 * n / N)
    + np.cos(2.0 * np.pi * 23.0 * n / N + 0.5)
    + np.cos(2.0 * np.pi * 51.0 * n / N + 1.1)
    + np.cos(2.0 * np.pi * 97.0 * n / N + 2.0)
)
im2 = (
    np.sin(2.0 * np.pi * 7.0 * n / N)
    + np.sin(2.0 * np.pi * 23.0 * n / N + 0.5)
    + np.sin(2.0 * np.pi * 51.0 * n / N + 1.1)
    + np.sin(2.0 * np.pi * 97.0 * n / N + 2.0)
)
x[2] = np.rint(1600.0 * np.column_stack((re2, im2))).astype(np.int64)

# Frame 3: linear FM chirp (normalized frequency 0.05 -> 0.45)
f0, f1 = 0.05, 0.45
ph = 2.0 * np.pi * (f0 * n + 0.5 * (f1 - f0) * n * n / N)
x[3] = np.rint(5500.0 * np.column_stack((np.cos(ph), np.sin(ph)))).astype(np.int64)

# Frame 4: uniform 14-bit complex integer noise (seed 2025)
x[4] = rng.integers(-8192, 8192, size=(N, 2), dtype=np.int64)

assert np.all((x >= -8192) & (x <= 8191)), "Input out of 14-bit signed range"

np.savetxt(build_dir / "input.txt", x.reshape(-1, 2), fmt="%d")
y = np.fft.fft(x[:, :, 0] + 1j * x[:, :, 1], axis=1).ravel()
np.savetxt(build_dir / "gold.txt", np.column_stack((y.real, y.imag)), fmt="%.12f")
print(f"Generated {x.shape[0]} frames ({x.shape[0]*N} samples) -> {build_dir / 'input.txt'}")
