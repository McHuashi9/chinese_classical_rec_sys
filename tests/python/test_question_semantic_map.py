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
5. 校验工具：--old-db 模式下 remap 跨篇被拒绝，同篇映射可通过；
6. 旧库预检边界：旧库空洞登记现役 q_key、超过 max(id)/sqlite_sequence 上界、
   sqlite_sequence 缺失回退、合法退休与错登退休混合、空洞+未知 q_key 的已知限制；
7. 同题二次改题、remap→retire 转换、高 id 退休后旧库 max 降低仍幂等；
8. --id-map 非对象/空对象报错、运行期 title/author 失配回滚、目标库逐字节不变。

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


def _db_exec(db_path: Path, sql: str, params=()) -> None:
    conn = sqlite3.connect(str(db_path))
    try:
        conn.execute(sql, params)
        conn.commit()
    finally:
        conn.close()


def _build_old_db_no_sequence(tmp_path: Path, rows_with_ids):
    """无 AUTOINCREMENT 的旧库（没有 sqlite_sequence 表），用于测历史上界回退 max(id)。"""
    db = tmp_path / "old_noseq.db"
    conn = sqlite3.connect(str(db))
    try:
        conn.executescript("""
            CREATE TABLE classical_text (id INTEGER PRIMARY KEY, title TEXT, author TEXT);
            CREATE TABLE questions (
                id INTEGER PRIMARY KEY, text_id INTEGER NOT NULL, q_type TEXT NOT NULL,
                stem TEXT NOT NULL, options TEXT NOT NULL, answer_index INTEGER NOT NULL);
        """)
        text_ids = {}
        for qid, row in rows_with_ids:
            key = (row["title"], row["author"])
            if key not in text_ids:
                tid = len(text_ids) + 1
                text_ids[key] = tid
                conn.execute("INSERT INTO classical_text(id,title,author) VALUES (?,?,?)",
                             (tid, row["title"], row["author"]))
            conn.execute(
                "INSERT INTO questions(id,text_id,q_type,stem,options,answer_index) "
                "VALUES (?,?,?,?,?,?)",
                (qid, text_ids[key], row["q_type"], row["stem"],
                 json.dumps(row["options"], ensure_ascii=False), row["answer_index"]))
        conn.commit()
    finally:
        conn.close()
    return db


def _run_check(tmp_path: Path, old_db: Path, qjson: Path, map_path: Path):
    return subprocess.run(
        [sys.executable, str(SEMANTIC_MAP_PY), "--semantic-map", str(map_path),
         "--questions-json", str(qjson), "--old-db", str(old_db)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")


def _run_check_id_map(tmp_path: Path, id_map_path: Path, qjson: Path, map_path: Path):
    return subprocess.run(
        [sys.executable, str(SEMANTIC_MAP_PY), "--semantic-map", str(map_path),
         "--questions-json", str(qjson), "--id-map", str(id_map_path)],
        cwd=str(tmp_path), capture_output=True, text=True, encoding="utf-8")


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
    assert "--old-db 预检为准" in proc.stdout, "init_data 应提示严格校验以旧库预检为准"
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
    assert "已生效 old_id=1" in proc2.stdout and "已退休 old_id=3" in proc2.stdout, proc2.stdout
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
        {"old_id": 999999, "old_q_key": "0" * 16, "retired": True, "reason": "删题"}]})
    assert "疑似登记错误" in proc.stdout, proc.stdout

    # 3c) 空洞 old_id 配现役 q_key：说明 q_key 现属哪个 old_id，不能静默按已退休处理
    proc = _run({"schema": 1, "entries": [
        {"old_id": 417, "old_q_key": old_k[0], "retired": True, "reason": "删题"}]})
    assert "现役 id=1" in proc.stdout, proc.stdout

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


