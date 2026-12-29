#!/usr/bin/env python3
"""统计 DouKing 的本地实局记录，按需导出待复核的牌面索引。"""

import argparse
import json
import math
import os
import sys
from collections import Counter, defaultdict
from contextlib import ExitStack
from pathlib import Path

DEFAULT_ROOT = Path.home() / "Library/Application Support/DouKing/Samples"
RANKS = set("3 4 5 6 7 8 9 10 J Q K A 2 小王 大王".split())


def invalid_constant(value):
    raise ValueError(value)


def events(path, stats):
    # 正在采集的文件可能只写入了最后一行的一部分，逐行解码以保留此前记录。
    with path.open("rb") as stream:
        for line_no, line in enumerate(stream, 1):
            try:
                row = json.loads(line, parse_constant=invalid_constant)
                if not isinstance(row, dict) or row.get("schema") != 1:
                    raise ValueError("未知版本")
                # 拒绝无效代理码和超出浮点范围的数值，避免一条坏行中断整个导出。
                json.dumps(row, ensure_ascii=False, allow_nan=False).encode("utf-8")
                if any(not isinstance(row.get(key), str) or not row[key]
                       for key in ("session_id", "game_id", "event")):
                    raise ValueError("缺少标识")
                if row["event"] in ("frame", "correction", "mark") and type(row.get("frame_id")) is not int:
                    raise ValueError("无效帧号")
                yield line_no, row
            except (ValueError, UnicodeError, RecursionError):
                stats["bad_lines"] += 1


def image_path(game, ref, root):
    # 仅允许本局 frames 目录的普通 JPEG 文件，拒绝绝对路径、跨目录及符号链接。
    if not isinstance(ref, str) or "\0" in ref:
        return None
    path = Path(ref)
    if path.parent != Path("frames") or path.suffix.lower() not in (".jpg", ".jpeg"):
        return None
    photo = game / path
    try:
        if not photo.parent.is_symlink() and not photo.is_symlink() and photo.is_file() and photo.stat().st_size:
            return photo.relative_to(root).as_posix()
    except OSError:
        pass
    return None


def valid_box(box):
    if not isinstance(box, list) or len(box) != 4:
        return False
    if not all(type(v) in (int, float) and 0 <= v <= 1 for v in box):
        return False
    x, y, w, h = box
    return w > 0 and h > 0 and x + w <= 1.00001 and y + h <= 1.00001


def labels(scene, edits, stats):
    played = scene.get("played") or {}
    if not isinstance(played, dict):
        stats["bad_rows"] += 1
        played = {}
    rows = {name: scene.get(name, []) for name in ("hand", "bottom")}
    rows.update({seat: played.get(seat, []) for seat in ("left", "me", "right")})
    for area, hits in rows.items():
        if not isinstance(hits, list):
            stats["bad_rows"] += 1
            continue
        for index, hit in enumerate(hits):
            if not isinstance(hit, dict) or not valid_box(hit.get("box")):
                stats["bad_boxes"] += 1
                continue
            predicted, score = hit.get("rank"), hit.get("score")
            if not isinstance(predicted, str) or predicted not in RANKS:
                predicted = "?"
            if type(score) not in (int, float) or not 0 <= score <= 1:
                score = None
            # 一处校正只能确认该帧同一手牌框的点数，不能替其他框、颜色或整幅图背书。
            rank, corrected = predicted, False
            if area == "hand":
                for edit in edits:
                    if type(edit.get("index")) is not int or edit["index"] != index:
                        continue
                    box = edit.get("box")
                    if (isinstance(edit.get("to"), str) and edit["to"] in RANKS
                            and valid_box(box) and all(math.isclose(a, b, abs_tol=1e-5)
                                                      for a, b in zip(hit["box"], box))):
                        rank, corrected = edit["to"], True
                        stats["applied_corrections"] += 1
            # 由牌史核实的王保留字形原分数和独立标记，不能作为人工确认的训练标签。
            yield dict(area=area, index=index, box_xywh_norm=hit["box"], predicted=predicted,
                       verified_joker=hit.get("verified_joker") is True,
                       score=score, predicted_red=hit.get("red"), rank=rank, source="human" if corrected else "automatic",
                       rank_status="corrected" if corrected else "unreviewed", box_status="unreviewed")


