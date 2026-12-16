"""Choose fingers only. All costs are preferences, not changes to the score.

Internal indices are 0..4, thumb first. The printed patterns here are 1..5.
A grip is (center, finger -> event, local cost), ordered from thumb to pinky.
"""

from song import X, black

# Low-to-high for a full scale. The inner tonic replaces the endpoint when
# continuing across octaves. Never infer a key signature from a short fragment.
MAJOR = (2, 2, 1, 2, 2, 2, 1)
NATURAL_MINOR = (2, 1, 2, 2, 1, 2, 2)
DEFAULT = ("54321321", "12312345")
MAJOR_FINGERS = {
    **{root: DEFAULT for root in (0, 2, 4, 7, 9)},
    5: ("54321321", "12341234"),
    11: ("43214321", "12312345"),
    1: ("32143213", "23123412"),
    3: ("32143213", "31234123"),
    6: ("43213214", "23412312"),
    8: ("32143213", "34123123"),
    10: ("32143213", "21231234"),
}


def scale_pattern(notes, hand):
    """Return a soft target for an uninterrupted run, in playing order."""
    ascending = notes[0] < notes[-1]
    ns = notes if ascending else notes[::-1]
    steps = tuple(b - a for a, b in zip(ns, ns[1:]))
    count = len(steps)
    if count >= 6 and all(d == 1 for d in steps):
        # Thumb on single white keys, index on the extra white of B-C/E-F.
        double = (4, 11) if hand == 0 else (0, 5)
        fingers = "".join(
            "3" if black(n) else "2" if n % 12 in double else "1" for n in ns
        )
        if hand and ns[0] % 12 in double:
            fingers = "1" + fingers[1:]
        if not hand and ns[-1] % 12 in double:
            fingers = fingers[:-1] + "1"
    elif count >= 7 and count % 7 == 0:
        root = ns[0] % 12
        octaves = count // 7
        if steps == MAJOR * octaves:
            pattern = MAJOR_FINGERS[root][hand]
        elif steps == NATURAL_MINOR * octaves and root in (0, 2, 4, 7, 9):
            pattern = DEFAULT[hand]
        else:
            return ""
        if hand and pattern.startswith("1"):
            fingers = pattern[:-1] * octaves + pattern[-1]
        else:
            fingers = pattern[0] + pattern[1:] * octaves
    else:
        return ""
    return fingers if ascending else fingers[::-1]


def hints(groups, times, sign, crowded):
    """Segment at rests, chords, handoffs and changes of direction."""
    pitches = [
        g[0]["pitch"] if len(g) == 1 and g[0]["id"] not in crowded else None
        for g in groups
    ]
    result = [None] * len(groups)
    # The narrower pass also catches chromatic tails inside longer runs.
    for step_limit, weight in ((2, 6.0), (1, 9.0)):
        i = 0
        while i + 1 < len(groups):
            j = i
            while (
                j + 1 < len(groups)
                and pitches[j] is not None
                and pitches[j + 1] is not None
            ):
                d = pitches[j + 1] - pitches[j]
                if (
                    not 1 <= abs(d) <= step_limit
                    or times[j + 1] - times[j] > 0.8
                    or (j > i and d * (pitches[j] - pitches[j - 1]) < 0)
                ):
                    break
                j += 1
            if j - i >= 6:
                for k, f in enumerate(
                    scale_pattern(pitches[i : j + 1], int(sign > 0)), i
                ):
                    result[k] = (int(f) - 1, weight)
            i = max(j, i + 1)
    # Broken tonic-fifth-octave or a triad plus octave. Reserve fingers
    # for the top and bottom instead of stretching two adjacent weak fingers.
    for i, p in enumerate(pitches):
        if p is None:
            continue
        for length in (3, 4):
            ns = pitches[i : i + length]
            if (
                len(ns) != length
                or None in ns
                or abs(ns[-1] - p) not in (12, 15, 16)
                or any(times[k] - times[k - 1] > 0.5 for k in range(i + 1, i + length))
            ):
                continue
            asc = p < ns[-1]
            ns = ns if asc else ns[::-1]
            shape = tuple(n - ns[0] for n in ns)
            if shape == (0, 7, 12):
                pattern = "135" if sign > 0 else "521"
            elif shape in ((0, 12, 15), (0, 12, 16)) and sign < 0:
                pattern = "521"
            elif shape in ((0, 3, 7, 12), (0, 4, 7, 12)):
                pattern = "1235" if sign > 0 else "5321"
            else:
                continue
            # Do not finish an octave on the pinky if the arpeggio continues.
            end = i + length
            if (
                end < len(pitches)
                and pitches[end] is not None
                and times[end] - times[end - 1] < 0.45
                and (pitches[end] - pitches[end - 1]) * (1 if asc else -1) > 0
            ):
                if length == 4 and ((sign > 0) == asc):
                    pattern = pattern[:-1] + "1" if asc else "1" + pattern[1:]
                elif length == 3 and abs(pitches[end] - pitches[end - 1]) > 2:
                    continue
            if (
                length == 4
                and ((sign > 0) != asc)
                and i > 0
                and pitches[i - 1] is not None
                and times[i] - times[i - 1] < 0.45
                and (p - pitches[i - 1]) * (1 if asc else -1) > 0
            ):
                pattern = "1" + pattern[1:] if asc else pattern[:-1] + "1"
            for k, f in enumerate(pattern if asc else pattern[::-1], i):
                if result[k] is None:
                    result[k] = (int(f) - 1, 3.5)
    return result


