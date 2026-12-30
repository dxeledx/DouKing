"""离线用同一副牌对比不同出牌模型，不采集窗口、不写入实战战绩。"""

from __future__ import annotations

import argparse
import csv
import os
import random
import sys
import time
from pathlib import Path

os.environ.setdefault("RAYON_NUM_THREADS", "3")
os.environ.setdefault("OMP_NUM_THREADS", "1")
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Engine"))
import decision

HEADERS = ("seed", "role", "model", "other_policy", "won", "actions", "bombs", "decisions", "max_ms")


def deal(seed: int):
    # 不受全局随机数状态影响。同一编号的三席和所有待测策略使用相同发牌及底牌。
    deck = list(decision.DECK.elements())
    random.Random(seed).shuffle(deck)
    return [sorted(deck[i:i + 17]) for i in (0, 17, 34, 51)]


def labels(values):
    return [decision.LABELS[n] for n in sorted(values, reverse=True)]


def play(seed: int, hero: int, model: str, opponent: str):
    import doudizhu_rs
    import douzero

    cards = deal(seed)
    rules = doudizhu_rs.DouDizhuEnv(enable_double=False, score_mode="exponential", seed=seed)
    rules.reset_with_cards(*cards)
    rules.step([3])  # 固定首家为地主，隔离叫分、加倍策略和客户端操作的影响。
    moves, spent, times = [], [[], [], []], []
    while not rules.is_over:
        seat, hands = rules.acting_seat, rules.seat_hands()
        legal = rules.legal_actions()
        counts = list(map(len, hands))
        if seat == hero:
            # 只将本家的手牌、公开底牌、余量和动作序列传给应用的实际决策入口。
            query = dict(model=model, mode="pure", seat=seat, bottom=labels(cards[3]),
                         hand=labels(hands[seat]), plays=[labels(v) for _, v in moves],
                         remaining=counts, bids=[], doubles=[])
            start = time.monotonic()
            result = decision.analyze(query)
            if not result["ok"] or result["kind"] != "play" or result["model"] != model:
                raise RuntimeError("模型未返回对应出牌结果")
            move = sorted(decision.RANKS[x] for x in result["cards"])
            times.append(round(1000 * (time.monotonic() - start), 2))
        elif len(legal) == 1:
            move = legal[0]
        else:
            # 另两席（包括可能的农民队友）均用同一对照策略，各自只读取本席信息。
            pub = douzero.PublicPlay(seat, sorted(hands[seat]), counts, spent, moves, rules.bomb_num)
            scores = douzero.scores(pub, legal, opponent)
            move = legal[scores.index(max(scores))]
        if move not in legal or len(moves) >= 162:
            raise RuntimeError("牌局或候选动作异常")
        spent[seat].extend(move)
        moves.append((seat, move))
        rules.step(move)
    winner = next(i for i, h in enumerate(rules.seat_hands()) if not h)
    won = int((winner == 0) == (hero == 0))
    return (seed, douzero.SEATS[hero], model, opponent, won, len(moves), rules.bomb_num,
            len(times), max(times, default=0.0))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seed", type=int, default=849371, help="第一副牌的随机种子")
    parser.add_argument("--deals", type=int, default=4, help="独立发牌数，每副牌轮换三个座位")
    parser.add_argument("--models", choices=decision.POLICIES, nargs="+", default=decision.POLICIES)
    parser.add_argument("--out", type=Path, required=True, help="新建逐局 CSV 文件，不覆盖旧文件")
    args = parser.parse_args()
    if args.deals < 1 or args.seed < 0 or args.seed + args.deals > 2**64:
        parser.error("发牌数或随机种子超出范围")
    if len(set(args.models)) != len(args.models):
        parser.error("模型不能重复")
    if args.out.exists():
        parser.error("输出文件已存在，请选择新文件名")

    import torch

    torch.set_num_threads(1)
    wins = dict.fromkeys(args.models, 0)
    for policy in args.models:
        decision.analyze({"mode": "warmup", "model": policy})
    with args.out.open("x", newline="", encoding="utf-8") as stream:
        writer = csv.writer(stream)
        writer.writerow(HEADERS)
        for i in range(args.deals):
            other = "wp" if i % 2 == 0 else "adp"
            for j in range(3):
                hero = (i + j) % 3
                order = list(args.models)
                random.Random(args.seed + 3 * i + j).shuffle(order)
                for policy in order:
                    result = play(args.seed + i, hero, policy, other)
                    writer.writerow(result)
                    wins[policy] += result[4]
                    stream.flush()
            print(f"已完成 {i + 1} / {args.deals} 副", flush=True)
    games = args.deals * 3
    for policy in args.models:
        print(f"{policy}  {wins[policy]}/{games}  {wins[policy] / games:.1%}")


if __name__ == "__main__":
    main()
