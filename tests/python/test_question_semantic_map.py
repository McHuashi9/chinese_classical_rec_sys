#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""C′ 语义映射端到端测试：改题干后旧记录迁移（沿用 old_id）与退休（id 不复用）。

覆盖项：
1. 映射文件 schema / 字段校验：schema、old_id、q_key 格式、reason、互斥字段、重复项；
2. remap：改题干的新题沿用旧 id，旧 user.db 的 quiz_attempts/review_items 记录按
   question_id 自动指向新题；retire：旧 id 不进新库，App 悬空过滤隐藏复习条目而
   quiz_attempts 行保留；
3. 已生效条目幂等 + 退休条目计入尾部追加下界（旧库最大 id 低于退休 id 时，新题
   不会复用退休 id）；
4. 负向：非空映射缺 id-map、new_q_key 不存在、old_q_key 失配、旧题仍在题库时
   登记 remap/retire，目标库均保持不变；
5. 校验工具：--old-db 模式下 remap 跨篇被拒绝，同篇映射可通过。

用法（必须用仓库 venv；系统 python3 无 numpy）：
    venv/bin/python3 tests/python/test_question_semantic_map.py
全部库文件都在临时目录中生成，不触碰 build/data/ 与 flutter_app/assets/data/。
"""
import contextlib
import hashlib
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROJECT_SCRIPTS = ROOT / "scripts" / "project"
INIT_DATA_PY = PROJECT_SCRIPTS / "init_data.py"
EXPORT_MAP_PY = PROJECT_SCRIPTS / "export_question_id_map.py"
SEMANTIC_MAP_PY = PROJECT_SCRIPTS / "question_semantic_map.py"

sys.path.insert(0, str(PROJECT_SCRIPTS))
import generate_questions  # noqa: E402
import init_data  # noqa: E402
import question_semantic_map as qsm  # noqa: E402

ARTICLE_A = ("五柳先生传", "陶渊明")
ARTICLE_B = ("进学解", "韩愈")
ARTICLE_C = ("项羽本纪赞", "《史记》")
ARTICLE_D = ("答司马谏议书", "王安石")


@contextlib.contextmanager
def _cwd(path):
    old = os.getcwd()
    os.chdir(path)
    try:
        yield
    finally:
        os.chdir(old)


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _make_row(title, author, q_type, stem, answer, seq=0):
    options = [answer, answer + "（干扰甲）", answer + "（干扰乙）", answer + "（干扰丙）"]
    return {
        "title": title, "author": author, "q_type": q_type, "stem": stem,
        "options": options, "answer_index": 0,
        "explanation": f"正确答案：{answer}。", "difficulty": 0.5,
        "dims": "3,4,9", "seq": seq, "context": "", "mark_start": -1, "mark_len": 0,
        "q_key": generate_questions.compute_q_key(title, author, q_type, stem, answer),
    }


def _write_json(path: Path, obj) -> Path:
    path.write_text(json.dumps(obj, ensure_ascii=False), encoding="utf-8")
    return path


def _build_old_db(tmp_path: Path, rows):
    old_qjson = _write_json(tmp_path / "old_questions.json", rows)
    old_db = tmp_path / "old.db"
    with _cwd(tmp_path):
        ok = init_data.init_database(str(old_db), None, str(old_qjson))
    assert ok is True, "旧库基线构建失败"
    return old_db, old_qjson


def _old_rows():
    return [
        _make_row(*ARTICLE_A, "shici", "旧题干一", "旧答案一"),
        _make_row(*ARTICLE_B, "shici", "旧题干二", "旧答案二"),
        _make_row(*ARTICLE_C, "shici", "旧题干三", "旧答案三"),
    ]


def _export_map(tmp_path: Path, db_path: Path, name: str = "id_map.json"):
    out = tmp_path / name
    proc = subprocess.run(
        [sys.executable, str(EXPORT_MAP_PY), str(db_path), "-o", str(out)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")
    assert proc.returncode == 0, f"导出 id-map 失败:\n{proc.stdout}\n{proc.stderr}"
    return out, json.loads(out.read_text(encoding="utf-8"))


def _run_init(tmp_path: Path, db_path: Path, qjson: Path, id_map: Path | None = None,
              semantic_map: Path | None = None):
    cmd = [sys.executable, str(INIT_DATA_PY), "--db", str(db_path),
           "--questions-json", str(qjson)]
    if id_map is not None:
        cmd += ["--id-map", str(id_map)]
    if semantic_map is not None:
        cmd += ["--semantic-map", str(semantic_map)]
    return subprocess.run(cmd, cwd=str(tmp_path), capture_output=True, text=True,
                          encoding="utf-8")


def _questions(db_path: Path):
    conn = sqlite3.connect(str(db_path))
    try:
        return conn.execute(
            "SELECT id, q_key, stem, text_id FROM questions ORDER BY id").fetchall()
    finally:
        conn.close()


def _text_id(db_path: Path, title: str, author: str) -> int:
    conn = sqlite3.connect(str(db_path))
    try:
        row = conn.execute(
            "SELECT id FROM classical_text WHERE title=? AND author=?",
            (title, author)).fetchone()
    finally:
        conn.close()
    assert row is not None, f"找不到文章 {title}（{author}）"
    return row[0]


def test_load_semantic_map_validation(tmp_path):
    """格式/字段校验：空 map 合法；错误字段逐项报错。"""
    good = _write_json(tmp_path / "good.json", {"schema": 1, "entries": []})
    assert qsm.load_semantic_map(good) == []

    k1, k2 = "0" * 16, "1" * 16
    cases = [
        ({"schema": 2, "entries": []}, "schema 必须为 1"),
        ({"schema": 1, "entries": [{"old_id": 1, "old_q_key": k1, "new_q_key": k2}]},
         "reason 必须是非空说明"),
        ({"schema": 1, "entries": [{"old_id": 1, "old_q_key": k1, "reason": "x"}]},
         "必须给出 new_q_key 或 retired"),
        ({"schema": 1, "entries": [{"old_id": 1, "old_q_key": k1, "new_q_key": k2,
                                  "retired": True, "reason": "x"}]}, "二者只能取其一"),
        ({"schema": 1, "entries": [{"old_id": 1, "old_q_key": k1, "new_q_key": k1,
                                  "reason": "x"}]}, "old_q_key 与 new_q_key 相同"),
        ({"schema": 1, "entries": [
            {"old_id": 1, "old_q_key": k1, "new_q_key": k2, "reason": "x"},
            {"old_id": 1, "old_q_key": k2, "retired": True, "reason": "y"}
        ]}, "old_id=1 重复"),
        ({"schema": 1, "entries": [
            {"old_id": 1, "old_q_key": k1, "new_q_key": k2, "reason": "x"},
            {"old_id": 2, "old_q_key": k2, "new_q_key": k2, "reason": "y"}
        ]}, "new_q_key=1111"),
        ({"schema": 1, "entries": [{"old_id": 0, "old_q_key": k1, "retired": True,
                                  "reason": "x"}]}, "old_id 必须是正整数"),
    ]
    for idx, (payload, needle) in enumerate(cases):
        path = _write_json(tmp_path / f"bad_{idx}.json", payload)
        try:
            qsm.load_semantic_map(path)
        except qsm.SemanticMapError as e:
            assert needle in str(e), f"case {idx}: {needle!r} not in {str(e)!r}"
        else:
            raise AssertionError(f"case {idx}: 非法映射应报错")

    # 仓库默认映射文件必须可加载
    assert isinstance(qsm.load_semantic_map(qsm.SEMANTIC_MAP_PATH), list)


def test_remap_retire_and_user_record_resolution(tmp_path):
    """remap 沿用旧 id、retire 不被复用；旧 user.db 记录按 question_id 的实际去向。"""
    old_rows = _old_rows()
    old_k = [r["q_key"] for r in old_rows]
    old_db, _ = _build_old_db(tmp_path, old_rows)
    id_map_path, id_map = _export_map(tmp_path, old_db)
    assert id_map == {old_k[0]: 1, old_k[1]: 2, old_k[2]: 3}, id_map

    # 新题库：q1 改题干（remap）、q2 不变（自动认领 id=2）、q3 删除（retire）
    q1_new = _make_row(*ARTICLE_A, "shici", "新题干一", "旧答案一")
    q2_same = old_rows[1]
    new_k = [q1_new["q_key"], q2_same["q_key"]]
    assert new_k[0] != old_k[0]
    new_qjson = _write_json(tmp_path / "new_questions.json", [q1_new, q2_same])
    semantic_path = _write_json(tmp_path / "semantic_map.json", {
        "schema": 1,
        "entries": [
            {"old_id": 1, "old_q_key": old_k[0], "new_q_key": new_k[0],
             "reason": "修正题干歧义，仍为同一题"},
            {"old_id": 3, "old_q_key": old_k[2], "retired": True,
             "reason": "题目事实错误，删除"},
        ],
    })

    # 校验工具预检（旧库）：同篇 remap + retire 应通过
    check = subprocess.run(
        [sys.executable, str(SEMANTIC_MAP_PY), "--semantic-map", str(semantic_path),
         "--questions-json", str(new_qjson), "--old-db", str(old_db)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")
    assert check.returncode == 0, f"映射预检失败:\n{check.stdout}\n{check.stderr}"
    assert "迁移 old_id=1" in check.stdout and "退休 old_id=3" in check.stdout, check.stdout

    # 校验工具也可用自动 id-map 做同口径预检（无旧库时不校验同篇）
    check_idmap = subprocess.run(
        [sys.executable, str(SEMANTIC_MAP_PY), "--semantic-map", str(semantic_path),
         "--questions-json", str(new_qjson), "--id-map", str(id_map_path)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")
    assert check_idmap.returncode == 0, f"id-map 预检失败:\n{check_idmap.stdout}\n{check_idmap.stderr}"

    # 重建 #1：新库只有 id 1、2（旧 id 3 退休；旧库最大 id=3 但新库无新题）
    new_db = tmp_path / "new.db"
    proc = _run_init(tmp_path, new_db, new_qjson, id_map_path, semantic_path)
    assert proc.returncode == 0, f"重建 #1 失败:\n{proc.stdout}\n{proc.stderr}"
    assert "语义映射条目 2 条" in proc.stdout, proc.stdout
    rows = _questions(new_db)
    assert [(r[0], r[1]) for r in rows] == [(1, new_k[0]), (2, new_k[1])], rows
    assert rows[0][2] == "新题干一", "old_id=1 应指向改题后的新题"

    # 序列应记录退休 id：id 3 不大于当前最大 id，但后续重建仍不得复用
    conn = sqlite3.connect(str(new_db))
    seq = conn.execute("SELECT seq FROM sqlite_sequence WHERE name='questions'").fetchone()[0]
    conn.close()
    assert seq == 3, f"sqlite_sequence 应含退休 id 3，实际 {seq}"

    # 用户库去向：question_id=1 的记录自动指向新题；question_id=3 保留但被悬空过滤
    text_a = _text_id(new_db, *ARTICLE_A)
    text_c = _text_id(new_db, *ARTICLE_C)
    user_db = tmp_path / "user.db"
    uconn = sqlite3.connect(str(user_db))
    uconn.executescript("""
        CREATE TABLE review_items (
            user_id INTEGER NOT NULL, question_id INTEGER NOT NULL, text_id INTEGER NOT NULL,
            correct_streak INTEGER DEFAULT 0, wrong_count INTEGER DEFAULT 0,
            next_review_at INTEGER DEFAULT 0, PRIMARY KEY (user_id, question_id));
        CREATE TABLE quiz_attempts (
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            question_id INTEGER NOT NULL, text_id INTEGER NOT NULL, correct INTEGER DEFAULT 0,
            is_review INTEGER DEFAULT 0, is_init INTEGER DEFAULT 0,
            answered_at INTEGER DEFAULT 0);
    """)
    uconn.execute("INSERT INTO review_items VALUES (1, 1, ?, 0, 2, 100)", (text_a,))
    uconn.execute("INSERT INTO review_items VALUES (1, 3, ?, 0, 1, 100)", (text_c,))
    uconn.execute("INSERT INTO quiz_attempts(user_id, question_id, text_id) VALUES (1, 1, ?)",
                  (text_a,))
    uconn.execute("INSERT INTO quiz_attempts(user_id, question_id, text_id) VALUES (1, 3, ?)",
                  (text_c,))
    uconn.commit()
    uconn.execute("ATTACH DATABASE ? AS content", (str(new_db),))
    # App 复习查询的悬空过滤：question_id IN (SELECT id FROM questions)
    active = [r[0] for r in uconn.execute(
        "SELECT question_id FROM review_items WHERE user_id=1 "
        "AND question_id IN (SELECT id FROM content.questions) ORDER BY question_id")]
    assert active == [1], f"仅 remap 的 id=1 应留在复习队列，实际 {active}"
    # 旧 id=1 的作答记录阻止新题再次出现在“未答”池（迁移后不重复考）
    unanswered = [r[0] for r in uconn.execute(
        "SELECT id FROM content.questions WHERE text_id=? AND id NOT IN "
        "(SELECT question_id FROM quiz_attempts WHERE text_id=? AND user_id=1)",
        (text_a, text_a))]
    assert unanswered == [], f"remap 后旧作答应视作已答，实际未答 {unanswered}"
    # 退休 id=3 的用户库行原样保留，只是内容库无对应题目
    assert uconn.execute("SELECT COUNT(*) FROM review_items WHERE question_id=3").fetchone()[0] == 1
    assert uconn.execute("SELECT COUNT(*) FROM quiz_attempts WHERE question_id=3").fetchone()[0] == 1
    assert uconn.execute("SELECT COUNT(*) FROM content.questions WHERE id=3").fetchone()[0] == 0
    uconn.close()

    # 重建 #2：旧库（new_db）最大 id=2，退休 id=3 仍高于它；新增题必须拿 id=4 而非复用 3
    id_map2_path, id_map2 = _export_map(tmp_path, new_db, "id_map2.json")
    assert id_map2 == {new_k[0]: 1, new_k[1]: 2}, id_map2
    q4_new = _make_row(*ARTICLE_B, "shici", "全新题干四", "新答案四")
    new_rows2 = [q1_new, q2_same, q4_new]
    new_qjson2 = _write_json(tmp_path / "new_questions2.json", new_rows2)
    new_db2 = tmp_path / "new2.db"
    proc2 = _run_init(tmp_path, new_db2, new_qjson2, id_map2_path, semantic_path)
    assert proc2.returncode == 0, f"重建 #2 失败:\n{proc2.stdout}\n{proc2.stderr}"
    rows2 = _questions(new_db2)
    ids2 = {r[0]: r[1] for r in rows2}
    assert ids2 == {1: new_k[0], 2: new_k[1], 4: q4_new["q_key"]}, rows2
    assert 3 not in ids2, "退休 id=3 不得被新增题复用"


def test_init_rejects_bad_maps_without_touching_target(tmp_path):
    """负向：非空映射缺 id-map、new_q_key/old_q_key 不符、旧题仍在库；目标库不变。"""
    old_rows = _old_rows()
    old_k = [r["q_key"] for r in old_rows]
    old_db, _ = _build_old_db(tmp_path, old_rows)
    id_map_path, _ = _export_map(tmp_path, old_db)
    q1_new = _make_row(*ARTICLE_A, "shici", "新题干一", "旧答案一")
    new_qjson = _write_json(tmp_path / "new_questions.json", [q1_new, old_rows[1]])
    target = tmp_path / "target.db"
    target.write_bytes(b"sentinel-content-db")
    before = _sha256(target)

    def _run(payload, use_id_map=True, semantic_path=None):
        path = semantic_path or _write_json(tmp_path / "map.json", payload)
        proc = _run_init(tmp_path, target, new_qjson,
                         id_map_path if use_id_map else None, path)
        assert proc.returncode == 1, f"应失败:\n{proc.stdout}\n{proc.stderr}"
        assert _sha256(target) == before, "失败后目标库应逐字节不变"
        assert not Path(str(target) + ".tmp").exists(), "失败后不应残留 .tmp"
        return proc

    # 1) 非空映射缺少 --id-map
    proc = _run({"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "retired": True, "reason": "删题"}]},
        use_id_map=False)
    assert "必须同时提供 --id-map" in proc.stdout, proc.stdout

    # 2) new_q_key 不在新题库
    proc = _run({"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "new_q_key": "f" * 16, "reason": "改题"}]})
    assert "不在新题库" in proc.stdout, proc.stdout

    # 3) old_q_key 与旧库失配
    proc = _run({"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": "e" * 16, "new_q_key": q1_new["q_key"],
         "reason": "改题"}]})
    assert "与登记 old_q_key" in proc.stdout, proc.stdout

    # 3b) 已退休条目错登超大 old_id：不能悄悄把尾部 id 下界顶到该值
    proc = _run({"schema": 1, "entries": [
        {"old_id": 999999, "old_q_key": old_k[2], "retired": True, "reason": "删题"}]})
    assert "疑似登记错误" in proc.stdout, proc.stdout

    # 4) 旧题仍在新题库时 remap：旧 q_key 仍被旧题占用
    both_qjson = _write_json(tmp_path / "both.json", [old_rows[0], q1_new])
    map_path = _write_json(tmp_path / "remap_still.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "new_q_key": q1_new["q_key"],
         "reason": "改题"}]})
    proc = subprocess.run(
        [sys.executable, str(INIT_DATA_PY), "--db", str(target),
         "--questions-json", str(both_qjson), "--id-map", str(id_map_path)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")
    assert proc.returncode == 0, "无语义映射时旧题+新题共存不应被拦截"
    target.write_bytes(b"sentinel-content-db")
    proc = subprocess.run(
        [sys.executable, str(INIT_DATA_PY), "--db", str(target),
         "--questions-json", str(both_qjson), "--id-map", str(id_map_path),
         "--semantic-map", str(map_path)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")
    assert proc.returncode == 1, f"旧题仍存在时 remap 应失败:\n{proc.stdout}\n{proc.stderr}"
    assert "仍在新题库中" in proc.stdout, proc.stdout
    assert _sha256(target) == before

    # 5) 旧题仍在新题库时 retire
    keep_qjson = _write_json(tmp_path / "keep.json", [q1_new, old_rows[1], old_rows[2]])
    retire_path = _write_json(tmp_path / "retire_still.json", {"schema": 1, "entries": [
        {"old_id": 3, "old_q_key": old_k[2], "retired": True, "reason": "删题"}]})
    proc = _run_init(tmp_path, target, keep_qjson, id_map_path, retire_path)
    assert proc.returncode == 1, proc.stdout + proc.stderr
    assert "不能 retired" in proc.stdout, proc.stdout
    assert _sha256(target) == before

    # 6) schema 非法：建库前即失败，目标库不变
    bad_schema = _write_json(tmp_path / "bad_schema.json", {"schema": 2, "entries": []})
    proc = _run_init(tmp_path, target, new_qjson, id_map_path, bad_schema)
    assert proc.returncode == 1 and "schema 必须为 1" in proc.stdout
    assert _sha256(target) == before

    # 7) 空映射文件等价于未登记：正常重建
    empty_map = _write_json(tmp_path / "empty.json", {"schema": 1, "entries": []})
    ok_db = tmp_path / "ok.db"
    proc = _run_init(tmp_path, ok_db, new_qjson, id_map_path, empty_map)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "语义映射条目" not in proc.stdout, proc.stdout


def test_check_tool_rejects_cross_article_remap(tmp_path):
    """--old-db 校验：remap 跨篇被拒绝（旧 review_items.text_id 按篇分组会失配）。"""
    old_rows = _old_rows()
    old_db, _ = _build_old_db(tmp_path, old_rows)
    moved = _make_row(*ARTICLE_D, "shici", "新题干跨篇", "旧答案一")
    new_qjson = _write_json(tmp_path / "new_questions.json", [moved, old_rows[1]])
    map_path = _write_json(tmp_path / "semantic_map.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_rows[0]["q_key"],
         "new_q_key": moved["q_key"], "reason": "跨篇改题"}]})
    proc = subprocess.run(
        [sys.executable, str(SEMANTIC_MAP_PY), "--semantic-map", str(map_path),
         "--questions-json", str(new_qjson), "--old-db", str(old_db)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")
    assert proc.returncode == 1, f"跨篇 remap 应被拒绝:\n{proc.stdout}\n{proc.stderr}"
    assert "不能跨篇" in proc.stderr, proc.stderr


def main() -> int:
    tests = [
        test_load_semantic_map_validation,
        test_remap_retire_and_user_record_resolution,
        test_init_rejects_bad_maps_without_touching_target,
        test_check_tool_rejects_cross_article_remap,
    ]
    failures = []
    with tempfile.TemporaryDirectory(prefix="semantic_map_") as td:
        base = Path(td)
        for test in tests:
            case_dir = base / test.__name__
            case_dir.mkdir()
            try:
                test(case_dir)
            except AssertionError as e:
                failures.append(test.__name__)
                print(f"FAIL {test.__name__}: {e}", file=sys.stderr)
            else:
                print(f"PASS {test.__name__}")
    if failures:
        joined = ", ".join(failures)
        print(f"FAILED: {joined}", file=sys.stderr)
        return 1
    print("ALL PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
