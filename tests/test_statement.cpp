// RAII Statement / Row / queryRows 的单测，以及用户库迁移的幂等性守卫。
// 覆盖：Statement 析构必 finalize（sqlite3_next_stmt 计数）、queryRows 区分空结果与出错、
// 多类型参数绑定、Row typed accessor 边界（NULL 列、越界列名/下标）。
#include <catch_amalgamated.hpp>

#include "database/DatabaseManager.h"
#include "database/LearningIncrementRepository.h"
#include "database/ReadingHistoryRepository.h"
#include "database/Statement.h"
#include "database/UserRepository.h"
#include "database/schema_introspect.h"
#include "schema_alias.h"

#include <sqlite3.h>

#include <cstdint>
#include <filesystem>
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace fs = std::filesystem;

namespace {

// 连接上仍存活（未 finalize）的预处理语句数
int countOpenStatements(sqlite3* db)
{
    int count = 0;
    for (sqlite3_stmt* stmt = sqlite3_next_stmt(db, nullptr); stmt != nullptr;
         stmt = sqlite3_next_stmt(db, stmt)) {
        ++count;
    }
    return count;
}

std::string workDir(const std::string& tag)
{
    const std::string dir = std::string(TEST_DB_PATH) + "." + tag + ".dir";
    std::error_code ec;
    fs::create_directories(dir, ec);
    return dir;
}

void execRaw(sqlite3* db, const char* sql)
{
    char* err = nullptr;
    const int rc = sqlite3_exec(db, sql, nullptr, nullptr, &err);
    if (rc != SQLITE_OK) {
        const std::string message = err ? err : "?";
        sqlite3_free(err);
        FAIL("sqlite3_exec 失败: " << message);
    }
}

// sqlite_master 摘要：对象名 -> "type: ddl"（用于比对新旧实施/重复执行的 schema 等价性）
using ObjectMap = std::map<std::string, std::string>;

ObjectMap readSchema(const std::string& path)
{
    ObjectMap objects;
    DatabaseManager db;
    if (!db.open(path)) return objects;
    std::vector<Row> rows;
    if (!db.queryRows(
            "SELECT type, name, COALESCE(sql, '') AS ddl FROM sqlite_master ORDER BY type, name;",
            rows)) {
        return objects;
    }
    for (const Row& row : rows) {
        objects[row.text("name")] = row.text("type") + ": " + row.text("ddl");
    }
    return objects;
}

std::set<std::string> columnsOf(const std::string& path, const std::string& table)
{
    std::set<std::string> columns;
    DatabaseManager db;
    if (!db.open(path)) return columns;
    std::vector<Row> rows;
    if (!db.queryRows("PRAGMA table_info(" + table + ");", rows)) return columns;
    for (const Row& row : rows) columns.insert(row.text("name"));
    return columns;
}

int userVersionOf(const std::string& path)
{
    DatabaseManager db;
    if (!db.open(path)) return -1;
    return db.getUserVersion();
}

// 仓库层迁移入口（与 bridge db_open 同序）
bool runRepositories(const std::string& path)
{
    DatabaseManager db;
    if (!db.open(path)) return false;
    UserRepository users(&db);
    ReadingHistoryRepository history(&db);
    LearningIncrementRepository increments(&db);
    if (!users.initTable()) return false;
    if (!history.initTable()) return false;
    if (!increments.initTable()) return false;
    db.close();
    return true;
}

}  // namespace

