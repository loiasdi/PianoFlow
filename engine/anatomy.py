import math
import numpy as np
from rig_data import F, M, avg, ids, indices, joint, v, wt

starts = np.array([1, 6, 11, 16, 21])
chain = starts[:, None] + np.arange(4)
rest = joint[chain]
rel = np.diff(rest, axis=1)
lens = np.linalg.norm(rel, axis=-1)
# The GLB terminal joint is near the centre of the distal pad; leave the skin beyond it.
pre = v[:, None, :] - joint[ids]


def unit(a):
    return a / np.maximum(1e-10, np.linalg.norm(a, axis=-1, keepdims=True))


def rot(v0, v1):
    a, b = unit(v0), unit(v1)
    q = np.cross(a, b)
    x, y, z = q.reshape(-1, 3).T
    u = x * 0
    k = np.array([[u, -z, y], [z, u, -x], [-y, x, u]]).transpose(2, 0, 1)
    return (
        np.eye(3) + k + (k @ k) / (1 + np.sum(a * b, axis=-1).reshape(-1, 1, 1))
    ).reshape(*a.shape[:-1], 3, 3)


# Curvature lookup for each chain: proximal / intermediate / distal bend together.
theta = np.linspace(0.0, 2.06, 600)
ang = theta[None, :, None] * np.array([[0, 1.0, 1.59]] * 5)[:, None, :]
Z = (lens[:, None, :] * np.exp(1j * ang)).sum(2)
angle = ang - np.angle(Z)[:, :, None]
reach = np.abs(Z)

pad_weights = np.stack(
    [M @ (np.sum(wt * (ids == n), axis=1)) for n in (3, 8, 13, 18, 23)]
)
pads = [np.nonzero(field > 0.62)[0] for field in pad_weights]
pad_blend = [
    (np.nonzero(field > 1e-5)[0], np.minimum(field[field > 1e-5] * 1.6, 1.0))
    for field in pad_weights
]


def keep_above_keys(verts, state, cx, sign):
    """Resolve skin against the actual moving keys in world space, before normals.

    The thumb is wider than its contact patch. A soft support on either side
    of the key prevents its flank cutting into a neighbouring, higher key.
    Key caps have a short rounded shoulder, tapering outside their footprint.
    """
    low = np.flatnonzero(
        (verts[:, 2] < 0.47) & (verts[:, 1] <= 6.15) & (verts[:, 1] >= 0)
    )
    if not len(low):
        return
    x, y, z = verts[low].T
    x = cx + sign * x
    k = np.clip(np.floor(x + 0.5).astype(int), -23, 28)
    wi = 8 + 2 * (k + 25)
    floor = -state[wi, 2] * (0.34 / 6.15) * y
    for side in (-1, 1):
        wd = np.maximum(0.0, 0.5 - side * (x - k))
        neighbor = -state[wi + 2 * side, 2] * (0.34 / 6.15) * y
        floor = np.maximum(floor, neighbor - 10 * wd**2)
        bk = state[wi + side]
        dist2 = (
            np.maximum(0.0, abs(x - bk[:, 1]) - 0.297) ** 2
            + np.maximum(0.0, y - 3.91) ** 2
        )
        raised = 0.465 - bk[:, 2] * (0.17 / 3.91) * y - 14 * dist2
        floor = np.where(bk[:, 0] > 0.5, np.maximum(floor, raised), floor)
    verts[low, 2] = np.maximum(z, floor)


def space_fingers(goal, aim):
    """Give hovering fingers room when a neighbouring digit is travelling.

    Work in thumb-to-pinky coordinates for either hand. A key contact or
    lifted repeat is fixed; a narrow gap between two such anchors takes
    precedence over the nominal spacing. Never change the contact depth.
    """
    x = goal[:, 0]
    if np.all(np.diff(x) >= 0.65):
        return
    # A pair of light contacts can share the displacement. Prefer moving
    # the less constrained digit; propagate the correction along the hand.
    free = (1.0 - aim) ** 2
    for pairs in (range(4), range(3, -1, -1), range(4)):
        for i in pairs:
            gap = 0.65 - (x[i + 1] - x[i])
            weight = free[i] + free[i + 1]
            if gap <= 0 or weight < 1e-6:
                continue
            adjust = min(1.0, weight * 4) * gap / weight
            x[i] -= free[i] * adjust
            x[i + 1] += free[i + 1] * adjust


