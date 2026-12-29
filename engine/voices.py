"""Joint piano voice separation. Only metadata changes, never note timing or pitch."""

import numpy as np
from song import MAX_SPAN, X


def prefix_capacity(positions):
    """Most keys a single grip can cover in each prefix of a sorted chord."""
    best = [0]
    start = 0
    for end, x in enumerate(positions):
        while abs(x - positions[start]) > MAX_SPAN:
            start += 1
        best.append(max(best[-1], min(5, end - start + 1)))
    return best


def separate(events, groups):
    if (
        all(len(g) == 1 for g in groups)
        and max(e["pitch"] for e in events) - min(e["pitch"] for e in events) < 24
    ):
        h = int(np.median([e["pitch"] for e in events]) >= 57)
        for e in events:
            e["hand"] = h
        return
    # A hidden split point moves with the phrase. Keep all possible cutoffs
    # alive across rests in one hand, instead of resetting to C4 on every chord.
    cuts = np.arange(21, 110)
    delta = np.abs(cuts[:, None] - cuts[None, :])
    d = 0.43 * delta + 0.049 * delta**2
    costs = np.zeros(len(cuts))
    back = []
    last = {}
    previous = -10
    prior = None
    for g in groups:
        p = sorted(set(e["pitch"] for e in g))
        now = g[0]["at"]
        dt = now - previous
        curr = np.array([X(n) for n in p])
        # Rank feasible coverage before soft voice-leading costs. The grip
        # planner can only keep a contiguous span of up to five notes per hand.
        left_count = prefix_capacity(curr)
        right_count = prefix_capacity(curr[::-1])[::-1]
        coverage = [a + b for a, b in zip(left_count, right_count)]
        best = max(coverage)
        choices = []
        for j in range(len(p) + 1):
            if coverage[j] < best:
                choices.append(np.inf)
                continue
            penalty = 0
            for h, ns in enumerate((p[:j], p[j:])):
                if not ns:
                    continue
                span = X(ns[-1]) - X(ns[0])
                penalty += (
                    0.015 * span**2
                    + 1.9 * max(0.0, span - 6.9) ** 2
                    + 45 * max(0.0, span - MAX_SPAN)
                    + 22 * max(0, len(ns) - 5)
                    + 1.1 * max(0, len(ns) - 3) ** 2
                )
                penalty += sum(
                    0.24 * max(0, n - 73 if h == 0 else 54 - n) ** 1.55 for n in ns
                )
            if 0 < j < len(p):
                gap = p[j] - p[j - 1]
                penalty += 0.74 * max(0, 6 - gap) + 0.55 - 0.29 * min(12, gap)
                if len(p) == 2 and p[1] - p[0] == 12:
                    penalty += 2.4
            choices.append(penalty)
        split = np.searchsorted(p, cuts)
        observation = np.take(choices, split) + 0.0035 * (cuts - 62) ** 2
        # Repeated keys near the boundary belong to a continuing voice. Crossing a
        # just-played key costs more than shifting through an unoccupied interval.
        toll = np.zeros(len(cuts))
        for n, t in last.items():
            age = now - t
            if age < 0.68:
                toll[n - 20] = (4.2 if n in p else 1.25) * max(0.0, 1 - age / 0.68)
        toll = np.cumsum(toll)
        trans = (
            costs[:, None]
            + d * min(1.0, 0.35 / dt)
            + np.abs(toll[:, None] - toll[None, :])
        )
        # Compare each hand with its own preceding register. A change of
        # split can leave the treble in place instead of forcing a huge jump
        # to play a single inner note. A resting hand incurs no travel cost.
        if prior is not None and dt < 0.30:
            prev, old_split = prior
            travel = np.zeros((len(prev) + 1, len(curr) + 1))
            # For cuts a, b: the left ranges end at a-1, b-1; right
            # ranges start at a, b. Only score pairs of nonempty ranges.
            allowed = 5 + 38 * dt
            left = np.maximum(prev[0] - curr[None, :], curr[0] - prev[:, None])
            right = np.maximum(prev[:, None] - curr[-1], curr[None, :] - prev[-1])
            travel[1:, 1:] = 1.25 * np.maximum(0, left - allowed) ** 2
            travel[:-1, :-1] += 1.25 * np.maximum(0, right - allowed) ** 2
            trans += travel[old_split[:, None], split]
        prior = curr, split
        parents = trans.argmin(axis=0)
        back.append(parents.astype("uint8"))
        costs = observation + trans[parents, np.arange(len(cuts))]
        previous = now
        for n in p:
            last[n] = now
    k = costs.argmin()
    for g, parents in zip(reversed(groups), reversed(back)):
        for e in g:
            e["hand"] = int(e["pitch"] >= cuts[k])
        k = parents[k]