TEST_CASE("Statement：析构即 finalize，未 step/移动/预处理失败均无泄漏", "[statement]") {
    sqlite3* raw = nullptr;
    REQUIRE(sqlite3_open(":memory:", &raw) == SQLITE_OK);
    REQUIRE(countOpenStatements(raw) == 0);

    SECTION("作用域退出即 finalize") {
        {
            Statement stmt(raw, "CREATE TABLE t (id INTEGER, name TEXT);");
            REQUIRE(stmt.ok());
            REQUIRE(stmt.error().empty());
            REQUIRE(stmt.step() == SQLITE_DONE);
            REQUIRE(countOpenStatements(raw) == 1);  // 未析构时确实还挂着
        }
        REQUIRE(countOpenStatements(raw) == 0);
    }

    SECTION("未 step 即析构同样 finalize") {
        {
            Statement keep(raw, "CREATE TABLE t (id INTEGER, name TEXT);");
            REQUIRE(keep.ok());
            REQUIRE(keep.step() == SQLITE_DONE);
            {
                Statement neverStepped(raw, "SELECT * FROM t;");
                REQUIRE(neverStepped.ok());
                REQUIRE(countOpenStatements(raw) == 2);
            }
            REQUIRE(countOpenStatements(raw) == 1);
        }
        REQUIRE(countOpenStatements(raw) == 0);
    }

    SECTION("移动构造/移动赋值后句柄唯一，全部析构后归零") {
        {
            Statement a(raw, "SELECT 1;");
            REQUIRE(a.ok());
            Statement b(std::move(a));
            REQUIRE_FALSE(a.ok());
            REQUIRE(b.ok());
            REQUIRE(b.step() == SQLITE_ROW);
            Row row;
            b.readRow(row);
            REQUIRE(row.integer(0) == 1);

            Statement c(raw, "SELECT 2;");
            c = std::move(b);  // 释放 c 原句柄 + 接管 b 的句柄
            REQUIRE_FALSE(b.ok());
            REQUIRE(c.ok());
            REQUIRE(c.reset());  // 移动过来的语句保留原句柄，可 reset 后重新 step
            REQUIRE(c.step() == SQLITE_ROW);
            REQUIRE(countOpenStatements(raw) == 1);
        }
        REQUIRE(countOpenStatements(raw) == 0);
    }

    SECTION("预处理失败 ok()==false 且不持有句柄") {
        Statement bad(raw, "SELEC 1;");
        REQUIRE_FALSE(bad.ok());
        REQUIRE_FALSE(bad.error().empty());
        REQUIRE(bad.step() == SQLITE_MISUSE);
        REQUIRE(countOpenStatements(raw) == 0);
    }

    REQUIRE(countOpenStatements(raw) == 0);
    sqlite3_close(raw);
}

TEST_CASE("queryRows：空结果与出错可区分，失败不残留半截结果", "[statement]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    REQUIRE(db.executeSQL("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT);"));

    std::vector<Row> rows;
    // 空表：成功 + 空结果
    REQUIRE(db.queryRows("SELECT id, name FROM t;", rows));
    REQUIRE(rows.empty());
    // 带参数命中 0 行：成功 + 空结果
    REQUIRE(db.queryRows("SELECT id, name FROM t WHERE id = ?;", std::vector<SqlParam>{42}, rows));
    REQUIRE(rows.empty());
    // 语法错误：失败 + 清空 out + lastError 可用
    REQUIRE_FALSE(db.queryRows("SELEC id FROM t;", rows));
    REQUIRE(rows.empty());
    REQUIRE_FALSE(db.getLastError().empty());
    // 表不存在：失败
    REQUIRE_FALSE(db.queryRows("SELECT id FROM no_such_table;", rows));
    REQUIRE(rows.empty());
    // 连接未打开：失败（不是"空结果"）
    DatabaseManager closed;
    REQUIRE_FALSE(closed.queryRows("SELECT 1;", rows));
    REQUIRE(rows.empty());

    // 中途 step 出错：已收集的行也必须被清空
    REQUIRE(db.executeSQL("INSERT INTO t (id, name) VALUES (1, 'a'), (2, 'b'), (3, 'c');"));
    REQUIRE_FALSE(db.queryRows(
        "SELECT abs(CASE WHEN id = 2 THEN -9223372036854775808 ELSE 1 END) AS v "
        "FROM t ORDER BY id;",
        rows));
    REQUIRE(rows.empty());

    // 成功查询会覆盖上一次内容（不追加）
    REQUIRE(db.queryRows("SELECT id FROM t ORDER BY id;", rows));
    REQUIRE(rows.size() == 3);
    REQUIRE(db.queryRows("SELECT id FROM t WHERE id = 1;", rows));
    REQUIRE(rows.size() == 1);
}