def solve(a, t, h):
    sign = h * 2 - 1
    B = a[120 + h * 32 :][:32]
    cx, cy, cz = B[0, :3]
    p = B[22:27, 1].astype(float)
    # A lifted repeat finger stays aimed over its key without touching it.
    aim = B[27:32, 2].astype(float)
    goal = B[[5, 9, 13, 17, 21], :3].astype(float)
    goal[:, 0] = (goal[:, 0] - cx) * sign
    # A pitched palm, radial wrist turn, and subtle roll over the weighted finger.
    wide = np.clip((goal[4, 0] - goal[0, 0] - 4.45) / 2.4, 0.0, 1.0)
    angleZ = 0.08 * math.sin(t * 3.1 + h * 2.2) - 0.117 + 0.093 * (p[0] - p[4])
    angleX = -0.131 + 0.055 * math.sin(4.7 * t + h)
    angleY = 0.062 * (p[4] - p[0]) + 0.04 * math.sin(4 * t + h)
    # Extrinsic xyz, in radians. Keep double precision through skinning.
    coX, coY, coZ = map(math.cos, (angleX, angleY, angleZ))
    siX, siY, siZ = map(math.sin, (angleX, angleY, angleZ))
    R = (
        np.array([[coZ, -siZ, 0], [siZ, coZ, 0], [0, 0, 1]])
        @ np.array([[coY, 0, siY], [0, 1, 0], [-siY, 0, coY]])
        @ np.array([[1, 0, 0], [0, coX, -siX], [0, siX, coX]])
    )
    origin = np.array([-0.19, cy + 0.03, cz + 0.47]) - R @ np.array([0, -3.81, -0.2])
    origin[0] = -0.123 - 3.70 * math.sin(angleZ) - 0.05 * wide
    origin[2] += 0.07
    # Follow thumb abduction and tuck the palm in toward raised black keys.
    stretch = np.clip((-goal[0, 0] - 3.18) / 0.78, 0.0, 1.0)
    thumbBlack = np.clip((4.76 - goal[0, 1]) / 0.97, 0, 1)
    origin[0] -= 0.17 * stretch + 0.07 * thumbBlack
    origin[1] -= 0.07 * stretch + 0.17 * thumbBlack
    origin[2] -= 0.18 * stretch + 0.06 * thumbBlack
    base = joint @ R.T + origin
    # Keep the thumb metacarpal at the wrist, with an independent opposition plane.
    root = base[starts].copy()
    root[0, 1] -= 0.40
    root[0, 2] += 0.04
    # Height offset from visible skin pad to the final joint.
    goal[:, 2] += [0.04, 0.065, 0.07, 0.068, 0.067]
    goal[:, 1] += np.array([0.0, 0.015, 0.01, 0.02, 0.04])
    goal[:, 1] -= (1 - p) * np.array([-0.12, -0.032, 0.064, -0.067, -0.06])
    goal[:, 2] += (1 - p) * np.array([0.025, 0.12, 0.19, 0.09, 0.03])
    goal[0, 0] = aim[0] * goal[0, 0] + (1 - aim[0]) * (-2.55 - 0.46 * wide)
    # Keep unplayed digits loosely curved instead of pointing rigidly at the fallboard.
    home = root + np.array(
        [
            [-1.16, -2.3, -0.57],
            [-0.038, -2.00, -0.9],
            [0.08, -2.29, -0.92],
            [0.075, -2.03, -0.85],
            [0.25, -1.88, -0.71],
        ]
    )
    closeness = np.minimum(B[22:27, 3], B[22:27, 2])
    readiness = np.exp(-((closeness / 0.173) ** 2))
    relax = (1 - aim) * (1 - 0.65 * readiness)
    relax[0] *= 0.63
    goal[:, 0] += relax * 0.76 * (home[:, 0] - goal[:, 0])
    goal[:, 1] += relax * 0.88 * (home[:, 1] - goal[:, 1])
    goal[:, 2] += relax * 0.3 * (home[:, 2] - goal[:, 2])
    # Tuck only the idle thumb; a playing or re-striking thumb stays anchored.
    tuck = B[1, 3] * (1 - aim[0])
    goal[0, 0] += 0.73 * tuck
    goal[0, 1] += 0.26 * tuck
    goal[0, 2] += 0.12 * tuck
    space_fingers(goal, aim)
    # Clamp terminal reach of released fingers. A playing finger is locked to its note.
    extension = goal - root
    size = np.linalg.norm(extension, axis=1)
    limit = lens.sum(1) * np.array([0.92, 0.86, 0.87, 0.86, 0.9])
    goal -= unit(extension) * ((1.0 - aim) * np.maximum(0, size - limit))[:, None]
    axis = unit(goal - root)
    span = np.linalg.norm(goal - root, axis=1)
    # Ease into full extension, without the velocity discontinuity of a hard reach clamp.
    slack = reach[:, 0] - span
    span = reach[:, 0] - 0.5 * (slack + np.hypot(slack, [0.16, 0.10, 0.10, 0.10, 0.12]))
    x = np.array([np.interp(span[i], reach[i, ::-1], theta[::-1]) for i in range(5)])
    angles = np.array([np.interp(x, theta, angle[i, :, 0])[i] for i in range(5)])[
        :, None
    ] + x[:, None] * np.array([0, 1.0, 1.59])
    # Lateral splay is distributed along the chain. Thumb bends in its own rotated plane.
    guide = np.broadcast_to([0.0, -0.30, 1.0], (5, 3)).copy()
    guide[0] = [-0.84, 0.13, 0.64]
    guide[4] = [0.012, -0.13, 1.0]
    guide[1] = [-0.25, -0.31, 1.0]
    guide[2] = [-0.12, -0.24, 1.0]
    guide[3] = [0.05, -0.33, 1.0]
    arc = unit(guide - (axis * guide).sum(-1)[:, None] * axis)
    # Stabilize the thumb: its distal joint has less flexion than the long fingers.
    angles[0] = np.array([-0.72, 0.28, 0.76]) * x[0]
    angles[0] -= np.angle((lens[0] * np.exp(1j * angles[0])).sum())
    segments = (
        axis[:, None, :] * np.cos(angles)[:, :, None]
        - arc[:, None, :] * np.sin(angles)[:, :, None]
    ) * lens[:, :, None]
    # Distribute reach correction over the palm rather than stretching the distal joint.
    residual = goal - root - segments.sum(1)
    root += residual
    target = base.copy()
    target[chain] = np.concatenate(
        [root[:, None], root[:, None] + segments.cumsum(1)], axis=1
    )
    rots = np.broadcast_to(R, (25, 3, 3)).copy()
    rots[chain[:, :3]] = rot(rel @ R.T, segments) @ R
    rots[chain[:, 3]] = rots[chain[:, 2]]
    verts = (
        (np.einsum("nijk,nik->nij", rots[ids], pre) + target[ids]) * wt[:, :, None]
    ).sum(1)
    # Blend forearm back toward player, retaining wrist volume.
    arm = np.maximum(0, v[:, 1] - 0.13)
    verts[:, 0] += arm * (0.09 * sign * np.sign(cx) + 0.11 + math.sin(angleZ))
    verts[:, 2] += arm * (-0.038 - math.sin(angleX))
    # Dorsal anatomy: tapered webbing, four metacarpal ridges and extensor tendons.
    restZ = v[:, 2]
    dorsal = np.clip((restZ + 0.35) / 0.59, 0.0, 1.0)
    back = np.exp(-(((v[:, 1] + 2.55) / 1.50) ** 4)) * dorsal
    u = np.clip((-v[:, 1] - 0.45) / 3.13, 0.0, 1.0)
    ridges = np.zeros(len(v))
    for kn in [6, 11, 16, 21]:
        at = joint[kn] * 0.96
        xx = v[:, 0] - at[0] * (0.52 + 0.48 * u)
        yy = v[:, 1] - at[1]
        ridges += 0.050 * np.exp(-((xx / 0.108) ** 2)) + 0.105 * np.exp(
            -((xx / 0.287) ** 2) - (yy / 0.42) ** 2
        )
    verts[:, 2] += back * ridges
    verts = M @ verts
    # Fit actual skin at the pad, not the last skeleton node, to the depressed key plane.
    for fi in range(5):
        if p[fi] < 0.001:
            continue
        idxp = pads[fi]
        foot = verts[idxp]
        isblack = bool(B[27 + fi, 1])
        ground = (0.465 if isblack else 0) - B[27 + fi, 3] * foot[:, 1] * (
            0.17 / 3.91 if isblack else 0.34 / 6.15
        )
        dz = foot[:, 2] - ground
        contact = dz.argmin()
        ix, blend = pad_blend[fi]
        verts[ix, 2] -= np.clip(dz[contact], -0.19, 0.19) * blend * p[fi] ** 2
    keep_above_keys(verts, a, cx, sign)
    tri = verts[F]
    N = unit(avg @ np.cross(tri[:, 1] - tri[:, 0], tri[:, 2] - tri[:, 0]))
    N[:, 0] *= sign
    verts[:, 0] = cx + sign * verts[:, 0]
    target[:, 0] = cx + sign * target[:, 0]
    B[1, :3] = target[0]
    B[2:22, :3] = target[chain.ravel()]
    return np.c_[verts, np.full(len(verts), sign), N, np.zeros(len(verts))]


def animate(a, t):
    return np.ascontiguousarray(
        np.vstack([solve(a, t, h) for h in (0, 1)]), dtype=np.float32
    )
