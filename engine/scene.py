"""Shared 2048 x float4 scene layout. No desktop or iOS imports here."""

from bisect import bisect_right
from song import X


def parameters(motion, t, W, H, p, fps, ratio, style, fx, score, has_title):
    song = motion.song
    anchor = [0.448, 0.598, 0.524][ratio]
    horizon = (
        [0, 0.188, 0.154][ratio]
        if has_title
        else [0, 0.074, 0.06][ratio]
    )
    par = motion.frame(t, W, H, p)
    par[3] = [anchor, style, fx, score]
    par[4] = [
        motion.show_hands,
        0,
        horizon,
        t / max(song.duration - 1 / fps, 0.005),
    ]
    if (ratio or not score) and fx:
        limit = 1.85
        # ends is a prefix maximum for key animations, not the lifetime
        # of each falling note. A held bass can pin thousands of old events.
        count = 0
        for i in range(bisect_right(motion.ends, t), bisect_right(motion.times, t + limit)):
            e = song.events[i]
            end = max(e["at"] + 0.075, e["off"])
            if end <= t:
                continue
            par[1024 + count] = [
                X(e["pitch"]),
                (e["at"] - t) / limit,
                (end - t) / limit,
                (2 * e["hand"] - 1) * (0.48 + e["velocity"] / 170),
            ]
            count += 1
            if count == 1024:
                break
        par[4, 1] = count
    return par