TEST_CASE("queryRows：多类型参数绑定与类型化取值", "[statement]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    REQUIRE(db.executeSQL("CREATE TABLE t (s TEXT, r REAL, i INTEGER, big INTEGER);"));

    const int64_t big = 9007199254740993LL;  // 2^53+1，经 double 会丢精度
    REQUIRE(db.executeSQL("INSERT INTO t (s, r, i, big) VALUES (?, ?, ?, ?);",
                          std::vector<SqlParam>{std::string("文言文"), 1.5, 7, big}));

    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT s, r, i, big FROM t "
                         "WHERE s = ? AND r = ? AND i = ? AND big = ?;",
                         std::vector<SqlParam>{std::string("文言文"), 1.5, 7, big}, rows));
    REQUIRE(rows.size() == 1);
    const Row& row = rows[0];
    REQUIRE(row.columnCount() == 4);
    REQUIRE(row.text("s") == "文言文");
    REQUIRE(row.real("r") == 1.5);
    REQUIRE(row.integer("i") == 7);
    REQUIRE(row.integer("big") == big);  // int64 绑定无精度回环
    // 具名列与下标访问等价
    REQUIRE(row.columnIndex("big") == 3);
    REQUIRE(row.columnName(3) == "big");
    REQUIRE(row.text(0) == row.text("s"));
    REQUIRE(row.integer(3) == row.integer("big"));
}

TEST_CASE("Row：NULL 列与越界列名/下标的取值边界", "[statement]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    REQUIRE(db.executeSQL("CREATE TABLE t (a INTEGER, b TEXT);"));
    REQUIRE(db.executeSQL("INSERT INTO t (a, b) VALUES (NULL, NULL);"));

    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT a, b, 42 AS c, 'x' AS d FROM t;", rows));
    REQUIRE(rows.size() == 1);
    const Row& row = rows[0];

    REQUIRE(row.columnCount() == 4);
    REQUIRE(row.hasColumn("a"));
    REQUIRE_FALSE(row.hasColumn("zzz"));
    REQUIRE(row.columnIndex("zzz") == -1);

    // NULL 列：isNull 为真，取值走默认值
    REQUIRE(row.isNull("a"));
    REQUIRE(row.isNull(0));
    REQUIRE(row.isNull("b"));
    REQUIRE(row.text("a").empty());
    REQUIRE(row.integer("a") == 0);
    REQUIRE(row.real("a") == 0.0);

    // 越界下标 / 未知列名：不崩、返回默认值
    REQUIRE(row.isNull(-1));
    REQUIRE(row.isNull(99));
    REQUIRE(row.isNull("zzz"));
    REQUIRE(row.text(-1).empty());
    REQUIRE(row.text(99).empty());
    REQUIRE(row.text("zzz").empty());
    REQUIRE(row.integer(99) == 0);
    REQUIRE(row.integer("zzz") == 0);
    REQUIRE(row.real(-1) == 0.0);
    REQUIRE(row.columnName(99).empty());
    REQUIRE(row.columnName(-1).empty());

    // 表达式列按别名访问 + 数值列 text() 转换
    REQUIRE(row.integer("c") == 42);
    REQUIRE(row.text("c") == "42");
    REQUIRE(row.text("d") == "x");
}

TEST_CASE("Row::text 对 REAL 列返回 SQLite 自身文本形式", "[statement][row]") {
    const std::string dir = workDir("statement_real_text");
    const std::string path = dir + "/real_text.db";
    std::error_code ec;
    fs::remove(path, ec);

    sqlite3* raw = nullptr;
    REQUIRE(sqlite3_open(path.c_str(), &raw) == SQLITE_OK);
    execRaw(raw, "CREATE TABLE t (v REAL);");
    execRaw(raw, "INSERT INTO t (v) VALUES (0.1), (1.0), (3.14159265358979), (-2.5);");
    sqlite3_close(raw);

    DatabaseManager db;
    REQUIRE(db.open(path));
    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT v FROM t ORDER BY rowid;", rows));
    REQUIRE(rows.size() == 4);

    // 关键：用 SQLite 的文本形式（最短往返），而不是 std::to_string 的定点 6 位
    // （后者会把 0.1 变成 "0.100000"）。libc++ 在 iOS < 16.3 无浮点 std::to_chars，
    // 故实现改为读 sqlite3_column_text——本用例锁住该语义。
    REQUIRE(rows[0].text("v") == "0.1");
    REQUIRE(rows[1].text("v") == "1.0");
    REQUIRE(rows[2].text("v") == "3.14159265358979");
    REQUIRE(rows[3].text("v") == "-2.5");
    // 数值取值不受影响
    REQUIRE(rows[0].real("v") == 0.1);
    REQUIRE(rows[2].real("v") == 3.14159265358979);
    db.close();
}