def test_old_db_retired_boundaries(tmp_path):
    """--old-db 预检：空洞/越界/现役 q_key、sqlite_sequence 高水位与合法+错登混合。"""
    old_rows = _old_rows()
    old_k = [r["q_key"] for r in old_rows]
    old_db, _ = _build_old_db(tmp_path, old_rows)
    # 删除最高 id=3，模拟旧库 max 降低但 sqlite_sequence 保留历史高水位 3
    _db_exec(old_db, "DELETE FROM questions WHERE id=3")
    qjson = _write_json(tmp_path / "new.json", [old_rows[0], old_rows[1]])

    def check(payload, name):
        map_path = _write_json(tmp_path / f"{name}.json", {"schema": 1, "entries": payload})
        return _run_check(tmp_path, old_db, qjson, map_path)

    # 1) 空洞 id=3 配现役 q_key（属于 id=1）→ 拒绝并指出归属
    proc = check([{"old_id": 3, "old_q_key": old_k[0], "retired": True, "reason": "x"}], "live")
    assert proc.returncode == 1 and "现役 id=1" in proc.stderr, proc.stderr

    # 2) 空洞 id=3 配从未出现的 q_key，且 id=3 <= sqlite_sequence(3) → 已知限制：放行
    proc = check([{"old_id": 3, "old_q_key": "0" * 16, "retired": True, "reason": "x"}], "hole_ok")
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "已退休 old_id=3" in proc.stdout, proc.stdout

    # 3) 当前 max(id)=2、sqlite_sequence=3 → id=4 越界（max+1）
    proc = check([{"old_id": 4, "old_q_key": "0" * 16, "retired": True, "reason": "x"}], "over")
    assert proc.returncode == 1 and "超过旧库历史上界 3" in proc.stderr, proc.stderr

    # 4) 提高 sqlite_sequence 到 5：id=5 合法、id=6 越界（证明上界按 seq 而非 max id）
    _db_exec(old_db, "UPDATE sqlite_sequence SET seq=5 WHERE name='questions'")
    proc = check([{"old_id": 5, "old_q_key": "0" * 16, "retired": True, "reason": "x"}], "seq5")
    assert proc.returncode == 0 and "已退休 old_id=5" in proc.stdout, proc.stdout + proc.stderr
    proc = check([{"old_id": 6, "old_q_key": "0" * 16, "retired": True, "reason": "x"}], "seq6")
    assert proc.returncode == 1 and "超过旧库历史上界 5" in proc.stderr, proc.stderr

    # 5) 合法退休与错登退休混合：坏条目全部报错，合法 old_id=3 不被误报
    proc = check([
        {"old_id": 3, "old_q_key": old_k[2], "retired": True, "reason": "合法删题"},
        {"old_id": 417, "old_q_key": old_k[0], "retired": True, "reason": "错登空洞+现役"},
        {"old_id": 6, "old_q_key": "0" * 16, "retired": True, "reason": "错登越界"},
    ], "mixed")
    assert proc.returncode == 1, proc.stdout + proc.stderr
    assert "old_id=417" in proc.stderr and "现役 id=1" in proc.stderr, proc.stderr
    assert "old_id=6" in proc.stderr and "超过旧库历史上界 5" in proc.stderr, proc.stderr
    assert "old_id=3:" not in proc.stderr, proc.stderr

    # 6) remap 的 old_id 不在旧库且 q_key 属于现役题：同样给出归属错误
    q_new = _make_row(*ARTICLE_B, "shici", "空洞 remap 新题", "新答案")
    qjson_remap = _write_json(tmp_path / "new_remap.json", [q_new, old_rows[1]])
    map_path = _write_json(tmp_path / "remap_live.json", {"schema": 1, "entries": [
        {"old_id": 3, "old_q_key": old_k[0], "new_q_key": q_new["q_key"], "reason": "x"}]})
    proc = _run_check(tmp_path, old_db, qjson_remap, map_path)
    assert proc.returncode == 1 and "现役 id=1" in proc.stderr, proc.stderr

    # 7) 已生效分支也拒绝错配：旧库 id=1 已是 old_k[0]，但登记 old_q_key 属现役 id=2
    map_bad_old = _write_json(tmp_path / "bad_old_for_applied.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[1], "new_q_key": old_k[0], "reason": "错配 old_q_key"}]})
    proc = _run_check(tmp_path, old_db, qjson, map_bad_old)
    assert proc.returncode == 1 and "现役 id=2" in proc.stderr, proc.stderr


def test_old_db_ceiling_fallback_without_sqlite_sequence(tmp_path):
    """旧库没有 sqlite_sequence 时，历史上界回退到 max(questions.id)。"""
    rows = _old_rows()[:2]
    old_db = _build_old_db_no_sequence(tmp_path, [(1, rows[0]), (2, rows[1])])
    conn = sqlite3.connect(str(old_db))
    assert conn.execute(
        "SELECT COUNT(*) FROM sqlite_master WHERE name='sqlite_sequence'").fetchone()[0] == 0
    conn.close()
    qjson = _write_json(tmp_path / "new.json", [rows[0]])
    map_path = _write_json(tmp_path / "retire3.json", {"schema": 1, "entries": [
        {"old_id": 3, "old_q_key": "0" * 16, "retired": True, "reason": "删题"}]})
    proc = _run_check(tmp_path, old_db, qjson, map_path)
    assert proc.returncode == 1 and "超过旧库历史上界 2" in proc.stderr, proc.stderr


def test_same_question_second_edit_and_remap_to_retire(tmp_path):
    """同一题二次改题（更新 old/new）与 remap→retire 转换；过期/失配映射明确报错。"""
    old_rows = _old_rows()
    old_k = [r["q_key"] for r in old_rows]
    old_db, _ = _build_old_db(tmp_path, old_rows)
    id_map1_path, _ = _export_map(tmp_path, old_db, "id_map1.json")

    q1a = _make_row(*ARTICLE_A, "shici", "改题干一", "旧答案一")
    k2 = q1a["q_key"]
    new1 = _write_json(tmp_path / "new1.json", [q1a, old_rows[1], old_rows[2]])
    map1 = _write_json(tmp_path / "map1.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "new_q_key": k2, "reason": "第一次改题"}]})
    proc = _run_check(tmp_path, old_db, new1, map1)
    assert proc.returncode == 0 and "迁移 old_id=1" in proc.stdout, proc.stdout + proc.stderr
    db1 = tmp_path / "db1.db"
    proc = _run_init(tmp_path, db1, new1, id_map1_path, map1)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert _questions(db1)[0][1] == k2
    id_map2_path, id_map2 = _export_map(tmp_path, db1, "id_map2.json")
    assert id_map2[k2] == 1, id_map2

    # 同题再次改题：K2 → K3
    q1b = _make_row(*ARTICLE_A, "shici", "改题干二", "旧答案一")
    k3 = q1b["q_key"]
    new2 = _write_json(tmp_path / "new2.json", [q1b, old_rows[1], old_rows[2]])

    # 映射未更新：旧库已是 K2，但新题库已无 K2
    proc = _run_check(tmp_path, db1, new2, map1)
    assert proc.returncode == 1 and "旧库已是 new_q_key" in proc.stderr, proc.stderr
    # 只更新 new_q_key、未更新 old_q_key：登记 old_q_key 与旧库失配
    stale = _write_json(tmp_path / "map_stale.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "new_q_key": k3, "reason": "漏改 old_q_key"}]})
    proc = _run_check(tmp_path, db1, new2, stale)
    assert proc.returncode == 1 and "不一致" in proc.stderr, proc.stderr
    assert f"旧库 q_key={k2}" in proc.stderr, proc.stderr

    # 更新 old_q_key=K2、new_q_key=K3 后生效，新题仍沿用 id=1
    map2 = _write_json(tmp_path / "map2.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": k2, "new_q_key": k3, "reason": "第二次改题"}]})
    proc = _run_check(tmp_path, db1, new2, map2)
    assert proc.returncode == 0 and "迁移 old_id=1" in proc.stdout, proc.stdout + proc.stderr
    db2 = tmp_path / "db2.db"
    proc = _run_init(tmp_path, db2, new2, id_map2_path, map2)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert _questions(db2)[0][1] == k3

    # remap→retire：删掉该题，登记 old_id=1 old_q_key=K3 retired
    id_map3_path, _ = _export_map(tmp_path, db2, "id_map3.json")
    new3 = _write_json(tmp_path / "new3.json", [old_rows[1], old_rows[2]])
    stale_remap = _write_json(tmp_path / "map_stale_remap.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": k2, "new_q_key": k3, "reason": "旧映射"}]})
    proc = _run_check(tmp_path, db2, new3, stale_remap)
    assert proc.returncode == 1 and "旧库已是 new_q_key" in proc.stderr, proc.stderr
    map3 = _write_json(tmp_path / "map3.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": k3, "retired": True, "reason": "删题转退休"}]})
    proc = _run_check(tmp_path, db2, new3, map3)
    assert proc.returncode == 0 and "退休 old_id=1" in proc.stdout, proc.stdout + proc.stderr
    db3 = tmp_path / "db3.db"
    proc = _run_init(tmp_path, db3, new3, id_map3_path, map3)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    ids3 = {r[0]: r[1] for r in _questions(db3)}
    assert ids3 == {2: old_k[1], 3: old_k[2]}, ids3
    # 退休后再次预检：旧库无 id=1、q_key=K3 不在现役，幂等通过
    proc = _run_check(tmp_path, db3, new3, map3)
    assert proc.returncode == 0 and "已退休 old_id=1" in proc.stdout, proc.stdout + proc.stderr


