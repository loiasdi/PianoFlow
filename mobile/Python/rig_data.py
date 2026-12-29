"""iOS counterpart of the desktop-only GLB/SciPy asset builder."""
import hashlib
import json
from pathlib import Path
import numpy as np


class CSR:
    def __init__(self, blob, name, columns):
        self.w = blob[name + "_data"]
        self.j = blob[name + "_indices"]
        offsets = blob[name + "_indptr"]
        self.shape = (len(offsets) - 1, columns)
        if (self.shape[0] != 20009 or offsets[0] or offsets[-1] != len(self.w)
                or len(self.j) != len(self.w) or np.any(np.diff(offsets) <= 0)
                or self.j.min() < 0 or self.j.max() >= columns):
            raise ValueError("手部映射数据损坏")
        self.rows = offsets[:-1]

    def __matmul__(self, x):
        weights = self.w if x.ndim == 1 else self.w[:, None]
        return np.add.reduceat(x[self.j] * weights, self.rows, axis=0)


root = Path(__file__).resolve().parent
manifest = json.loads((root / "hand.json").read_text())
for name in ("hand.idx", "hand.npz"):
    if hashlib.sha256((root / name).read_bytes()).hexdigest() != manifest[name]:
        raise ValueError("手模校验失败")
indices = np.frombuffer((root / "hand.idx").read_bytes(), dtype="<u4").reshape(79872, 3)
with np.load(root / "hand.npz", allow_pickle=False) as data:
    v, joint, ids, wt, F = (data[k] for k in ("v", "joint", "ids", "wt", "F"))
    M, avg = CSR(data, "M", len(v)), CSR(data, "avg", len(F))
if indices.max() >= 40018 or F.shape != (39936, 3) or F.min() < 0 or F.max() >= 20009:
    raise ValueError("手部索引异常")
