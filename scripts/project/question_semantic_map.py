#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""C′ 题目语义映射：人工登记改题干/答案后的 old_id 去向，并校验映射。

与自动 q_key id-map（export_question_id_map.py 产出的 build/data/question_id_map.json）
分开维护：自动映射只认“内容完全未变”的题；改了 stem/answer/title/author/q_type 等
q_key 输入字段的题在 scripts/project/question_semantic_map.json 登记。

格式（schema=1）：
{
  "schema": 1,
  "entries": [
    {"old_id": 123, "old_q_key": "<旧 q_key>", "new_q_key": "<新 q_key>", "reason": "..."},
    {"old_id": 456, "old_q_key": "<旧 q_key>", "retired": true, "reason": "..."}
  ]
}
重建时 init_data.py --semantic-map 把 new_q_key 对应的新题分配给 old_id：旧 user.db
的 quiz_attempts/review_items 记录仍按 question_id 指向该新题，无需改写用户库。
retired 条目不分配任何新题；其 old_id 计入尾部追加下界，保证不会被新题复用。
条目在发布后保留：再次重建时已生效条目按幂等处理；若同一题再次改题，更新该条目的
old_q_key（为当前旧库 q_key）与 new_q_key；删题则改为 retired。

旧 id 校验边界：`--old-db` 以旧库 `max(questions.id)` 与 `sqlite_sequence.seq`
的较大值为历史上界；旧库已不存在的 retired old_id 必须不超过上界，且其 old_q_key
不得是旧库现役题目的 q_key（否则说明 old_id 登记错位）。旧库历史空洞且 old_q_key
从未在旧库出现时无法识别，只能按历史上界放行。
init_data.py 只持有 id-map，无法得知历史空洞/真实上界；对不在 id-map 的 retired
条目只能按 `max(id-map old_id) + 不在 id-map 的退休条目数` 做宽松上界。发布前必须
运行 `--old-db` 预检（严格 max+1 与空洞校验以它为准），且不得用新库替代旧库跑预检。

用法（发布前审核）：
    python3 scripts/project/question_semantic_map.py --old-db flutter_app/assets/data/classical.db
    python3 scripts/project/question_semantic_map.py --id-map build/data/question_id_map.json