def test_high_id_retire_idempotent_preflight(tmp_path):
    """高 id 退休后旧库 max 降低：sqlite_sequence 保留历史高水位，--old-db 预检仍幂等通过。"""
    old_rows = _old_rows()
    old_k = [r["q_key"] for r in old_rows]
    old_db, _ = _build_old_db(tmp_path, old_rows)
    id_map_path, _ = _export_map(tmp_path, old_db, "id_map1.json")
    new_qjson = _write_json(tmp_path / "new.json", [old_rows[0], old_rows[1]])
    map_path = _write_json(tmp_path / "retire3.json", {"schema": 1, "entries": [
        {"old_id": 3, "old_q_key": old_k[2], "retired": True, "reason": "删除高 id 题"}]})
    proc = _run_check(tmp_path, old_db, new_qjson, map_path)
    assert proc.returncode == 0 and "退休 old_id=3" in proc.stdout, proc.stdout + proc.stderr
    new_db = tmp_path / "new.db"
    proc = _run_init(tmp_path, new_db, new_qjson, id_map_path, map_path)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    conn = sqlite3.connect(str(new_db))
    assert conn.execute("SELECT COALESCE(MAX(id),0) FROM questions").fetchone()[0] == 2
    assert conn.execute(
        "SELECT seq FROM sqlite_sequence WHERE name='questions'").fetchone()[0] == 3
    conn.close()
    # 旧库 max id 降到 2，但 sqlite_sequence=3 → 上界=3，已退休 id=3 幂等通过
    proc = _run_check(tmp_path, new_db, new_qjson, map_path)
    assert proc.returncode == 0 and "已退休 old_id=3" in proc.stdout, proc.stdout + proc.stderr
    # 若旧库丢失历史高水位（seq 被改回 2），严格上界拒绝 id=3：证明 seq 是合法退休判据
    _db_exec(new_db, "UPDATE sqlite_sequence SET seq=2 WHERE name='questions'")
    proc = _run_check(tmp_path, new_db, new_qjson, map_path)
    assert proc.returncode == 1 and "超过旧库历史上界 2" in proc.stderr, proc.stderr