TEST_CASE("迁移：内容库副本重复 initTable 幂等，版本号与内容表不变", "[statement][migration]") {
    const std::string dir = workDir("statement_migrate");
    const std::string copy = dir + "/asset_copy.db";
    std::error_code ec;
    fs::remove(copy, ec);
    fs::copy_file(TEST_DB_PATH, copy, fs::copy_options::overwrite_existing);

    const ObjectMap before = readSchema(copy);
    REQUIRE(before.count("classical_text") == 1);
    REQUIRE(before.count("questions") == 1);
    const int versionBefore = userVersionOf(copy);

    REQUIRE(runRepositories(copy));
    const ObjectMap afterFirst = readSchema(copy);
    REQUIRE(runRepositories(copy));
    const ObjectMap afterSecond = readSchema(copy);

    // 幂等：第二次执行无任何 schema 变更
    REQUIRE(afterFirst == afterSecond);
    // 内容库表结构不被用户库迁移触碰
    REQUIRE(afterFirst.count("classical_text") == 1);
    REQUIRE(afterFirst.at("classical_text") == before.at("classical_text"));
    REQUIRE(afterFirst.at("questions") == before.at("questions"));
    // 版本号是 bridge 的打开门控，仓库层迁移不提升
    REQUIRE(userVersionOf(copy) == versionBefore);

    const std::set<std::string> userCols = columnsOf(copy, "user");
    for (const char* column : {"id", "d1_ability", "d10_ability", "d1_base_ability",
                               "d10_base_ability", "eta", "d1_quiz_count", "d10_quiz_count",
                               "last_read_time", "initialized"}) {
        INFO("user 缺列: " << column);
        REQUIRE(userCols.count(column) == 1);
    }
    REQUIRE(userCols.count("name") == 0);
    const std::set<std::string> attemptCols = columnsOf(copy, "quiz_attempts");
    REQUIRE(attemptCols.count("user_id") == 1);
    REQUIRE(attemptCols.count("is_init") == 1);
    const std::set<std::string> reviewCols = columnsOf(copy, "review_items");
    REQUIRE(reviewCols.count("user_id") == 1);
    REQUIRE(reviewCols.count("question_id") == 1);
}

