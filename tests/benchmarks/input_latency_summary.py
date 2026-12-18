"""Summarize benchmark_input_latency_native JSONL traces in milliseconds."""

from bisect import bisect_right
from collections import defaultdict
import json
import sys


def summary(values):
    values = sorted(value / 1_000_000 for value in values)
    if not values:
        return None
    count = len(values)
    return {
        "count": count,
        "p50": round(values[count // 2], 2),
        "p90": round(values[count * 90 // 100], 2),
        "p99": round(values[count * 99 // 100], 2),
        "max": round(values[-1], 2),
    }


def dispatches(events, posts, window, base_x, scrolling):
    """Match posts to dispatches, ignoring physical input and other windows."""
    dispatch = None
    scroll_delivery = None
    result = {}
    if not scrolling:
        hover_x = min((
            e["detail"] for e in events
            if e["stage"] == "input-move-start" and e["identity"] == window
        ), default=base_x)
        scale = max(1, round(hover_x / base_x))
    for event in events:
        stage, identity, ticks = event["stage"], event["identity"], event["ticks"]
        if stage == "input-scroll-delivery-start":
            scroll_delivery = identity
        elif stage == "input-scroll-delivery-end":
            scroll_delivery = None
        elif identity == window:
            if stage == "input-scroll-start" and scroll_delivery is not None:
                dispatch = (scroll_delivery, ticks)
            elif stage == "input-move-start" and not scrolling:
                index = round((event["detail"] / scale - base_x) / 10)
                dispatch = (index, ticks)
            elif stage in ("input-scroll-end", "input-move-end") and dispatch:
                index, start = dispatch
                if index in posts and posts[index] <= start:
                    result.setdefault(index, (start, ticks))
                dispatch = None
    return result


def collect_frames(events):
    """Join renderer spans and drawable acquisition on the owning thread."""
    frames, drawables = defaultdict(dict), defaultdict(dict)
    rendering = {}
    # A display link hands out its drawable just before the render it is for.
    offered = {}
    frame_stages = {"submit-start", "render-start", "present"}
    for event in events:
        stage, ticks, thread = event["stage"], event["ticks"], event["thread"]
        key = (event["identity"], event["detail"])
        if stage in frame_stages:
            frames[key][stage] = ticks
            if stage == "render-start":
                rendering[thread] = key
                if thread in offered:
                    frames[key].setdefault("drawables", []).append(offered.pop(thread))
            elif stage == "present":
                rendering.pop(thread, None)
        elif stage.startswith("drawable-"):
            drawables[key][stage] = ticks
            if stage == "drawable-start" and thread in rendering:
                frame = frames[rendering[thread]]
                frame.setdefault("drawables", []).append(drawables[key])
            elif stage == "drawable-start":
                offered[thread] = drawables[key]
    return frames


def duration(frame, begin, end):
    return frame[end] - frame[begin]


def drawable_waits(frame):
    for drawable in frame.get("drawables", []):
        end = drawable.get("drawable-ready", drawable.get("drawable-unavailable"))
        if end is not None:
            yield end - drawable["drawable-start"]


def slow_frames(frames, workload_start, host):
    """Include startup and other windows, since they share the renderer thread."""
    stalls = []
    for (frame_host, render_id), frame in frames.items():
        if "present" not in frame or "render-start" not in frame:
            continue
        elapsed = duration(frame, "render-start", "present")
        if elapsed > 30_000_000:
            stalls.append({
                "window": "target" if frame_host == host else frame_host,
                "frame": render_id,
                "start_ms": round((frame["render-start"] - workload_start) / 1_000_000, 2),
                "render_ms": round(elapsed / 1_000_000, 2),
                "drawable_wait_ms": round(sum(drawable_waits(frame)) / 1_000_000, 2),
                "drawable_unavailable": sum(
                    "drawable-unavailable" in d for d in frame.get("drawables", [])
                ),
            })
    stalls.sort(key=lambda stall: stall["render_ms"], reverse=True)
    return {"count": len(stalls), "longest": stalls[:10]}


def gaps(ticks):
    ticks = sorted(ticks)
    return summary(b - a for a, b in zip(ticks, ticks[1:]))


def slow_application_turns(events, start, end):
    """Break down slow turns, excluding the native wait."""
    phases = {
        "application-signals-end": "signals",
        "application-work-end": "main-thread work",
        "application-animations-end": "animations",
    }
    pending = defaultdict(list)
    stalls = []
    for event in events:
        stage, ticks, thread = event["stage"], event["ticks"], event["thread"]
        if stage in {"application-frame-start", "native-poll-start"}:
            pending[thread].append((stage.removesuffix("-start"), ticks, []))
        elif stage in phases and pending[thread]:
            pending[thread][-1][2].append((phases[stage], ticks))
        elif stage in {"application-frame-end", "native-poll-end"} and pending[thread]:
            name, began, marks = pending[thread].pop()
            if ticks - began <= 30_000_000 or began > end or ticks < start:
                continue
            marks.append(("window updates" if marks else name, ticks))
            previous = began
            durations = {}
            for phase, at in marks:
                durations[phase] = round((at - previous) / 1_000_000, 2)
                previous = at
            stalls.append({
                "stage": name,
                "start_ms": round((began - start) / 1_000_000, 2),
                "duration_ms": round((ticks - began) / 1_000_000, 2),
                "phases_ms": durations,
            })
    stalls.sort(key=lambda stall: stall["duration_ms"], reverse=True)
    return {"count": len(stalls), "longest": stalls[:10]}


def visibility_changes(events, start, display_ticks):
    changes = []
    for event in events:
        if event["stage"] not in {"window-visible", "window-covered"}:
            continue
        ticks = event["ticks"]
        value = bool(event["identity"])
        change = {
            "stage": event["stage"],
            "value": value,
            "at_ms": round((ticks - start) / 1_000_000, 2),
        }
        if event["stage"] == "window-visible" and value:
            later = [tick for tick in display_ticks if tick >= ticks]
            change["next_display_ms"] = round((min(later) - ticks) / 1_000_000, 2) if later else None
        changes.append(change)
    return changes


def analyze(path):
    with open(path) as source:
        events = sorted(map(json.loads, source), key=lambda event: event["ticks"])
    first = next(event for event in events if event["stage"] == "workload-start")
    last = next(event["ticks"] for event in events if event["stage"] == "workload-end")
    window = first["identity"]
    host = next((
        event["detail"] for event in events
        if event["stage"] == "render-host-attached" and event["identity"] == window
    ), None)
    if host is None:
        raise ValueError("the trace needs a target window with a dedicated renderer")
    workload = [e for e in events if first["ticks"] <= e["ticks"] <= last]
    posts = {e["identity"]: e["ticks"] for e in workload if e["stage"] == "input-post"}
    scrolling = any(e["stage"] == "input-scroll-delivery-start" for e in workload)
    delivered = dispatches(workload, posts, window, first["detail"], scrolling)
    by_end = sorted((end, index) for index, (_, end) in delivered.items())
    end_ticks = [end for end, _ in by_end]

    frames = collect_frames(events)
    target_frames = [
        frame for (frame_host, _), frame in frames.items()
        if frame_host == host and "present" in frame
        and first["ticks"] <= frame.get("submit-start", 0) <= last
    ]
    target_frames.sort(key=lambda frame: frame["submit-start"])
    latency, display_latency, display_delay, dispatch_delay = [], [], [], []
    scroll_latency = []
    next_scroll = 0
    display_ticks, unavailable, dropped, pending = [], 0, 0, 0
    last_presented_input = last_displayed_input = -1
    for frame in target_frames:
        submitted = frame["submit-start"]
        displays = []
        for drawable in frame.get("drawables", []):
            if "drawable-displayed" in drawable:
                displays.append(drawable["drawable-displayed"])
            elif "drawable-dropped" in drawable:
                dropped += 1
            elif "drawable-unavailable" in drawable:
                unavailable += 1
            else:
                pending += 1
        displayed = max(displays, default=None)
        if displayed is not None:
            display_ticks.append(displayed)
            display_delay.append(displayed - frame["present"])
        position = bisect_right(end_ticks, submitted) - 1
        if position < 0:
            continue
        # A long wait can coalesce many scroll deltas into one visible frame.
        # Account for the oldest deltas too, including a wait spanning a drop.
        if scrolling and displayed is not None:
            while next_scroll <= position:
                scroll_latency.append(displayed - posts[by_end[next_scroll][1]])
                next_scroll += 1
        index = by_end[position][1]
        post = posts[index]
        # Bound the association to recent input. Independent invalidations can
        # also submit a frame shortly after input that did not change the view.
        if submitted - post > 100_000_000:
            continue
        if index > last_presented_input:
            latency.append(frame["present"] - post)
            dispatch_delay.append(submitted - end_ticks[position])
            last_presented_input = index
        if displayed is not None and index > last_displayed_input:
            display_latency.append(displayed - post)
            last_displayed_input = index

    result = {
        "posted": len(posts),
        "dispatched": len(delivered),
        "renderer returns": len(target_frames),
        "displayed": len(display_ticks),
        "drawable unavailable": unavailable,
        "drawable reported dropped": dropped,
        "drawable without display callback": pending,
        "input -> renderer return": summary(latency),
        "input -> display": summary(display_latency),
        "post gap": gaps(posts.values()),
        "post -> dispatch": summary(start - posts[i] for i, (start, _) in delivered.items()),
        "dispatch": summary(end - start for start, end in delivered.values()),
        "dispatch-end -> submit": summary(dispatch_delay),
        "submit -> render-start": summary(
            duration(frame, "submit-start", "render-start") for frame in target_frames
        ),
        "render-start -> renderer return": summary(
            duration(frame, "render-start", "present") for frame in target_frames
        ),
        "drawable wait": summary(wait for frame in target_frames for wait in drawable_waits(frame)),
        "renderer return -> display": summary(display_delay),
        "renderer stalls over 30 ms": slow_frames(frames, first["ticks"], host),
        "main-thread stalls over 30 ms": slow_application_turns(events, first["ticks"], last),
        "renderer return gap": gaps(frame["present"] for frame in target_frames),
        "display gap": gaps(display_ticks),
        "visibility changes": visibility_changes(workload, first["ticks"], display_ticks),
    }
    viewport = [e for e in workload if e["stage"] == "markdown-viewport"]
    if viewport:
        result["Markdown scroll range (points)"] = {
            "minimum": min(e["identity"] for e in viewport) / 1000,
            "maximum": max(e["identity"] for e in viewport) / 1000,
            "limit at start": viewport[0]["detail"] / 1000,
        }
    companion = next((e["identity"] for e in workload if e["stage"] == "companion-window"), None)
    if companion is not None:
        companion_host = next(
            e["detail"] for e in events
            if e["stage"] == "render-host-attached" and e["identity"] == companion
        )
        companion_ticks = [
            drawable["drawable-displayed"]
            for (window_id, _), frame in frames.items()
            if window_id == companion_host and first["ticks"] <= frame.get("submit-start", 0) <= last
            for drawable in frame.get("drawables", [])
            if "drawable-displayed" in drawable
        ]
        result["companion displayed"] = len(companion_ticks)
        result["companion display gap"] = gaps(companion_ticks)
        result["companion update gap"] = gaps(
            e["ticks"] for e in workload if e["stage"] == "companion-update"
        )
    if scrolling:
        result["each scroll -> first display"] = summary(scroll_latency)
        result["scrolls without a subsequent display"] = len(delivered) - next_scroll
    return result


if __name__ == "__main__":
    for path in sys.argv[1:]:
        print(path)
        for key, value in analyze(path).items():
            print(f"  {key}: {value}")