def test_init_id_map_type_and_runtime_rollback(tmp_path):
    """--id-map 非对象/空对象报错；映射目标 title/author 失配时回滚，目标库逐字节不变。"""
    old_rows = _old_rows()
    old_k = [r["q_key"] for r in old_rows]
    old_db, _ = _build_old_db(tmp_path, old_rows)
    id_map_path, _ = _export_map(tmp_path, old_db)
    q1_new = _make_row(*ARTICLE_A, "shici", "新题干一", "旧答案一")
    new_qjson = _write_json(tmp_path / "new.json", [q1_new, old_rows[1]])
    target = tmp_path / "target.db"
    target.write_bytes(b"sentinel-content-db")
    before = _sha256(target)

    def run_init(qjson, id_map_file=None, semantic_file=None):
        return _run_init(tmp_path, target, qjson, id_map_file, semantic_file)

    # 1) --id-map 为 JSON 数组 / null：CLI 必须报错，目标库不变
    for name, payload in (("list", []), ("null", None)):
        bad_map = _write_json(tmp_path / f"{name}_map.json", payload)
        proc = run_init(new_qjson, bad_map)
        assert proc.returncode == 1, proc.stdout + proc.stderr
        assert "id-map 必须是 JSON 对象" in proc.stdout, proc.stdout
        assert _sha256(target) == before and not Path(str(target) + ".tmp").exists()

    # 2) 空对象 id-map + 非空语义映射：必须报错且目标库不变
    empty_obj = _write_json(tmp_path / "empty_obj.json", {})
    map_retire = _write_json(tmp_path / "retire.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "retired": True, "reason": "x"}]})
    proc = run_init(new_qjson, empty_obj, map_retire)
    assert proc.returncode == 1 and "必须同时提供 --id-map" in proc.stdout, proc.stdout
    assert _sha256(target) == before

    # 直接 API 传 list 同样失败
    with _cwd(tmp_path):
        ok = init_data.init_database(str(target), [], str(new_qjson))
    assert ok is False and _sha256(target) == before

    # 3) 映射目标 new_q_key 命中旧库其他题目的 q_key：冲突拒绝且目标库不变
    map_hit_old = _write_json(tmp_path / "hit_old.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "new_q_key": old_k[1], "reason": "撞旧 q_key"}]})
    proc = run_init(new_qjson, id_map_path, map_hit_old)
    assert proc.returncode == 1 and "已是旧库其他题目的 q_key" in proc.stdout, proc.stdout
    assert _sha256(target) == before

    # 4) 运行期 title/author 失配：映射目标题无法入库 → 回滚，目标库不变
    orphan = _make_row("不存在篇目XYZ", "某作者", "shici", "失配题干", "失配答案")
    orphan_qjson = _write_json(tmp_path / "orphan.json", [orphan, old_rows[1]])
    map_orphan = _write_json(tmp_path / "orphan_map.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": old_k[0], "new_q_key": orphan["q_key"], "reason": "失配"}]})
    proc = run_init(orphan_qjson, id_map_path, map_orphan)
    assert proc.returncode == 1, proc.stdout + proc.stderr
    assert "语义映射目标题未入库" in proc.stdout, proc.stdout
    assert _sha256(target) == before and not Path(str(target) + ".tmp").exists()