TEST_CASE("迁移：旧库缺列补齐/旧主键重建，数据保留且重复执行无变更", "[statement][migration]") {
    const std::string dir = workDir("statement_legacy");
    const std::string legacy = dir + "/legacy_user.db";
    std::error_code ec;
    fs::remove(legacy, ec);

    sqlite3* raw = nullptr;
    REQUIRE(sqlite3_open(legacy.c_str(), &raw) == SQLITE_OK);
    execRaw(raw,
            "CREATE TABLE user ("
            "id INTEGER PRIMARY KEY, "
            "d1_ability REAL DEFAULT 0.0, d2_ability REAL DEFAULT 0.0, "
            "d3_ability REAL DEFAULT 0.0, d4_ability REAL DEFAULT 0.0, "
            "d5_ability REAL DEFAULT 0.0, d6_ability REAL DEFAULT 0.0, "
            "d7_ability REAL DEFAULT 0.0, d8_ability REAL DEFAULT 0.0, "
            "d9_ability REAL DEFAULT 0.0, d10_ability REAL DEFAULT 0.0, "
            "name TEXT, last_read_time INTEGER DEFAULT 0);");
    execRaw(raw, "INSERT INTO user (id, d1_ability, name) VALUES (1, 0.5, '旧档案');");
    execRaw(raw,
            "CREATE TABLE quiz_attempts ("
            "id INTEGER PRIMARY KEY AUTOINCREMENT, question_id INTEGER NOT NULL, "
            "text_id INTEGER NOT NULL, correct INTEGER NOT NULL, "
            "is_review INTEGER DEFAULT 0, answered_at INTEGER NOT NULL);");
    execRaw(raw,
            "CREATE TABLE review_items ("
            "question_id INTEGER PRIMARY KEY, text_id INTEGER NOT NULL, "
            "correct_streak INTEGER DEFAULT 0, wrong_count INTEGER DEFAULT 0, "
            "next_review_at INTEGER NOT NULL);");
    execRaw(raw, "INSERT INTO review_items (question_id, text_id, next_review_at) VALUES (7, 3, 100);");
    execRaw(raw, "PRAGMA user_version = 1;");
    sqlite3_close(raw);

    REQUIRE(runRepositories(legacy));
    const ObjectMap afterFirst = readSchema(legacy);
    REQUIRE(runRepositories(legacy));
    REQUIRE(readSchema(legacy) == afterFirst);  // 第二次无变更

    const std::set<std::string> userCols = columnsOf(legacy, "user");
    for (const char* column : {"d1_base_ability", "d10_base_ability", "eta", "d1_quiz_count",
                               "d10_quiz_count", "initialized"}) {
        INFO("user 缺列: " << column);
        REQUIRE(userCols.count(column) == 1);
    }
    REQUIRE(userCols.count("name") == 0);
    const std::set<std::string> attemptCols = columnsOf(legacy, "quiz_attempts");
    REQUIRE(attemptCols.count("user_id") == 1);
    REQUIRE(attemptCols.count("is_init") == 1);
    const std::set<std::string> reviewCols = columnsOf(legacy, "review_items");
    REQUIRE(reviewCols.count("user_id") == 1);
    REQUIRE(reviewCols.count("next_review_at") == 1);
    REQUIRE(userVersionOf(legacy) == 1);

    // 数据保留：旧 user 行不被重建丢失；默认档案对齐；旧错题经主键重建保留
    DatabaseManager db;
    REQUIRE(db.open(legacy));
    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT d1_ability FROM user WHERE id = 1;", rows));
    REQUIRE(rows.size() == 1);
    REQUIRE(rows[0].real("d1_ability") == 0.5);
    REQUIRE(db.queryRows("SELECT COUNT(*) FROM profiles WHERE deleted = 0;", rows));
    REQUIRE(rows.size() == 1);
    REQUIRE(rows[0].integer(0) == 1);
    REQUIRE(db.queryRows("SELECT COUNT(*) FROM review_items WHERE question_id = 7;", rows));
    REQUIRE(rows.size() == 1);
    REQUIRE(rows[0].integer(0) == 1);
}

