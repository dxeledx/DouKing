"""DouKing 本机决策进程。每行接收已确认的牌局、候选历史或当前快照，输出一行 JSON。"""

from __future__ import annotations

import json
import os
import random
import sys
from collections import Counter
from dataclasses import dataclass
from functools import lru_cache

from model_files import HYPER as WEIGHTS, checked

RANKS = dict(zip("3 4 5 6 7 8 9 10 J Q K A 2 小王 大王".split(), [*range(3, 15), 17, 20, 30]))
LABELS = {v: k for k, v in RANKS.items()}
DECK = Counter({v: 4 if v < 20 else 1 for v in LABELS})
POLICIES = ("max_adp", "max_wp", "net", "douzero_wp", "douzero_adp")
PHASES = ("bidding", "doubling", "playing")


class Unavailable(Exception):
    """保留牌局和识别结果，下一次取得有效画面后重新决策。"""


class InconsistentSearch(Unavailable):
    """同一公开局面在两种未见牌分配下没有得到一致搜索结果。"""


@lru_cache(maxsize=2)
def load_player(objective="adp"):
    # 叫抢、加倍和规则重放共用 Max 环境，每条请求仍独立重建缓存和牌局。
    if objective not in ("wp", "adp"):
        raise Unavailable("未知搜索目标")
    try:
        files = [checked(name) for name in WEIGHTS]
    except (ValueError, OSError) as exc:
        raise Unavailable("请检查 HyperDou 权重是否完整") from exc
    os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"] = "1"
    os.environ.pop("TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD", None)
    os.environ.setdefault("RAYON_NUM_THREADS", "4")
    import torch
    from hyperdou.max_player import HyperDouMaxPlayer

    torch.set_num_threads(1)
    player = HyperDouMaxPlayer(*files, device="cpu", objective=objective)
    a = player.adapter
    if a.yomi is None or a.post_value is None or a.open_value is None or (objective == "adp" and not a.enable_midgame_dag):
        raise Unavailable("HyperDou-Max 搜索组件未就绪")
    return player


def cards(values, name, *, allow_pass=False):
    if not isinstance(values, list) or len(values) > 20 or (not values and not allow_pass):
        raise Unavailable(f"{name}张数无效")
    if not all(isinstance(x, str) and x in RANKS for x in values):
        raise Unavailable(f"{name}含未确认的牌面")
    counts = Counter(RANKS[x] for x in values)
    if counts - DECK:
        raise Unavailable(f"{name}同点数牌过多")
    return counts


def integer(value):
    # JSON 的布尔值在 Python 中是 int 的子类，不能当座位、张数或请求编号使用。
    return isinstance(value, int) and not isinstance(value, bool)


def numbers(values, hi, name):
    if not isinstance(values, list) or len(values) > 3 or not all(
        integer(x) and 0 <= x <= hi for x in values
    ):
        raise Unavailable(f"{name}记录无效")
    return values


@dataclass
class Position:
    mode: str
    seat: int
    hand: Counter
    remaining: list[int]
    bottom: Counter
    known: list[Counter]
    history: list[tuple[int, int, list[int]]]
    phase: int
    # 仅在牌史中断后使用。计数按固定地主、下家、上家排列；不作为真实动作写到历史。
    prefix: tuple[int, list[list[int]]] | None = None

    def deal(self, reverse: bool):
        # 只给两位玩家分配未见牌。底牌未揭晓时，最后三张同样参与置换。
        unused = DECK - self.bottom - sum(self.known, Counter())
        pool = sorted(unused.elements(), reverse=reverse)
        hands = []
        for fixed in self.known:
            need = 17 - fixed.total()
            hands.append(sorted([*fixed.elements(), *pool[:need]]))
            del pool[:need]
        return (*hands, sorted(self.bottom.elements()) if self.bottom else pool)