def test_check_tool_id_map_type_errors(tmp_path):
    """question_semantic_map.py --id-map：数组/null/字符串/空对象均报错。"""
    old_rows = _old_rows()
    qjson = _write_json(tmp_path / "new.json", [old_rows[0], old_rows[1]])
    map_path = _write_json(tmp_path / "map.json", {"schema": 1, "entries": [
        {"old_id": 1, "old_q_key": "0" * 16, "retired": True, "reason": "x"}]})
    for name, payload in (("list", []), ("null", None), ("str", "x"), ("empty", {})):
        id_map_path = _write_json(tmp_path / f"idmap_{name}.json", payload)
        proc = _run_check_id_map(tmp_path, id_map_path, qjson, map_path)
        assert proc.returncode == 1, f"{name}: {proc.stdout}\n{proc.stderr}"
        assert "id-map" in proc.stderr, f"{name}: {proc.stderr}"
    # 空映射时 --id-map 为 null/数组也必须报错（不能当作未提供）
    empty_map = _write_json(tmp_path / "empty_map.json", {"schema": 1, "entries": []})
    for name, payload in (("empty_list", []), ("empty_null", None)):
        id_map_path = _write_json(tmp_path / f"idmap_{name}.json", payload)
        proc = _run_check_id_map(tmp_path, id_map_path, qjson, empty_map)
        assert proc.returncode == 1, f"{name}: {proc.stdout}\n{proc.stderr}"
        assert "id-map 必须是 JSON 对象" in proc.stderr, f"{name}: {proc.stderr}"


def main() -> int:
    tests = [
        test_load_semantic_map_validation,
        test_remap_retire_and_user_record_resolution,
        test_init_rejects_bad_maps_without_touching_target,
        test_check_tool_rejects_cross_article_remap,
        test_old_db_retired_boundaries,
        test_old_db_ceiling_fallback_without_sqlite_sequence,
        test_same_question_second_edit_and_remap_to_retire,
        test_high_id_retire_idempotent_preflight,
        test_init_id_map_type_and_runtime_rollback,
        test_check_tool_id_map_type_errors,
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