def scan(path, root, cards, review):
    stats, kinds = Counter(), Counter()
    frames, linked = {}, defaultdict(list)
    identity = {}
    outcome = "unknown"
    for line_no, row in events(path, stats):
        if not identity:
            identity = {k: row[k] for k in ("session_id", "game_id")}
        kind = row["event"]
        kinds[kind] += 1
        state = row.get("state")
        if isinstance(state, dict) and state.get("outcome") in ("landlord", "farmers", "draw", "unknown"):
            outcome = state["outcome"]
        key = (row["session_id"], row["game_id"], row.get("frame_id"))
        if kind == "frame":
            if key in frames:
                stats["duplicate_frames"] += 1
            else:
                frames[key] = (line_no, row)
        elif type(key[2]) is int and kind in ("mark", "correction", "conflict"):
            linked[key].append(row)

    # 纠错可能晚于原始画面，等同一局日志读完后再按三重 ID 关联。
    for (session, game, fid), (line_no, frame) in frames.items():
        image = image_path(path.parent, frame.get("image"), root)
        if not image:
            stats["omitted_images" if frame.get("image_omitted") else "missing_images"] += 1
        scene = frame.get("scene")
        if not isinstance(scene, dict):
            stats["bad_rows"] += 1
            scene = {}
        nearby = linked.get((session, game, fid), [])
        edits = [r for r in nearby if r["event"] == "correction"]
        reasons = frame.get("reasons")
        tags = {r for r in reasons if isinstance(r, str)} if isinstance(reasons, list) else set()
        tags.update(r["event"] for r in nearby)
        if scene.get("issue"):
            tags.add("conflict")
        base = dict(session_id=session, game_id=game, frame_id=fid, image=image,
                    preview_only=scene.get("preview_only") is True,
                    width=frame.get("width"), height=frame.get("height"))
        for label in labels(scene, edits, stats):
            if label["predicted"] == "?" or label["score"] is None or label["score"] < 0.75:
                tags.add("uncertain")
            if image:
                stats[label["rank_status"]] += 1
                if cards:
                    cards.write(json.dumps({**base, **label}, ensure_ascii=False) + "\n")
        priority = next((i for i, flag in enumerate(("mark", "manual", "correction", "conflict", "uncertain"))
                         if flag in tags), 5)
        stats["frames"] += 1
        stats["flagged"] += int(priority < 5)
        if cards:
            review.append(dict(**base, priority=priority, reasons=sorted(tags), log=path.relative_to(root).as_posix(),
                               line=line_no, stable=frame.get("stable") is True, time_ms=frame.get("time_ms"),
                               image_omitted=frame.get("image_omitted")))
    stats["unmatched_corrections"] = kinds["correction"] - stats["applied_corrections"]
    return dict(**identity, log=path.relative_to(root).as_posix(), events=kinds, counts=stats, outcome=outcome)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, nargs="?", default=DEFAULT_ROOT, help="样本根目录，默认使用 DouKing 的采样目录")
    parser.add_argument("--export", type=Path, help="导出至一个新目录，不复制原图")
    args = parser.parse_args()
    root = args.root.expanduser().resolve()
    if not root.is_dir():
        parser.error(f"未找到样本目录 {root}")
    games, review, counts, totals = [], [], Counter(), Counter()
    with ExitStack() as stack:
        cards = None
        if args.export:
            out = args.export.expanduser()
            out.mkdir(mode=0o700, parents=True, exist_ok=False)
            cards = stack.enter_context((out / "cards.jsonl").open("x", encoding="utf-8"))
        for parent, dirs, files in os.walk(root, followlinks=False):
            dirs[:] = sorted(d for d in dirs if not (Path(parent) / d).is_symlink())
            log = Path(parent) / "events.jsonl"
            if "events.jsonl" not in files or log.is_symlink() or not log.is_file():
                continue
            game = scan(log, root, cards, review)
            games.append(game)
            data = game["counts"]
            counts.update(data)
            totals.update(game["events"])
            print(f"{log.parent.relative_to(root)}  {data['frames']} 帧  优先复核 {data['flagged']}  "
                  f"省略图片 {data['omitted_images']}  "
                  f"缺图 {data['missing_images']}  坏行 {data['bad_lines']}  纠正 {data['corrected']} 个点数")
        if args.export:
            with (out / "review.jsonl").open("x", encoding="utf-8") as stream:
                for entry in sorted(review, key=lambda r: r["priority"]):
                    stream.write(json.dumps(entry, ensure_ascii=False) + "\n")
            with (out / "summary.json").open("x", encoding="utf-8") as stream:
                json.dump(dict(games=games, counts=counts, events=totals), stream, ensure_ascii=False, indent=2)
    print(f"合计 {len(games)} 份记录，{counts['frames']} 帧，省略图片 {counts['omitted_images']}，缺图 {counts['missing_images']}，"
          f"坏行 {counts['bad_lines']}，未匹配纠正 {counts['unmatched_corrections']}，"
          f"待审核点数 {counts['unreviewed']}，人工纠正点数 {counts['corrected']}")
    print("事件", dict(sorted(totals.items())))
    if args.export:
        print(f"索引保存在 {out}，图片相对 {root}。按 session_id 分组划分数据，自动标签均需复核。")


if __name__ == "__main__":
    try:
        main()
    except OSError as error:
        print(f"无法读取样本或建立新导出目录，{error}", file=sys.stderr)
        sys.exit(1)