def parse(data: dict) -> Position:
    mode = data.get("mode")
    # 离线起手面板只提交 17 张叫分或 20 张地主首出，不能用此入口隐去中盘历史。
    legacy = mode in ("bid", "lead")
    if mode not in ("pure", "full", "bid123", "bid", "lead"):
        raise Unavailable("未知的三人斗地主规则")
    bids = numbers(data.get("bids"), 3, "叫分")
    doubles = numbers(data.get("doubles", [] if legacy else None), 1, "加倍")
    plays = data.get("plays", [] if legacy else None)
    if not isinstance(plays, list) or len(plays) > 162:
        raise Unavailable("出牌记录无效")
    if legacy:
        if doubles or plays or (mode == "bid" and (len(bids) == 3 or 3 in bids)):
            raise Unavailable("当前不是起手阶段")
        mode = "bid123" if mode == "bid" else "pure"
    seat = data.get("seat", len(bids) if legacy else None)
    if not integer(seat) or seat not in range(3):
        raise Unavailable("请核对本家座位")
    hand = cards(data.get("hand"), "本家手牌")
    bottom = cards(data.get("bottom"), "底牌", allow_pass=True)
    if mode == "pure" and bids:
        raise Unavailable("固定地主模式不接收叫分记录")
    if mode != "full" and doubles:
        raise Unavailable("当前模式没有加倍阶段")

    # 座位编号始终按叫分先后排列，不随地主归属改变。三个阶段使用独立的轮次顺序。
    history = []
    highest = 0
    for i, bid in enumerate(bids):
        if highest == 3 or (bid and bid <= highest):
            raise Unavailable("叫分记录不是有效的递增序列")
        history.append((0, i, [bid]))
        highest = max(highest, bid)
    identified = mode == "pure" or highest == 3 or len(bids) == 3
    remaining = [17, 17, 17]
    known = [Counter(), Counter(), Counter()]
    if not identified:
        if bottom or doubles or plays:
            raise Unavailable("叫分尚未完成，不能使用底牌、加倍或出牌记录")
        landlord, phase, actor = None, 0, len(bids)
    else:
        if mode != "pure" and highest == 0:
            raise Unavailable("三家都不叫，本局已流局")
        if bottom.total() != 3:
            raise Unavailable("请确认三张公开底牌")
        landlord = 0 if mode == "pure" else bids.index(highest)
        remaining[landlord] += 3
        # 两名农民均不加倍时，地主不会反加倍。两个相同的 0 是两条独立记录。
        steps = (2 if doubles[:2] == [0, 0] else 3) if mode == "full" else 0
        if len(doubles) > steps or (len(doubles) < steps and plays):
            raise Unavailable("加倍记录与出牌阶段不一致")
        for i, double in enumerate(doubles):
            history.append((1, (landlord + i + 1) % 3, [double]))
        if len(doubles) < steps:
            phase, actor = 1, (landlord + len(doubles) + 1) % 3
        else:
            phase, actor = 2, landlord
        for i, values in enumerate(plays):
            move = cards(values, f"第 {i + 1} 手", allow_pass=True)
            remaining[actor] -= move.total()
            if remaining[actor] <= 0:
                raise Unavailable("已有玩家出完或超出余牌，请检查是否切换新局")
            known[actor] += move
            history.append((2, actor, sorted(move.elements())))
            actor = (actor + 1) % 3
    if actor != seat:
        raise Unavailable("轮次未到本家，请检查是否漏记了出牌或不出")
    if remaining[seat] != hand.total():
        raise Unavailable(f"本家应剩 {remaining[seat]} 张，实际识别 {hand.total()} 张")
    if "remaining" in data and numbers(data["remaining"], 20, "各家余量") != remaining:
        raise Unavailable("牌桌余量与出牌记录不符")

    # 还原拿底牌之前的 17 张。地主已打出的同点数牌优先抵扣公开底牌，
    # 尚未打出的底牌保留给地主，不能让其他人分到这几张牌。
    known[seat] += hand
    if landlord is not None:
        if landlord == seat and bottom - known[seat]:
            raise Unavailable("地主起手牌未包含全部底牌")
        known[landlord] -= bottom
    if any(k.total() > 17 for k in known) or sum(known, bottom) - DECK:
        raise Unavailable("手牌、底牌与已出牌冲突，无法还原整副牌")
    return Position(mode, seat, hand, remaining, bottom, known, history, phase)