TEST_CASE("DatabaseManager：executeSQL 失败路径、PRAGMA 版本与别名白名单", "[statement][database]") {
    DatabaseManager db;
    // 未打开：失败、lastError 已置、PRAGMA 读取返回 0
    REQUIRE_FALSE(db.executeSQL("CREATE TABLE t (id INTEGER);"));
    REQUIRE_FALSE(db.getLastError().empty());
    REQUIRE_FALSE(db.setUserVersion(1));
    REQUIRE(db.getUserVersion() == 0);

    REQUIRE(db.open(":memory:"));
    REQUIRE(db.executeSQL("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL);"));
    REQUIRE(db.executeSQL("INSERT INTO t (id, v) VALUES (1, 'a'), (2, 'b');"));

    // 返回结果集的语句仍返回 true（兼容旧 sqlite3_exec 行为，行被忽略）
    REQUIRE(db.executeSQL("SELECT id FROM t ORDER BY id;"));

    // 预处理失败 / 约束失败：false 且 lastError 可读（不依赖 errMsg）
    REQUIRE_FALSE(db.executeSQL("SELEC id FROM t;"));
    REQUIRE_FALSE(db.getLastError().empty());
    REQUIRE_FALSE(db.executeSQL("INSERT INTO t (id, v) VALUES (1, 'dup');"));
    REQUIRE_FALSE(db.getLastError().empty());

    // 单条语句语义：多条语句只执行第一条，后续语句不生效
    REQUIRE(db.executeSQL("INSERT INTO t (id, v) VALUES (3, 'c'); INSERT INTO t (id, v) VALUES (4, 'd');"));
    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM t;", rows));
    REQUIRE(rows.size() == 1);
    REQUIRE(rows[0].integer("n") == 3);

    // 参数化 executeSQL 失败路径
    REQUIRE_FALSE(db.executeSQL("INSERT INTO t (id, v) VALUES (?, ?);",
                                std::vector<SqlParam>{1, std::string("dup")}));
    REQUIRE_FALSE(db.executeSQL("SELEC ?;", std::vector<SqlParam>{1}));

    // PRAGMA user_version 往返（int 十进制即白名单形式）
    REQUIRE(db.getUserVersion() == 0);
    REQUIRE(db.setUserVersion(1));
    REQUIRE(db.getUserVersion() == 1);
    REQUIRE(db.setUserVersion(0));
    REQUIRE(db.getUserVersion() == 0);

    // 别名白名单：非法别名在拼接进 SQL 前被拒绝；合法别名可 ATTACH/DETACH
    const std::string dir = workDir("statement_attach");
    const std::string attached = dir + "/attached.db";
    std::error_code ec;
    fs::remove(attached, ec);
    REQUIRE_FALSE(db.attachDatabase("bad alias", attached));
    REQUIRE_FALSE(db.getLastError().empty());
    REQUIRE_FALSE(db.attachDatabase("content\"; DROP TABLE t; --", attached));
    REQUIRE_FALSE(db.detachDatabase("bad alias"));
    REQUIRE(db.attachDatabase("content", attached));
    REQUIRE(db.detachDatabase("content"));
    // 已卸载的合法别名再次 DETACH：SQLite 报错 → false
    REQUIRE_FALSE(db.detachDatabase("content"));
    // 主库数据未被注入尝试影响
    REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM t;", rows));
    REQUIRE(rows[0].integer("n") == 3);

    // 关闭后 executeSQL/setUserVersion 失败
    db.close();
    REQUIRE_FALSE(db.executeSQL("SELECT 1;"));
    REQUIRE_FALSE(db.setUserVersion(1));
}

TEST_CASE("SQL 标识符与 schema 别名白名单", "[statement][database]") {
    // 标识符白名单：仅 [A-Za-z_][A-Za-z0-9_]*
    REQUIRE(dbschema::isSafeIdentifier("user"));
    REQUIRE(dbschema::isSafeIdentifier("_tmp_1"));
    REQUIRE(dbschema::isSafeIdentifier("d10_base_ability"));
    REQUIRE_FALSE(dbschema::isSafeIdentifier(""));
    REQUIRE_FALSE(dbschema::isSafeIdentifier("1abc"));
    REQUIRE_FALSE(dbschema::isSafeIdentifier("user name"));
    REQUIRE_FALSE(dbschema::isSafeIdentifier("user;DROP"));
    REQUIRE_FALSE(dbschema::isSafeIdentifier("user\" --"));
    REQUIRE_FALSE(dbschema::isSafeIdentifier("用户"));
    REQUIRE(dbschema::quoteIdentifier("user") == "\"user\"");
    REQUIRE(dbschema::quoteIdentifier("bad name").empty());

    // schema 别名白名单：仅主库 "" 与内容库 "content"
    std::string prefix;
    REQUIRE(bridge_schema::schemaPrefix("", prefix));
    REQUIRE(prefix.empty());
    REQUIRE(bridge_schema::schemaPrefix("content", prefix));
    REQUIRE(prefix == "\"content\".");
    REQUIRE_FALSE(bridge_schema::schemaPrefix("main", prefix));
    REQUIRE_FALSE(bridge_schema::schemaPrefix("temp", prefix));
    REQUIRE_FALSE(bridge_schema::schemaPrefix("CONTENT", prefix));
    REQUIRE_FALSE(bridge_schema::schemaPrefix(" content", prefix));
    REQUIRE_FALSE(bridge_schema::schemaPrefix("content\"; DROP TABLE user; --", prefix));

    // 内省与列复制：合法名正常工作，非法表名在拼接前拒绝
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    REQUIRE(db.executeSQL("CREATE TABLE src (id INTEGER, name TEXT, keep TEXT);"));
    REQUIRE(db.executeSQL("CREATE TABLE dst (id INTEGER, name TEXT, extra TEXT);"));
    REQUIRE(db.executeSQL("INSERT INTO src (id, name, keep) VALUES (1, '甲', 'x');"));
    REQUIRE(dbschema::tableExists(db.getConnection(), "src"));
    REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "no_such"));
    const std::set<std::string> cols = dbschema::tableColumns(db.getConnection(), "src");
    REQUIRE(cols == std::set<std::string>({"id", "name", "keep"}));
    REQUIRE(dbschema::tableColumns(db.getConnection(), "src; DROP TABLE src;").empty());
    REQUIRE(dbschema::tableColumns(db.getConnection(), "").empty());
    REQUIRE_FALSE(dbschema::copyCommonColumns(db.getConnection(), "src; DROP", "dst"));
    REQUIRE_FALSE(dbschema::copyCommonColumns(db.getConnection(), "src", "dst; DROP"));
    REQUIRE(dbschema::copyCommonColumns(db.getConnection(), "src", "dst"));
    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT id, name, extra FROM dst;", rows));
    REQUIRE(rows.size() == 1);
    REQUIRE(rows[0].integer("id") == 1);
    REQUIRE(rows[0].text("name") == "甲");
    REQUIRE(rows[0].isNull("extra"));
}

