"""Build the static hand topology on desktop, also used by the iOS asset baker."""
import numpy as np, struct, json
from pathlib import Path
from scipy.sparse import csr_matrix

b = (Path(__file__).resolve().parent / "rig/right.glb").read_bytes()
end = 20 + struct.unpack_from("<I", b, 12)[0]
gl = json.loads(b[20:end])


def data(i):
    a = gl["accessors"][i]
    v = gl["bufferViews"][a["bufferView"]]
    return np.frombuffer(
        b,
        dtype={5126: "<f4", 5123: "<u2", 5121: "u1"}[a["componentType"]],
        count=a["count"] * {"SCALAR": 1, "VEC3": 3, "VEC4": 4}[a["type"]],
        offset=end + 8 + v.get("byteOffset", 0),
    ).reshape(a["count"], -1)


# wrist-centered coordinates. Local X towards pinky, Y down the arm, Z dorsal.
def convert(x):
    return (x[:, [2, 1, 0]] - [0.009157, 0.055775, 0.039126]) * 41.2


points = convert(data(0))
joint = convert(np.array([n["translation"] for n in gl["nodes"][:25]]))
faces = data(5).astype(int).reshape(-1, 3)
idx = data(3)
weights = data(4)
# Weld UV seams, extend the 20-vertex cut at the wrist and subdivide after deformation.
v, keep, inv = np.unique(points, axis=0, return_index=True, return_inverse=True)
f = inv[faces][:, ::-1]
ids = idx[keep]
wt = weights[keep]
ring = np.where(v[:, 1] + 0.355 * v[:, 2] > 0.55)[0]
if len(ring) != 20:
    raise ValueError("Unexpected hand mesh: missing wrist ring")
ring = ring[np.argsort(np.arctan2(v[ring, 2], v[ring, 0]))]
f = f[~np.isin(f, ring).all(1)]
prev = ring
for offset in [0.7, 1.65, 3.15, 5.8, 8.8]:
    p = v[ring].copy()
    p[:, 1] += offset
    p[:, 0] *= 1 + 0.092 * offset
    p[:, 2] *= 1 + 0.067 * offset
    nex = np.arange(len(v), len(v) + 20)
    v = np.vstack([v, p])
    ids = np.vstack([ids, ids[ring]])
    wt = np.vstack([wt, wt[ring]])
    for i in range(20):
        j = (i + 1) % 20
        f = np.vstack([f, [prev[i], nex[i], prev[j]], [prev[j], nex[i], nex[j]]])
    prev = nex


def loop(f, n):
    sides = np.vstack((f, f[:, [1, 2, 0]], f[:, [2, 0, 1]]))
    e, ind, cnt = np.unique(
        np.sort(sides[:, :2], axis=1), axis=0, return_inverse=True, return_counts=True
    )
    a, b = e.T
    degree = np.bincount(e.ravel(), minlength=n)
    beta = 0.365 / degree
    use = 0.375 + 0.125 * (cnt == 1)
    cuts = ind + n
    other = sides[:, 2]
    ei = np.arange(len(e)) + n
    rows = np.r_[np.arange(n), a, b, ei, ei, cuts]
    cols = np.r_[np.arange(n), b, a, a, b, other]
    vals = np.r_[1 - beta * degree, beta[a], beta[b], use, use, 0.125 * (cnt[ind] == 2)]
    M = csr_matrix((vals, (rows, cols)), shape=(n + len(e), n))
    ab, bc, ca = cuts.reshape(3, -1)
    fc = np.vstack(
        [
            np.c_[f[:, 0], ab, ca],
            np.c_[f[:, 1], bc, ab],
            np.c_[f[:, 2], ca, bc],
            np.c_[ab, bc, ca],
        ]
    )
    return M, fc


M, F = loop(f, len(v))
M2, F = loop(F, M.shape[0])
M = M2 @ M
avg = csr_matrix(
    (np.ones(F.size), (F.ravel(), np.repeat(np.arange(len(F)), 3))),
    shape=(M.shape[0], len(F)),
)
indices = np.ascontiguousarray(np.vstack([F[:, ::-1], F + M.shape[0]]), np.uint32)