def observe(player, seat, phase):
    rules = player.adapter.rs_env
    if player.env.done or rules.is_over:
        raise Unavailable("规则引擎判定本局已结束")
    obs, glob, mask, _, role, current = player.env.observe()
    # 微步网络将领出记为 2、跟牌记为 3，规则引擎的两者都属于出牌阶段。
    stage = 2 if glob[1] == 3 else glob[1]
    if current != seat or rules.acting_seat != seat or stage != phase or rules.phase != PHASES[phase]:
        raise Unavailable("模型阶段与牌局记录不一致")
    # 局号只是重置 KV 缓存的标识，不属于牌桌可见输入。
    return obs, glob, mask, role


class PublicRules:
    """DouZero 独立进程只需要两套规则重放，不加载另一个模型的权重或搜索表。"""

    def __init__(self):
        import doudizhu_rs

        self.env = doudizhu_rs.FttSingleEnvV6()

    def reset(self, first, second, third, bottom, mode):
        from types import SimpleNamespace
        import doudizhu_rs

        score = "alphadou" if mode == "bid123" else "exponential"
        rules = doudizhu_rs.DouDizhuEnv(enable_double=mode == "full", allow_super_double=False,
                                        score_mode=score, seed=2026)
        rules.reset_with_cards(first, second, third, bottom)
        if mode == "pure":
            rules.step([3])
        self.env.reset_with_cards(first, second, third, bottom, mode=mode)
        self.adapter = SimpleNamespace(rs_env=rules, ftt_env=self.env)

    def sync_external_action(self, action):
        rules = self.adapter.rs_env
        if self.env.done or action not in rules.legal_actions():
            raise ValueError("非法历史动作")
        for micro in self.env.encode_external_macro(action):
            self.env.step_micro(int(micro))
        rules.step(action)


@lru_cache(maxsize=1)
def public_player():
    os.environ.setdefault("TORCH_FORCE_WEIGHTS_ONLY_LOAD", "1")
    import torch

    torch.set_num_threads(1)
    return PublicRules()


def choose(player, pos, legal, policy):
    # 开局没有 DouZero 出牌输入。统一采用既有的叫分与加倍策略，不伪装成另一模型的结果。
    if pos.phase != 2 or policy in ("max_wp", "max_adp"):
        return player.act()
    if policy == "net":
        from hyperdou.player import HyperDouNetPlayer
        return HyperDouNetPlayer.from_replay(player.adapter).act()
    if policy in ("douzero_wp", "douzero_adp"):
        from douzero import PublicPlay, scores
        try:
            values = scores(PublicPlay.from_position(pos), legal, policy.split("_")[1])
        except (OSError, ValueError, RuntimeError) as exc:
            raise Unavailable("DouZero 权重或输入无效，请检查模型") from exc
        return legal[values.index(max(values))]
    raise Unavailable("不支持该出牌模型")


def evaluate(player, pos, deal, policy):
    player.reset(*deal, mode=pos.mode)
    rules = player.adapter.rs_env
    if pos.prefix is not None:
        leader, spent = pos.prefix
        rules.resume_lead(player.adapter.ftt_env, leader, spent)
    visible = []
    for i, (phase, actor, action) in enumerate(pos.history):
        # 每步交给 Rust 规则环境检查合法动作；仅本人已发生的动作进入本人时序记忆。
        state = observe(player, actor, phase)
        try:
            if actor == pos.seat:
                visible.append(state)
            # DouZero 读取单独的公开序列。仍用 Rust 验证每个历史动作，不重复计算 Max 特征。
            if actor == pos.seat and not policy.startswith("douzero_"):
                player.sync_own_action(action)
            else:
                player.sync_external_action(action)
        except ValueError as exc:
            raise Unavailable(f"第 {i + 1} 个动作非法，请核对牌局历史") from exc
    visible.append(observe(player, pos.seat, pos.phase))
    hands = rules.seat_hands()
    if list(map(len, hands)) != pos.remaining or Counter(hands[pos.seat]) != pos.hand:
        raise Unavailable("引擎重放后的手牌或各家余量不一致")
    if visible[-1][0][::8] != bytes(pos.hand[rank] for rank in LABELS):
        raise Unavailable("网络输入与本家手牌不一致")
    legal = rules.legal_actions()
    move = sorted(choose(player, pos, legal, policy))
    if move not in legal:
        raise Unavailable("模型没有返回当前局面的合法动作")
    return visible, move


