"""用公开的牌史和合法动作调用 DouZero 的三席 WP / ADP 模型。

输入语义、LSTM 和全连接层对应 kwai/DouZero (Apache-2.0)。
这里共用 DouKing 的规则和历史，直接批量评分，不运行上游的发牌、训练或对战环境。
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from functools import lru_cache

import torch
from torch import nn

from model_files import checked

POINTS = (*range(3, 15), 17, 20, 30)
DECK = Counter({r: 4 if r < 20 else 1 for r in POINTS})
SEATS = ("landlord", "landlord_down", "landlord_up")


@dataclass
class PublicPlay:
    role: int
    hand: list[int]
    remaining: list[int]
    played: list[list[int]]
    moves: list[tuple[int, list[int]]]
    bombs: int

    @classmethod
    def from_position(cls, pos):
        # JJ 的叫分起点可以是任一席。出牌模型固定按地主、地主下家、地主上家轮转。
        lord = 0 if pos.mode == "pure" else max((v[0], s) for phase, s, v in pos.history if phase == 0)[1]
        order = [(lord + offset) % 3 for offset in range(3)]
        spent = [list(pos.prefix[1][s]) if pos.prefix else [] for s in order]
        moves = []
        bombs = 0
        for phase, seat, move in pos.history:
            if phase != 2:
                continue
            role = (seat - lord) % 3
            spent[role].extend(move)
            moves.append((role, move))
            bombs += int(move == [20, 30] or (len(move) == 4 and len(set(move)) == 1))
        return cls((pos.seat - lord) % 3, sorted(pos.hand.elements()),
                   [pos.remaining[s] for s in order], spent, moves, bombs)

    @property
    def other(self):
        # 对手只保留合计的未见牌。不能从用于规则验证的暗牌分配读取某家的手牌。
        used = Counter(self.hand)
        for row in self.played:
            used.update(row)
        other = DECK - used
        if used - DECK or other.total() + len(self.hand) != sum(self.remaining):
            raise ValueError("公开牌史和余量不符")
        return sorted(other.elements())


def vector(cards):
    counts = Counter(cards)
    return [int(counts[r] > j) for r in POINTS for j in range(DECK[r])]


def one_hot(index, size):
    if not 0 <= index < size:
        raise ValueError("余量或炸弹数无效")
    return [int(j == index) for j in range(size)]


def features(p: PublicPlay, legal: list[list[int]]):
    # 上一手过牌时向前找一手。连续两家过牌后领出，目标必须为空。
    target = next((cards for _, cards in reversed(p.moves[-2:]) if cards), [])
    x = vector(p.hand) + vector(p.other)
    if p.role == 0:
        x += vector(target) + vector(p.played[2]) + vector(p.played[1])
        x += one_hot(p.remaining[2] - 1, 17) + one_hot(p.remaining[1] - 1, 17)
    else:
        teammate = 3 - p.role
        latest = dict(p.moves)
        x += vector(p.played[0]) + vector(p.played[teammate]) + vector(target)
        x += vector(latest.get(0, [])) + vector(latest.get(teammate, []))
        x += one_hot(p.remaining[0] - 1, 20) + one_hot(p.remaining[teammate] - 1, 17)
    x += one_hot(p.bombs, 15)
    # 过牌也占用一手。最近十五手左侧补零，每三手构成 LSTM 的一个时间步。
    recent = [vector(cards) for _, cards in p.moves[-15:]]
    prefix = [[0] * 54] * (15 - len(recent))
    z = torch.tensor(prefix + recent, dtype=torch.float32).reshape(1, 5, 162)
    batch = torch.tensor([x + vector(action) for action in legal], dtype=torch.float32)
    return z, batch


class SeatModel(nn.Module):
    def __init__(self, role: int):
        super().__init__()
        self.lstm = nn.LSTM(162, 128, batch_first=True)
        size = (373 if role == 0 else 484) + 128
        for n in range(1, 7):
            self.add_module(f"dense{n}", nn.Linear(size, 512 if n < 6 else 1))
            size = 512

    def forward(self, z, batch):
        # 批次形状与上游一致，避免临界分差因单样本 LSTM 的浮点归约顺序而翻转。
        memory, _ = self.lstm(z.expand(len(batch), -1, -1).contiguous())
        x = torch.cat((memory[:, -1, :], batch), dim=1)
        for n in range(1, 6):
            x = getattr(self, f"dense{n}")(x).relu()
        return self.dense6(x).flatten()


@lru_cache(maxsize=6)
def model(role, objective):
    if objective not in ("wp", "adp") or role not in range(3):
        raise ValueError("未知 DouZero 模型")
    name = f"douzero_{objective.upper()}-{SEATS[role]}.ckpt"
    state = torch.load(checked(name), map_location="cpu", weights_only=True)
    net = SeatModel(role)
    net.load_state_dict(state, strict=True)
    return net.eval()


@torch.inference_mode()
def scores(p: PublicPlay, legal, objective="wp"):
    if not legal:
        raise ValueError("无合法动作")
    values = model(p.role, objective)(*features(p, legal))
    if not torch.isfinite(values).all():
        raise ValueError("模型评分无效")
    return values.tolist()


def probability(q: float) -> float:
    # WP 的终局回报为己方胜 +1、负 -1。线性层会轻微越界，限制显示范围。
    # 只有 WP 回报具有这个含义，ADP 分、策略概率以及真实战绩不得套用。
    return max(0.0, min(1.0, (q + 1.0) / 2.0))