退出码: 0 = 校验通过；1 = 映射非法/与旧库或新题库冲突
"""
import argparse
import json
import re
import sqlite3
import sys
from dataclasses import dataclass, field
from pathlib import Path

from generate_questions import compute_q_key

PROJECT_ROOT = Path(__file__).resolve().parents[2]
SEMANTIC_MAP_PATH = PROJECT_ROOT / "scripts/project/question_semantic_map.json"
DEFAULT_QUESTIONS_JSON = PROJECT_ROOT / "build/data/questions.json"
DEFAULT_ID_MAP = PROJECT_ROOT / "build/data/question_id_map.json"

Q_KEY_RE = re.compile(r"^[0-9a-f]{16}$")


class SemanticMapError(ValueError):
    """语义映射文件或映射关系不合法；消息逐行列出全部问题。"""


@dataclass(frozen=True)
class SemanticEntry:
    """一条人工映射：old_id 指向新题 q_key（remap）或退休（retire）。"""

    old_id: int
    old_q_key: str
    reason: str
    kind: str  # "remap" | "retire"
    new_q_key: str | None = None


@dataclass
class SemanticPlan:
    """本次重建的语义映射执行计划。"""

    entries: list[SemanticEntry] = field(default_factory=list)
    remap_by_qkey: dict[str, int] = field(default_factory=dict)
    applied_remap_old_ids: list[int] = field(default_factory=list)
    already_applied_remaps: list[int] = field(default_factory=list)
    retired_ids: list[int] = field(default_factory=list)
    applied_retire_old_ids: list[int] = field(default_factory=list)
    already_retired_old_ids: list[int] = field(default_factory=list)


def _check_q_key(value: object, label: str, errors: list[str]) -> bool:
    if not isinstance(value, str) or not Q_KEY_RE.fullmatch(value):
        errors.append(f"{label} 必须是 16 位小写十六进制 q_key，实际 {value!r}")
        return False
    return True


def _validate_entries(raw_entries: object, errors: list[str]) -> list[SemanticEntry]:
    if not isinstance(raw_entries, list):
        errors.append("entries 必须是数组")
        return []
    entries: list[SemanticEntry] = []
    seen_old_ids: set[int] = set()
    seen_new_qkeys: dict[str, int] = {}
    allowed = {"old_id", "old_q_key", "new_q_key", "retired", "reason"}
    for idx, raw in enumerate(raw_entries):
        label = f"entries[{idx}]"
        if not isinstance(raw, dict):
            errors.append(f"{label} 必须是对象")
            continue
        unknown = set(raw) - allowed
        if unknown:
            errors.append(f"{label} 含未知字段: {sorted(unknown)}")
        old_id = raw.get("old_id")
        if not isinstance(old_id, int) or isinstance(old_id, bool) or old_id < 1:
            errors.append(f"{label}.old_id 必须是正整数，实际 {old_id!r}")
            continue
        old_q_key = raw.get("old_q_key")
        old_ok = _check_q_key(old_q_key, f"{label}.old_q_key", errors)
        reason = raw.get("reason")
        if not isinstance(reason, str) or not reason.strip():
            errors.append(f"{label}.reason 必须是非空说明")
        retired = raw.get("retired", False)
        if not isinstance(retired, bool):
            errors.append(f"{label}.retired 必须是布尔值")
        has_new = "new_q_key" in raw
        if retired and has_new:
            errors.append(f"{label} 同时给出 retired 与 new_q_key；二者只能取其一")
        if not retired and not has_new:
            errors.append(f"{label} 必须给出 new_q_key 或 retired: true")
        new_q_key = raw.get("new_q_key")
        if not retired and has_new:
            _check_q_key(new_q_key, f"{label}.new_q_key", errors)
            if old_ok and new_q_key == old_q_key:
                errors.append(f"{label} 的 old_q_key 与 new_q_key 相同，内容未变无需登记")
        if old_id in seen_old_ids:
            errors.append(f"{label}.old_id={old_id} 重复")
        seen_old_ids.add(old_id)
        if not retired and has_new and isinstance(new_q_key, str):
            if new_q_key in seen_new_qkeys:
                errors.append(
                    f"{label}.new_q_key={new_q_key} 与 entries[{seen_new_qkeys[new_q_key]}] 重复")
            seen_new_qkeys.setdefault(new_q_key, idx)
        if not old_ok or not isinstance(reason, str) or not reason.strip():
            continue
        entries.append(SemanticEntry(
            old_id=old_id,
            old_q_key=str(old_q_key),
            reason=reason.strip(),
            kind="retire" if retired else "remap",
            new_q_key=None if retired else str(new_q_key),
        ))
    return entries


def load_semantic_map(path: str | Path) -> list[SemanticEntry]:
    """读取并校验语义映射 JSON；空 entries 合法。非法时抛 SemanticMapError。"""
    p = Path(path)
    if not p.is_file():
        raise SemanticMapError(f"找不到语义映射文件: {p}")
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as e:
        raise SemanticMapError(f"语义映射文件无法解析: {p}: {e}") from e
    errors: list[str] = []
    if not isinstance(raw, dict):
        raise SemanticMapError(f"{p}: 顶层必须是对象")
    unknown = set(raw) - {"schema", "entries"}
    if unknown:
        errors.append(f"顶层含未知字段: {sorted(unknown)}")
    schema = raw.get("schema")
    if not isinstance(schema, int) or isinstance(schema, bool) or schema != 1:
        errors.append(f"schema 必须为 1，实际 {schema!r}")
    entries = _validate_entries(raw.get("entries", []), errors)
    if errors:
        raise SemanticMapError("\n".join(errors))
    return entries


def invert_id_map(id_map: object) -> dict[int, str]:
    """把自动 id-map 的 {q_key: old_id} 反转为 {old_id: q_key}，并校验格式。"""
    if not isinstance(id_map, dict):
        raise SemanticMapError("id-map 必须是 JSON 对象（q_key → old_id）")
    errors: list[str] = []
    by_id: dict[int, str] = {}
    for q_key, old_id in id_map.items():
        _check_q_key(q_key, f"id-map 键 {q_key!r}", errors)
        if not isinstance(old_id, int) or isinstance(old_id, bool) or old_id < 1:
            errors.append(f"id-map[{q_key!r}] 必须是正整数，实际 {old_id!r}")
            continue
        if old_id in by_id:
            errors.append(f"id-map 中 old_id={old_id} 重复映射到多个 q_key")
        by_id[old_id] = str(q_key)
    if errors:
        raise SemanticMapError("\n".join(errors))
    return by_id


def _index_new_rows(new_rows: object) -> dict[str, dict]:
    if not isinstance(new_rows, list):
        raise SemanticMapError("questions.json 顶层必须是数组")
    errors: list[str] = []
    by_key: dict[str, dict] = {}
    for idx, row in enumerate(new_rows):
        if not isinstance(row, dict):
            errors.append(f"questions[{idx}] 必须是对象")
            continue
        q_key = row.get("q_key", "")
        if not isinstance(q_key, str) or not Q_KEY_RE.fullmatch(q_key):
            # 旧题库/测试 fixture 可能为空 q_key；语义映射只以合法 q_key 为目标
            continue
        if q_key in by_key:
            errors.append(f"questions.json 中 q_key={q_key} 重复")
        by_key[q_key] = row
    if errors:
        raise SemanticMapError("\n".join(errors))
    return by_key


def build_semantic_plan(entries: list[SemanticEntry], id_map: dict | None,
                        new_rows: list[dict], ceiling: int | None = None) -> SemanticPlan:
    """校验人工映射与旧 id-map / 新题库的一致性，产出本次重建执行计划。

    remap 条目把 new_q_key 的新题分配给 old_id（旧物理 id 沿用）；retired 条目
    不分配新题，并把 old_id 留给调用方计入尾部追加下界。已生效的条目幂等跳过。

    id_map: 自动 id-map 的 {q_key: old_id}；None 仅允许 entries 为空（首次建库无 id-map），
    非 dict 一律报错。
    ceiling: 旧库历史上界（max questions.id 与 sqlite_sequence.seq 较大值，由
    validate_with_old_db 传入）。为 None 时退回宽松上界：max(id-map old_id) +
    旧库已不存在的 retired 条目数，仅用于 init_data 只持 id-map 的场景；严格
    max+1/空洞校验必须跑 question_semantic_map.py --old-db。
    """
    plan = SemanticPlan(entries=list(entries))
    errors: list[str] = []
    if id_map is None:
        if entries:
            raise SemanticMapError("登记了语义映射条目时必须提供旧库 id-map（JSON 对象）")
        old_by_id: dict[int, str] = {}
    else:
        old_by_id = invert_id_map(id_map)
        if entries and not old_by_id:
            raise SemanticMapError("旧库 id-map 为空，无法校验语义映射（请确认导出文件）")
    old_q_keys = set(old_by_id.values())
    old_qkey_to_id = {q_key: old_id for old_id, q_key in old_by_id.items()}
    if ceiling is not None:
        if not isinstance(ceiling, int) or isinstance(ceiling, bool) or ceiling < 0:
            raise SemanticMapError(f"ceiling 必须是非负整数，实际 {ceiling!r}")
        retire_ceiling = ceiling
    else:
        absent_retire_count = sum(
            1 for e in entries if e.kind == "retire" and e.old_id not in old_by_id)
        retire_ceiling = max(old_by_id, default=0) + absent_retire_count
    new_by_key = _index_new_rows(new_rows)
    for e in entries:
        current = old_by_id.get(e.old_id)
        owner = old_qkey_to_id.get(e.old_q_key)
        if e.kind == "remap":
            assert e.new_q_key is not None
            if current is None:
                if owner is not None:
                    errors.append(
                        f"old_id={e.old_id}: 不在旧库；登记的 old_q_key={e.old_q_key} 是旧库现役 "
                        f"id={owner} 的 q_key，疑似 old_id 登记错误（请改为正确 old_id，或确认该题"
                        "已改题并同步 old_q_key/new_q_key）")
                else:
                    errors.append(
                        f"old_id={e.old_id}: 不在旧库；remap 只能沿用旧库中仍存在的题目 id"
                        "（旧库历史上已删除的 id 无法再继承，请改用 retired 并让新题使用新 id）")
            elif current == e.new_q_key:
                if owner is not None:
                    errors.append(
                        f"old_id={e.old_id}: 旧库已是 new_q_key={e.new_q_key}，但登记 old_q_key={e.old_q_key} "
                        f"属于旧库现役 id={owner}（old_q_key 与 old_id 不符）")
                elif e.new_q_key in new_by_key:
                    plan.already_applied_remaps.append(e.old_id)
                else:
                    errors.append(
                        f"old_id={e.old_id}: 旧库已是 new_q_key={e.new_q_key}，但新题库无此 q_key"
                        "（该题已再次改题或被删除：请更新映射条目或改为 retired）")
            elif current != e.old_q_key:
                owner_hint = f"（登记的 old_q_key 属于旧库 id={owner}）" if owner is not None else ""
                errors.append(
                    f"old_id={e.old_id}: 旧库 q_key={current} 与登记 old_q_key={e.old_q_key} "
                    f"不一致{owner_hint}（若已再次改题，请把 old_q_key 更新为当前旧库 q_key、"
                    "new_q_key 更新为新 q_key）")
            elif e.new_q_key not in new_by_key:
                errors.append(f"old_id={e.old_id}: new_q_key={e.new_q_key} 不在新题库")
            elif e.new_q_key in old_q_keys:
                errors.append(
                    f"old_id={e.old_id}: new_q_key={e.new_q_key} 已是旧库其他题目的 q_key，不能作为改题后的新身份")
            elif e.old_q_key in new_by_key:
                errors.append(
                    f"old_id={e.old_id}: 旧 q_key={e.old_q_key} 仍在新题库中；改题必须使旧 q_key 消失，否则旧 id 仍被旧题占用")
            else:
                plan.remap_by_qkey[e.new_q_key] = e.old_id
                plan.applied_remap_old_ids.append(e.old_id)
        else:
            if current is None:
                if owner is not None:
                    errors.append(
                        f"old_id={e.old_id}: 不在旧库；登记的 old_q_key={e.old_q_key} 是旧库现役 "
                        f"id={owner} 的 q_key，疑似 old_id 登记错误（请改为正确 old_id，或确认该题"
                        "已改题并同步 old_q_key/new_q_key）")
                elif e.old_id > retire_ceiling:
                    errors.append(
                        f"old_id={e.old_id}: 不在旧库且超过旧库历史上界 {retire_ceiling}，"
                        "疑似登记错误或漏登其他退休 id（严格上界以旧库 max(id) 与 sqlite_sequence 为准）")
                else:
                    plan.already_retired_old_ids.append(e.old_id)
                    plan.retired_ids.append(e.old_id)
            elif current != e.old_q_key:
                owner_hint = f"（登记的 old_q_key 属于旧库 id={owner}）" if owner is not None else ""
                errors.append(
                    f"old_id={e.old_id}: 旧库 q_key={current} 与登记 old_q_key={e.old_q_key} "
                    f"不一致{owner_hint}")
            elif e.old_q_key in new_by_key:
                errors.append(
                    f"old_id={e.old_id}: 旧题仍在新题库中，不能 retired；改题请登记 new_q_key 继承旧 id，删题请先从题库移除")
            else:
                plan.applied_retire_old_ids.append(e.old_id)
                plan.retired_ids.append(e.old_id)
    if errors:
        raise SemanticMapError("\n".join(errors))
    return plan


def load_new_rows(path: str | Path) -> list[dict]:
    """读 questions.json（generate_questions.py --json 产物）。"""
    p = Path(path)
    if not p.is_file():
        raise SemanticMapError(f"找不到题库文件: {p}")
    try:
        rows = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as e:
        raise SemanticMapError(f"题库文件无法解析: {p}: {e}") from e
    if not isinstance(rows, list):
        raise SemanticMapError(f"{p}: 顶层必须是数组")
    return rows


def _read_old_db(old_db: str | Path) -> tuple[dict[str, int], dict[int, dict], int]:
    """读取旧库：现算 q_key→id、id→元数据与历史上界（max(id) 与 sqlite_sequence 较大值）。"""
    p = Path(old_db)
    if not p.is_file():
        raise SemanticMapError(f"找不到旧库: {p}")
    try:
        conn = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
    except sqlite3.Error as e:
        raise SemanticMapError(f"无法打开旧库 {p}: {e}") from e
    try:
        rows = conn.execute("""
            SELECT q.id, t.title, t.author, q.q_type, q.stem, q.options, q.answer_index
            FROM questions q JOIN classical_text t ON q.text_id = t.id
        """).fetchall()
        max_id = conn.execute("SELECT COALESCE(MAX(id), 0) FROM questions").fetchone()[0] or 0
        seq = 0
        try:
            row = conn.execute(
                "SELECT seq FROM sqlite_sequence WHERE name='questions'").fetchone()
            if row is not None and isinstance(row[0], int):
                seq = row[0]
        except sqlite3.Error:
            seq = 0  # 老库可能没有 sqlite_sequence，回退到 max(questions.id)
    except sqlite3.Error as e:
        raise SemanticMapError(f"旧库查询失败 {p}: {e}") from e
    finally:
        conn.close()
    ceiling = max(int(max_id), seq)
    id_map: dict[str, int] = {}
    meta: dict[int, dict] = {}
    for qid, title, author, q_type, stem, options, ans_idx in rows:
        try:
            answer = json.loads(options)[ans_idx]
        except (TypeError, ValueError, IndexError) as e:
            raise SemanticMapError(f"旧库题目 id={qid} 的 options/answer_index 无法解析: {e}") from e
        q_key = compute_q_key(title, author or "", q_type, stem, answer)
        if q_key in id_map:
            raise SemanticMapError(f"旧库 q_key={q_key} 重复（id={id_map[q_key]} 与 {qid}）")
        id_map[q_key] = qid
        meta[qid] = {"title": title or "", "author": author or "", "q_key": q_key}
    return id_map, meta, ceiling


def old_db_to_id_map(old_db: str | Path) -> tuple[dict[str, int], dict[int, dict]]:
    """从旧内容库现算 q_key→id 与 id→题目元数据（与 export_question_id_map.py 同算法）。"""
    id_map, meta, _ceiling = _read_old_db(old_db)
    return id_map, meta


def validate_with_old_db(entries: list[SemanticEntry], old_db: str | Path,
                         new_rows: list[dict]) -> SemanticPlan:
    """带旧库的完整校验：除 build_semantic_plan 外，remap 必须同篇（标题+作者一致）。

    旧库历史上界取 max(questions.id) 与 sqlite_sequence.seq 的较大值；旧库已不存在的
    retired old_id 必须不超过该上界，且不得登记旧库现役题目的 q_key。
    """
    old_id_map, old_meta, ceiling = _read_old_db(old_db)
    plan = build_semantic_plan(entries, old_id_map, new_rows, ceiling=ceiling)
    new_by_key = _index_new_rows(new_rows)
    errors: list[str] = []
    for e in entries:
        if e.kind != "remap" or e.old_id not in old_meta or e.new_q_key not in new_by_key:
            continue
        old = old_meta[e.old_id]
        row = new_by_key[e.new_q_key]
        old_idn = (old["title"], old["author"])
        new_idn = (row.get("title", ""), row.get("author", ""))
        if old_idn != new_idn:
            errors.append(
                f"old_id={e.old_id}: remap 不能跨篇（旧题《{old_idn[0]}》{old_idn[1]} → "
                f"新题《{new_idn[0]}》{new_idn[1]}）；"
                "旧 review_items.text_id 仍按旧篇分组，跨篇请改为 retired 并让新题使用新 id")
    if errors:
        raise SemanticMapError("\n".join(errors))
    return plan


def format_plan_report(plan: SemanticPlan) -> list[str]:
    """把计划格式化为逐条可读摘要（供校验工具与 init_data.py 打印）。"""
    lines: list[str] = []
    for e in plan.entries:
        if e.kind == "remap":
            if e.old_id in plan.applied_remap_old_ids:
                lines.append(f"迁移 old_id={e.old_id} → 新题 q_key={e.new_q_key}（沿用旧 id）")
            else:
                lines.append(f"已生效 old_id={e.old_id} → 新题 q_key={e.new_q_key}")
        elif e.old_id in plan.applied_retire_old_ids:
            lines.append(f"退休 old_id={e.old_id}（不分配新题，旧 id 不复用）")
        else:
            lines.append(f"已退休 old_id={e.old_id}")
    return lines


def main() -> int:
    ap = argparse.ArgumentParser(description="校验 C′ 题目语义映射（question_semantic_map.json）")
    ap.add_argument("--semantic-map", default=str(SEMANTIC_MAP_PATH),
                    help=f"语义映射 JSON（默认 {SEMANTIC_MAP_PATH}）")
    ap.add_argument("--questions-json", default=str(DEFAULT_QUESTIONS_JSON),
                    help=f"新题库 questions.json（默认 {DEFAULT_QUESTIONS_JSON}）")
    ap.add_argument("--old-db", default="",
                    help="旧内容库路径；给出时现算旧 id 映射并校验 remap 同篇约束")
    ap.add_argument("--id-map", default="",
                    help=f"旧库 q_key→id 映射（无旧库时用；默认 {DEFAULT_ID_MAP}）")
    args = ap.parse_args()

    try:
        entries = load_semantic_map(args.semantic_map)
        new_rows = load_new_rows(args.questions_json)
        if args.old_db:
            plan = validate_with_old_db(entries, args.old_db, new_rows)
        else:
            id_map_path = args.id_map or (str(DEFAULT_ID_MAP) if DEFAULT_ID_MAP.is_file() else "")
            if entries and not id_map_path:
                raise SemanticMapError("登记了语义映射条目时必须提供 --old-db 或 --id-map")
            id_map = {}
            if id_map_path:
                try:
                    loaded_id_map = json.loads(Path(id_map_path).read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError) as e:
                    raise SemanticMapError(f"id-map 无法解析: {id_map_path}: {e}") from e
                if not isinstance(loaded_id_map, dict):
                    raise SemanticMapError(
                        f"id-map 必须是 JSON 对象（q_key → old_id）: {id_map_path}")
                id_map = loaded_id_map
            plan = build_semantic_plan(entries, id_map, new_rows)
    except SemanticMapError as e:
        for line in str(e).splitlines():
            print(f"FAIL: {line}", file=sys.stderr)
        return 1

    print(f"语义映射条目 {len(entries)} 条（迁移 {len(plan.applied_remap_old_ids)}、"
          f"已生效 {len(plan.already_applied_remaps)}、退休 {len(plan.applied_retire_old_ids)}、"
          f"已退休 {len(plan.already_retired_old_ids)}）")
    for line in format_plan_report(plan):
        print(f"  {line}")
    print("PASS: 语义映射校验通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