def suggest(player, pos, policy="max_adp"):
    # 每次按已确认记录从头重放，重复收到同一帧不会额外推进局面。
    # 两种符合已知事实的暗牌填法都要得到相同的本家输入与决策。
    deal = pos.deal(False)
    visible, move = evaluate(player, pos, deal, policy)
    alternate = pos.deal(True)
    if alternate != deal:
        other_visible, other_move = evaluate(player, pos, alternate, policy)
        if visible != other_visible:
            raise Unavailable("两组本家公开输入不一致，等待新画面")
        if move != other_move:
            # 残局搜索有节点预算和共享置换表。仅当公开输入逐步完全相同而返回动作
            # 不同时，倒序复算两次。仍有分歧就舍弃此候选，不能采纳首次返回的某一手。
            check, again = evaluate(player, pos, alternate, policy)
            final, move = evaluate(player, pos, deal, policy)
            if visible != check or visible != final:
                raise Unavailable("复算时本家公开输入不一致，等待新画面")
            if again != move:
                raise InconsistentSearch("两次搜索有分歧，正在重新核对牌局")
    if pos.phase == 0:
        return "bid", move[0], [], f"叫 {move[0]} 分" if move[0] else "不叫"
    if pos.phase == 1:
        return "double", move[0], [], "加倍" if move[0] else "不加倍"
    ranks = [LABELS[v] for v in reversed(move)]
    first = not any(phase == 2 for phase, _, _ in pos.history)
    text = ("首出 " if first else "出牌 ") + " ".join(ranks) if ranks else "不出"
    return "play", 0, ranks, text