def chord_cost(group, fingers):
    """Major/minor triads, measured outwards from the thumb on either hand."""
    if len(group) != 3:
        return 0
    a, b, c = (e["pitch"] for e in group)
    shape = abs(b - a), abs(c - a)
    if shape in ((3, 7), (4, 7), (5, 8), (5, 9)):
        preferred = (0, 2, 4)
    elif shape in ((3, 8), (4, 9)):
        preferred = (0, 1, 4)
    else:
        return 0
    return 1.65 * sum(u != v for u, v in zip(fingers, preferred))


# Comfortable separation in white-key units; allow more abduction at the thumb.
REACH = (
    (0, 3.6, 4.7, 5.8, 7.2),
    (0, 0, 2.0, 3.2, 4.6),
    (0, 0, 0, 1.65, 3.2),
    (0, 0, 0, 0, 1.8),
)


def movement(u, n, v, m, sign):
    if n == m:
        return 3.0 if u != v else 0
    if u == v:
        return 19.0
    a, b = sorted((u, v))
    span = abs(X(m) - X(n))
    if (m - n) * (v - u) * sign < 0:
        if a != 0:
            return 19.0
        # Crossing on a thumb is easier under 3/4 than under 2 or 5.
        return (
            (0, 2.3, 0.25, 0.45, 4.0)[b]
            + 1.7 * black(n if u == 0 else m)
            + min(12, 3 * max(0, span - 1.2) ** 2)
        )
    stretch = max(0, span - REACH[a][b])
    return min(3.5, 1.45 * stretch**2) + 0.65 * max(0, b - a - span - 0.35) ** 2


def transition(a, b, sign, shared):
    ca, fa, _ = a
    cb, fb, _ = b
    delta = abs(ca - cb)
    travel = 0.68 * delta + 0.22 * delta**2
    if len(fa) == len(fb) == 1:
        u, e = next(iter(fa.items()))
        v, q = next(iter(fb.items()))
        if shared:
            d = (q["pitch"] - e["pitch"]) * sign
            gap = q["at"] - e["off"]
            if not d:
                return travel + 1.8 * (u != v)
            if u == v:
                return travel + 1.7 + 5 * (gap < 0.07) + 6 * (gap < -0.03)
            if d * (v - u) < 0:
                return travel + (0.55 if min(u, v) == 0 else 3.5) + 7 * (gap < -0.03)
            return travel
        # Do not trade a long thumb crossover for a small center displacement.
        return min(travel, 2.7 + 0.48 * delta) + movement(
            u, e["pitch"], v, q["pitch"], sign
        )
    # Anchor common tones. For changed chords, compare nearest voices rather
    # than treating every pair of released notes as an actual finger crossing.
    left = {e["pitch"]: f for f, e in fa.items()}
    right = {e["pitch"]: f for f, e in fb.items()}
    common = left.keys() & right.keys()
    cost = travel + sum(2.4 for n in common if left[n] != right[n])
    if len(fa) == 1 or len(fb) == 1:
        if not common:
            n, m = min(
                ((n, m) for n in left for m in right), key=lambda p: abs(p[0] - p[1])
            )
            cost += min(5.0, movement(left[n], n, right[m], m, sign))
            # A quick chord-to-melody change should leave a free finger if possible.
            if left[n] in fb or right[m] in fa:
                cost += 4.0
    else:
        src = [n for n in left if n not in common]
        dst = [m for m in right if m not in common]
        if len(src) == len(dst) and src:
            cost += (
                0.16
                * sum(
                    min(6, movement(left[n], n, right[m], m, sign))
                    for n, m in zip(src, dst)
                )
                / len(src)
            )
    return cost