TEST_CASE("dbschema::tableExistsInAnySchema：跨 main/temp/ATTACH 判断表存在",
          "[statement][database]") {
    const std::string dir = workDir("statement_any_schema");
    const std::string extPath = dir + "/ext.db";
    std::error_code ec;
    fs::remove(extPath, ec);
    {
        DatabaseManager ext;
        REQUIRE(ext.open(extPath));
        REQUIRE(ext.executeSQL("CREATE TABLE questions (id INTEGER PRIMARY KEY);"));
        REQUIRE(ext.executeSQL("CREATE TABLE remote_only (id INTEGER);"));
    }

    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    REQUIRE(db.executeSQL("CREATE TABLE local_only (id INTEGER);"));
    REQUIRE(db.executeSQL("CREATE TABLE temp.temp_only (id INTEGER);"));

    // 主库语义不变：tableExists 只看 main，不看 temp/ATTACH
    REQUIRE(dbschema::tableExists(db.getConnection(), "local_only"));
    REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "temp_only"));
    REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "remote_only"));
    REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "questions"));

    // 未限定 SQL 可解析到的范围：main / temp / ATTACH 都算存在
    REQUIRE(dbschema::tableExistsInAnySchema(db.getConnection(), "local_only"));
    REQUIRE(dbschema::tableExistsInAnySchema(db.getConnection(), "temp_only"));
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), "remote_only"));
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), "questions"));
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), "no_such"));

    // 挂载后：main 仍无 questions，但未限定查询可解析到 content.questions
    REQUIRE(db.attachDatabase("content", extPath));
    REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "questions"));
    REQUIRE(dbschema::tableExistsInAnySchema(db.getConnection(), "questions"));
    REQUIRE(dbschema::tableExistsInAnySchema(db.getConnection(), "remote_only"));
    std::vector<Row> rows;
    REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM questions;", rows));
    REQUIRE(rows.size() == 1);
    REQUIRE(rows[0].integer("n") == 0);
    REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM remote_only;", rows));
    REQUIRE(rows[0].integer("n") == 0);

    // 卸载后不可解析：两个判断都回到 false
    REQUIRE(db.detachDatabase("content"));
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), "questions"));
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), "remote_only"));

    // 边界：非法表名 / 空连接
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), ""));
    REQUIRE_FALSE(dbschema::tableExistsInAnySchema(nullptr, "questions"));
}