def covered_double(player, data):
    """小程序在亮底前只给数秒加倍时间；只按当时能看到的 17 张和叫分历史做估计。"""
    bids = numbers(data.get("bids"), 3, "叫分")
    seat = data.get("seat")
    hand = cards(data.get("hand"), "本家手牌")
    if not integer(seat) or seat not in range(3) or hand.total() != 17:
        raise Unavailable("亮底前需要完整的 17 张手牌和座位")
    if any(data.get(key) != [] for key in ("bottom", "doubles", "plays")):
        raise Unavailable("亮底前不能传入底牌、加倍或出牌结果")
    highest = 0
    for b in bids:
        if highest == 3 or (b and b <= highest):
            raise Unavailable("叫分序列不合法")
        highest = max(highest, b)
    if not highest or (len(bids) < 3 and highest != 3):
        raise Unavailable("还没有定地主")
    landlord = bids.index(highest)
    # Max 的标准加倍模型会看已翻底牌和前序加倍。这里对不同底牌及所有
    # 合法前序分别求决策，不把任何一次模拟当成这局的真实动作或补入后续历史。
    order = (seat - landlord - 1) % 3
    prefixes = (((),), ((0,), (1,)), ((0, 1), (1, 0), (1, 1)))[order]
    own = sorted(hand.elements())
    unknown = sorted((DECK - hand).elements())
    rng = random.Random(bytes([seat, *own, *bids]))
    votes = [0] * len(prefixes)
    trials = 12
    for _ in range(trials):
        rng.shuffle(unknown)
        hands = [sorted(unknown[:17]), sorted(unknown[17:34])]
        hands.insert(seat, own)
        for j, prefix in enumerate(prefixes):
            player.reset(*hands, sorted(unknown[34:]), mode="full")
            for index, bid in enumerate(bids):
                sync = player.sync_own_action if index == seat else player.sync_external_action
                sync([bid])
            for prior in prefix:
                player.sync_external_action([prior])
            observe(player, seat, 1)
            action = player.act()
            if action not in ([0], [1]):
                raise Unavailable("加倍动作无效")
            votes[j] += action[0]
    # 未知前序会影响选择时保留原倍数。没有“不加倍”按钮，等待倒计时结束即可。
    value = int(all(n > trials // 2 for n in votes))
    return "double", value, [], "亮底前估计 · " + ("加倍" if value else "不加倍")


def partial_play(player, data):
    """未读到底牌时用公开记录约束候选。候选不会写回牌局，读到实牌就恢复正常重放。"""
    if data.get("bottom") != [] or data.get("doubles") != []:
        raise Unavailable("缺底牌估计只适用已确认地主且无顺序加倍的普通牌局")
    bids = numbers(data.get("bids"), 3, "叫分")
    if bids and not max(bids):
        raise Unavailable("尚未确定地主")
    seat = data.get("seat")
    history = data.get("plays")
    if not integer(seat) or seat not in range(3) or not isinstance(history, list) or len(history) > 162:
        raise Unavailable("座位或出牌记录无效")
    landlord = bids.index(max(bids)) if bids else 0
    hand = cards(data.get("hand"), "本家手牌")
    played = [Counter(), Counter(), Counter()]
    for i, move in enumerate(history):
        played[(landlord + i) % 3] += cards(move, "历史动作", allow_pass=True)
    used = hand + sum(played, Counter())
    if used - DECK:
        raise Unavailable("已知点数超过一副牌")
    fixed = played[landlord] + (hand if landlord == seat else Counter())
    remaining = sorted((DECK - used).elements())
    if not 0 <= 20 - fixed.total() <= len(remaining):
        raise Unavailable("地主初始牌数量不符")
    # 从合法的地主初始 20 张中抽取三张，包含地主已经打出的牌。每组还要经过
    # 真实规则、手牌余量和两种暗牌分配核对。实际可出的牌由手牌和当前跟牌目标决定。
    rng = random.Random(bytes([seat, landlord, *bids, *sorted(used.elements())]))
    candidates = []
    observed = set()
    for _ in range(30):
        pool = list(fixed.elements()) + rng.sample(remaining, 20 - fixed.total())
        kitty = tuple(sorted(rng.sample(pool, 3)))
        if kitty in observed:
            continue
        observed.add(kitty)
        hypothesis = dict(data, mode="bid123" if bids else "pure", bottom=[LABELS[c] for c in kitty])
        pos = parse(hypothesis)
        if pos.phase != 2:
            raise Unavailable("缺底牌时只做出牌估计")
        candidates.append(pos)
        if len(candidates) == 3:
            break
    if len(candidates) != 3:
        raise Unavailable("无法生成三组不同的合法底牌")
    target = next((m for m in reversed(history[-2:]) if m), [])
    return recovered_choice(player, candidates, common_plays(hand, [target]), data.get("model", "max_adp"))


def common_plays(hand, targets):
    """以实际手牌求所有可能跟牌目标的合法动作交集，不能对一个猜测的点数直接点击。"""
    import doudizhu_rs

    if not isinstance(targets, list) or not 1 <= len(targets) <= 15:
        raise Unavailable("跟牌目标不完整")
    common = None
    for row in targets:
        rival = cards(row, "待压手牌", allow_pass=True)
        moves = doudizhu_rs.legal_moves_from_counts(
            [hand[k] for k in LABELS], [rival[k] for k in LABELS], 0 if row else 2
        )
        legal = {tuple(sorted(move)) for move in moves}
        common = legal if common is None else common & legal
    if not common:
        raise Unavailable("需要核对当前领出或跟牌状态")
    return common


def recovered_choice(player, positions, legal, policy):
    """历史有缺口时用所选出牌模型对多组可能局面表决。只返回在全部当前目标下都合法的动作。"""
    # 候选顺序由公开信息固定。按耗时截断会令慢机器只算第一种地主身份，
    # 同一个局面可能得到完全不同的建议。最多三组，重复的快照只算一票。
    distinct = []
    for pos in positions:
        if pos not in distinct:
            distinct.append(pos)
    votes = Counter()
    checked = False
    examined = 0
    for pos in distinct:
        examined += 1
        try:
            result = suggest(player, pos, policy)
        except InconsistentSearch:
            continue
        checked = True
        move = tuple(sorted(RANKS[rank] for rank in result[2]))
        if result[0] == "play" and move in legal:
            votes[move] += 1
            # 已知地主时，三组里的两票已决定结果，省去一次完整搜索。不同地主
            # 代表不同的队友关系，仍逐一评估。合法动作交集始终覆盖所有跟牌目标。
            if votes[move] * 2 > len(distinct) and examined < len(distinct):
                if all(candidate.seat == pos.seat for candidate in distinct):
                    break
    if not checked:
        raise InconsistentSearch("候选搜索有分歧，等待下一帧重试")
    if votes:
        move = votes.most_common(1)[0][0]
    elif () in legal:
        # 跟牌点数仍有歧义时，不能提交可能压不住的牌。自由领出不会进入此分支。
        move = ()
    else:
        raise Unavailable("尚未找到能核实的出牌")
    ranks = [LABELS[v] for v in reversed(move)]
    text = "出牌 " + " ".join(ranks) if ranks else "不出"
    # 合法交集兜底的不出也会记录真实票数，避免把它标成模型一致同意。
    return dict(ok=True, kind="play", value=0, cards=ranks, text=text, consensus=votes[move] == len(distinct),
                votes=votes[move], scenarios=examined)


def uncertain_play(player, data):
    history = data.get("plays")
    candidates = data.get("alternatives")
    if not isinstance(history, list) or not isinstance(candidates, list) or not 1 <= len(candidates) <= 3:
        raise Unavailable("漏牌候选无效")
    legal = common_plays(cards(data.get("hand"), "本家手牌"), data.get("targets"))

    def positions():
        for seq in candidates:
            if not isinstance(seq, list) or len(seq) != len(history):
                raise Unavailable("候选历史长度不一致")
            for seen, guess in zip(history, seq):
                if seen != guess and not (seen == ["?"] and isinstance(guess, list) and len(guess) == 1):
                    raise Unavailable("候选改动了已确认记录")
            pos = parse(dict(data, plays=seq))
            if pos.phase != 2:
                raise Unavailable("仅在出牌阶段恢复")
            yield pos

    return recovered_choice(player, positions(), legal, data.get("model", "max_adp"))


def snapshot_play(player, data):
    """重建当前轮的公开快照。无法还原的历史只做牌量估计，保留已经看到的后缀动作。"""
    snap = data.get("snapshot")
    if (
        not isinstance(snap, dict) or not integer(data.get("seat")) or data["seat"] != 0
        or data.get("bids") != [] or data.get("doubles") != []
    ):
        raise Unavailable("恢复快照缺少座位信息")
    start = numbers(snap.get("counts"), 20, "接入余量")
    current = numbers(data.get("remaining"), 20, "当前余量")
    if len(start) != 3 or len(current) != 3 or min(current) <= 0:
        raise Unavailable("需要三家当前余量")
    leader, lord = snap.get("leader"), snap.get("landlord")
    if not integer(leader) or leader not in range(3) or (
        lord is not None and (not integer(lord) or lord not in range(3))
    ):
        raise Unavailable("恢复座位无效")
    history = data.get("plays")
    prefix = snap.get("spent")
    if not isinstance(prefix, list) or len(prefix) != 3 or not isinstance(history, list) or len(history) > 162:
        raise Unavailable("恢复记录无效")
    played = [cards(row, "已知前缀", allow_pass=True) for row in prefix]
    hand = cards(data.get("hand"), "本家手牌")
    bottom = cards(data.get("bottom"), "公开底牌", allow_pass=True)
    if bottom.total() not in (0, 3) or (not bottom and lord is None):
        raise Unavailable("未读到底牌时需先确认地主座位")
    if hand.total() != current[0] or (leader + len(history)) % 3 != 0:
        raise Unavailable("恢复画面与本家轮次不符")
    # 坐标始终为本人、右家、左家。先把后缀各手加回，核实接入时的三家张数。
    accounted = [hand.copy(), Counter(), Counter()]
    remaining = start.copy()
    actions = []
    for i, row in enumerate(history):
        actor = (leader + i) % 3
        move = cards(row, "后缀动作", allow_pass=True)
        remaining[actor] -= move.total()
        accounted[actor] += move
        actions.append((actor, sorted(move.elements())))
    used = sum(played + accounted, Counter())
    if remaining != current or accounted[0].total() != start[0] or used - DECK:
        raise Unavailable("恢复牌量不守恒")
    target = next((m for m in reversed(history[-2:]) if m), [])
    legal = common_plays(hand, [target])

    def positions():
        # 用公开记录确定采样顺序。缺失点数和未见牌分配分开处理，后者仍进行双重核验。
        rng = random.Random(bytes([leader, *start, *current, *sorted(used.elements())]))
        roles = [lord] if lord is not None else [0, 1, 2]
        valid = 0
        for owner in roles * (3 if lord is not None else 1):
            base = [r.copy() for r in played]
            need = [(20 if s == owner else 17) - start[s] - base[s].total() for s in range(3)]
            if min(need) < 0:
                continue
            # 未打出的底牌只可能在地主手中，不能抽给其他人。尽量保留已知底牌。
            reserve = bottom - base[owner] - accounted[owner]
            if reserve - (DECK - used) or reserve.total() > need[owner] + start[owner] - accounted[owner].total():
                continue
            kitty_pool = sorted(reserve.elements())
            rng.shuffle(kitty_pool)
            spend = max(0, len(kitty_pool) - (start[owner] - accounted[owner].total()))
            if owner != 0:
                spend = rng.randint(spend, min(need[owner], len(kitty_pool)))
            base[owner].update(kitty_pool[:spend])
            need[owner] -= spend
            pool = sorted((DECK - used - reserve).elements())
            rng.shuffle(pool)
            if sum(need) > len(pool):
                continue
            for s in range(3):
                base[s].update(pool[:need[s]])
                del pool[:need[s]]
            fixed = [base[s] + accounted[s] for s in range(3)]
            fixed[owner].update(kitty_pool[spend:])
            # 部分投屏会裁掉底牌栏。此时已知地主，只在其可能持有的 20 张中取三张，
            # 这些点数仅用于本次推理，不能覆盖采样或记牌器中的未知底牌。
            kitty = bottom
            if not kitty:
                rest = 20 - fixed[owner].total()
                if not 0 <= rest <= len(pool):
                    continue
                initial = sorted(fixed[owner].elements()) + rng.sample(pool, rest)
                kitty = Counter(rng.sample(initial, 3))
            fixed[owner] -= kitty
            order = [(owner + i) % 3 for i in range(3)]
            if any(f.total() > 17 for f in fixed) or sum(fixed, kitty) - DECK:
                continue
            valid += 1
            yield Position(
                "pure", (-owner) % 3, hand, [current[s] for s in order], kitty, [fixed[s] for s in order],
                [(2, (s - owner) % 3, move) for s, move in actions], 2,
                ((leader - owner) % 3, [sorted(base[s].elements()) for s in order]),
            )
        if not valid:
            raise Unavailable("底牌和当前余量不能组成有效快照")

    return recovered_choice(player, positions(), legal, data.get("model", "max_adp"))


def contest_choice(player, data):
    """仅在本地映射二选一叫抢和同时加倍，不把假设写入真实叫牌或出牌历史。"""
    kind, seat = data.get("mode"), data.get("seat")
    if kind not in ("call", "rob", "stake") or not integer(seat) or seat not in range(3):
        raise Unavailable("叫抢或加倍座位无效")
    if any(data.get(field) != [] for field in ("bids", "doubles", "plays")):
        raise Unavailable("开局决策不能带入未核实的历史")
    hand = cards(data.get("hand"), "手牌")
    announcements = data.get("declarations", [])
    if not isinstance(announcements, list) or len(announcements) > 12:
        raise Unavailable("开局宣告无效")
    for event in announcements:
        if not isinstance(event, dict) or event.get("choice") not in ("call", "rob", "stake"):
            raise Unavailable("开局动作不完整")
        if any(not integer(event.get(k)) or event[k] not in range(3) for k in ("seat", "value")):
            raise Unavailable("开局动作数值无效")
        if event["choice"] != "stake" and event["value"] == 2:
            raise Unavailable("叫抢值无效")
    if kind in ("call", "rob"):
        if seat != 0 or data.get("bottom") != [] or hand.total() != 17:
            raise Unavailable("叫抢只能使用本家 17 张起手牌")
        # Max 原生使用叫分。无人叫牌时按已见的不叫次数构造前序；
        # 抢地主时分别测试一次、两次正向叫牌压力，要求模型仍愿意提高叫分。
        if kind == "call":
            passes = {e["seat"] for e in announcements if e["seat"] and e["choice"] == "call" and not e["value"]}
            prefixes = [[0] * len(passes)]
        else:
            contested = any(e["choice"] == "rob" and e["value"] for e in announcements)
            prefixes = [[1, 2]] if contested else [[1], [0, 1]]
        results = []
        for bids in prefixes:
            pos = parse(dict(data, mode="bid123", seat=len(bids), bids=bids))
            result = suggest(player, pos)
            if result[0] != "bid":
                raise Unavailable("叫抢阶段与模型不符")
            results.append(result[1] > max(bids, default=0))
        value = int(all(results))
        label = ("不叫", "叫地主") if kind == "call" else ("不抢", "抢地主")
    else:
        # 只接受普通加倍和不加倍。模拟符合已知身份的顺序加倍信息集，
        # 座位由真实地主旋转为 0；底牌和手牌保持不变，绝不点击道具。
        if hand.total() != (20 if seat == 0 else 17) or cards(data.get("bottom"), "底牌").total() != 3:
            raise Unavailable("需先确认地主、手牌和三张底牌")
        prefixes = {1: [[]], 2: [[0], [1]], 0: [[0, 1], [1, 0], [1, 1]]}[seat]
        results = []
        for factors in prefixes:
            pos = parse(dict(data, mode="full", bids=[3], doubles=factors))
            result = suggest(player, pos)
            if result[0] != "double":
                raise Unavailable("加倍阶段与模型不符")
            results.append(result[1] == 1)
        value = int(sum(results) * 2 > len(results))
        label = ("不加倍", "加倍")
    return dict(ok=True, kind=kind, value=value, text=label[value], cards=[],
                consensus=len(set(results)) == 1, votes=results.count(bool(value)), scenarios=len(results))


def analyze(data):
    policy = data.get("model", "max_adp")
    if policy not in POLICIES:
        raise Unavailable("未知出牌模型")
    mode = data.get("mode")
    # 独立备用通道只处理普通出牌或恢复局面。叫牌与加倍仍由开局网络独立负责。
    special = mode in ("warmup", "call", "rob", "stake", "covered", "snapshot", "partial") or data.get("alternatives") is not None
    state = None if special else parse(data)
    zero_play = policy.startswith("douzero_") and (
        mode in ("warmup", "snapshot", "partial") or data.get("alternatives") is not None
        or (state is not None and state.phase == 2)
    )
    player = public_player() if zero_play else load_player("wp" if policy == "max_wp" else "adp")
    if mode == "warmup":
        if policy.startswith("douzero_"):
            from douzero import model
            for role in range(3):
                model(role, policy.split("_")[1])
        return dict(ok=True, text="ready", model=policy)
    if mode in ("call", "rob", "stake"):
        return dict(**contest_choice(player, data), model="opening")
    if mode == "snapshot" or data.get("alternatives") is not None:
        reply = snapshot_play(player, data) if mode == "snapshot" else uncertain_play(player, data)
        return dict(**reply, model=policy)
    if mode == "partial":
        return dict(**partial_play(player, data), model=policy)
    if state is None:
        kind, value, ranks, text = covered_double(player, data)
    else:
        kind, value, ranks, text = suggest(player, state, policy)
    reply = dict(ok=True, kind=kind, value=value, cards=ranks, text=text,
                 model=policy if kind == "play" else "opening")
    if kind == "play":
        # 所有模型用同一个 WP 参考尺度评估已选动作。缺牌、快照和模拟候选不输出胜率。
        # 评分只用于显示，独立评估组件不可拖死已经生成的合法动作。
        try:
            from douzero import PublicPlay, probability, scores
            chosen = sorted(RANKS[c] for c in ranks)
            score, = scores(PublicPlay.from_position(state), [chosen])
            reply["winEstimate"] = probability(score)
        except (OSError, ImportError, ValueError, RuntimeError, KeyError):
            pass
    return reply


def main():
    for line in sys.stdin.buffer:
        req_id = 0
        try:
            data = json.loads(line)
            if not isinstance(data, dict) or not integer(data.get("id", 0)):
                raise Unavailable("请求编号无效")
            req_id = data.get("id", 0)
            reply = analyze(data)
        except (json.JSONDecodeError, UnicodeError):
            reply = dict(ok=False, text="请求格式错误")
        except Unavailable as exc:
            reply = dict(ok=False, text=str(exc))
        except (ImportError, OSError):
            reply = dict(ok=False, text="请检查 Python 环境和本机推理组件")
        except Exception as exc:
            print(f"DouKing {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
            reply = dict(ok=False, text="模型推理失败，已暂停建议")
        print(json.dumps(dict(id=req_id, **reply), ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