def conflicts(f, e, center, bind, sign, home):
    """Same feasibility test for planning and for the existing contact pass."""
    return abs(X(e["pitch"]) - center - sign * home[f]) > 1.25 or any(
        (u - f) * (b["pitch"] - e["pitch"]) * sign <= 0 for u, b in bind.items()
    )


def select(groups, times, layers, sign, crowded, home):
    """Viterbi over grips, remembering independent voices still held down.

    Keep up to three alternate held-note states per grip. Ordinary melody has
    one state per grip. Backpointers only retain grip and parent indices.
    """
    targets = hints(groups, times, sign, crowded)
    states = []
    history = []
    for i, layer in enumerate(layers):
        now = times[i]
        next_at = times[i + 1] if i + 1 < len(times) else float("inf")
        if i:
            dt = now - times[i - 1]
            rest = now - max(e["off"] for e in groups[i - 1])
            shared = any(
                e["id"] in crowded for g in (groups[i - 1], groups[i]) for e in g
            )
            factor = min(1, 0.36 / dt) * max(0, min(1, 1.5 - 7.5 * rest))
        # A thumb-under usually continues in the same direction. Avoid
        # crossing to the thumb at the outer tip of a short melodic turn.
        outer_turn = (
            0 < i < len(groups) - 1
            and times[i + 1] - times[i - 1] < 0.65
            and all(
                len(g) == 1 and g[0]["id"] not in crowded for g in groups[i - 1 : i + 2]
            )
            and all(
                (groups[i][0]["pitch"] - groups[k][0]["pitch"]) * sign > 0
                for k in (i - 1, i + 1)
            )
        )
        row = []
        new = []
        for j, b in enumerate(layer):
            center, bind, local = b
            if targets[i] and targets[i][0] not in bind:
                local += targets[i][1]
            if outer_turn and 0 in bind:
                local += 10
            pending = tuple(
                (f, e) for f, e in bind.items() if e["off"] > next_at + 0.025
            )
            if not i:
                new.append((local, j, pending))
                row.append((j, 0))
                continue
            best = {}
            edges = {}
            for k, (score, prev, held) in enumerate(states):
                if prev not in edges:
                    edges[prev] = factor * transition(
                        layers[i - 1][prev], b, sign, shared
                    )
                value = score + local + edges[prev]
                keep = []
                for f, e in held:
                    if conflicts(f, e, center, bind, sign, home):
                        # Minor expressive overlap is less costly than losing a long bass.
                        value += min(12, 60 * (e["off"] - now))
                    elif e["off"] > next_at + 0.025:
                        keep.append((f, e))
                key = tuple((f, e["id"]) for f, e in keep)
                if key not in best or value < best[key][0]:
                    best[key] = (value, k, tuple(keep) + pending)
            for value, k, held in sorted(best.values(), key=lambda item: item[0])[:3]:
                new.append((value, j, held))
                row.append((j, k))
        history.append(row)
        states = new
    k = min(range(len(states)), key=lambda k: states[k][0])
    path = []
    for row in reversed(history):
        j, k = row[k]
        path.append(j)
    return path[::-1]
