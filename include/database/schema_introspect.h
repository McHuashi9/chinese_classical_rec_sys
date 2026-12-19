#ifndef DATABASE_SCHEMA_INTROSPECT_H
#define DATABASE_SCHEMA_INTROSPECT_H

#include <sqlite3.h>

#include <set>
#include <string>
#include <vector>

#include "database/Statement.h"
#include "utils/Logger.h"

// 数据库结构内省工具：表存在性 / 建表语句 / 列名集合 / 共列复制。
// 多用户迁移（UserRepository / ReadingHistoryRepository）与 db_replace
// 桥层共用，避免三处各写一份行为漂移；改这里时注意所有调用方。
namespace dbschema {

// SQL 标识符白名单：仅 [A-Za-z_][A-Za-z0-9_]*。
// 需要把表名/列名拼进 SQL 时先经 quoteIdentifier；其余一律拒绝（防标识符拼接注入）。
inline bool isSafeIdentifier(const std::string& name)
{
    if (name.empty()) return false;
    for (size_t i = 0; i < name.size(); ++i) {
        const unsigned char c = static_cast<unsigned char>(name[i]);
        const bool alpha =
            (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
        const bool digit = (c >= '0' && c <= '9');
        if (i == 0 ? !alpha : !(alpha || digit)) return false;
    }
    return true;
}

// 已校验标识符的双引号形式；非法标识符返回空串（调用方须判空）。
inline std::string quoteIdentifier(const std::string& name)
{
    if (!isSafeIdentifier(name)) return {};
    return "\"" + name + "\"";
}

// 表是否存在（type='table'，排除 view/索引）：只查主库 main。
// 用户库迁移（UserRepository / ReadingHistoryRepository）判断主库旧表用本函数；
// 需要与未限定表名 SQL 的解析范围一致（main/temp/ATTACH）时用 tableExistsInAnySchema。
inline bool tableExists(sqlite3* db, const std::string& table)
{
    if (!db) return false;
    sqlite3_stmt* stmt = nullptr;
    const char* sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?";
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, nullptr) != SQLITE_OK) return false;
    sqlite3_bind_text(stmt, 1, table.c_str(), -1, SQLITE_TRANSIENT);
    const bool exists = (sqlite3_step(stmt) == SQLITE_ROW);
    sqlite3_finalize(stmt);
    return exists;
}

// 表是否存在于“未限定表名 SQL 可解析到的任一 schema”：main、temp 与各 ATTACH 库。
// 与 `SELECT ... FROM <table>` 的表解析范围一致（运行时 questions 位于 ATTACH 的 content 库，
// 未限定 sqlite_master 只查 main，不能用来判断这类表）。
// schema 别名取自 PRAGMA database_list；只处理合法标识符别名（DatabaseManager::attachDatabase 已校验）。
inline bool tableExistsInAnySchema(sqlite3* db, const std::string& table)
{
    if (!db) return false;
    Statement schemas(db, "PRAGMA database_list;");
    if (!schemas.ok()) return false;
    while (schemas.step() == SQLITE_ROW) {
        Row row;
        schemas.readRow(row);
        const std::string quotedSchema = quoteIdentifier(row.text("name"));
        if (quotedSchema.empty()) continue;
        const std::string sql = "SELECT 1 FROM " + quotedSchema +
                                ".sqlite_master WHERE type='table' AND name = ? LIMIT 1;";
        Statement exists(db, sql);
        if (!exists.ok()) continue;
        if (!exists.bind({table})) continue;
        if (exists.step() == SQLITE_ROW) return true;
    }
    return false;
}

// 表原始建表语句（sqlite_master.sql）；无表/出错返回空串
inline std::string tableSql(sqlite3* db, const std::string& table)
{
    if (!db) return {};
    sqlite3_stmt* stmt = nullptr;
    const char* sql = "SELECT sql FROM sqlite_master WHERE type='table' AND name=?";
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, nullptr) != SQLITE_OK) return {};
    sqlite3_bind_text(stmt, 1, table.c_str(), -1, SQLITE_TRANSIENT);
    std::string out;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char* t = sqlite3_column_text(stmt, 0);
        if (t) out = reinterpret_cast<const char*>(t);
    }
    sqlite3_finalize(stmt);
    return out;
}

// 表列名集合（PRAGMA table_info）；无表/出错返回空集
inline std::set<std::string> tableColumns(sqlite3* db, const std::string& table)
{
    std::set<std::string> cols;
    if (!db) return cols;
    const std::string quoted = quoteIdentifier(table);
    if (quoted.empty()) return cols;
    sqlite3_stmt* stmt = nullptr;
    if (sqlite3_prepare_v2(db, ("PRAGMA table_info(" + quoted + ")").c_str(), -1, &stmt, nullptr)
        != SQLITE_OK) {
        return cols;
    }
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char* name = sqlite3_column_text(stmt, 1);
        if (name) cols.insert(reinterpret_cast<const char*>(name));
    }
    sqlite3_finalize(stmt);
    return cols;
}

// 把 from 表中与 to 表共有的列按名复制（to 缺列时取 to 默认值）。
// 仅复制列名集合，与 db_replace 的白名单容错同一思路。
inline bool copyCommonColumns(sqlite3* db, const std::string& from, const std::string& to)
{
    if (!db) return false;
    const std::string fromQ = quoteIdentifier(from);
    const std::string toQ = quoteIdentifier(to);
    if (fromQ.empty() || toQ.empty()) return false;
    const std::set<std::string> fromCols = tableColumns(db, from);
    const std::set<std::string> toCols = tableColumns(db, to);
    std::vector<std::string> cols;
    for (const auto& c : fromCols) {
        if (toCols.count(c)) cols.push_back(c);
    }
    if (cols.empty()) return true;

    std::string sql = "INSERT INTO " + toQ + " (";
    for (size_t i = 0; i < cols.size(); i++) {
        const std::string col = quoteIdentifier(cols[i]);
        if (col.empty()) return false;
        sql += (i ? ", " : "") + col;
    }
    sql += ") SELECT ";
    for (size_t i = 0; i < cols.size(); i++) sql += (i ? ", " : "") + quoteIdentifier(cols[i]);
    sql += " FROM " + fromQ + ";";

    Statement stmt(db, sql);
    if (!stmt.ok()) {
        LOG_ERROR("dbschema: 列复制失败 {} -> {}: {}", from, to, stmt.error());
        return false;
    }
    if (stmt.step() != SQLITE_DONE) {
        LOG_ERROR("dbschema: 列复制执行失败 {} -> {}: {}", from, to, stmt.error());
        return false;
    }
    return true;
}

}  // namespace dbschema

#endif  // DATABASE_SCHEMA_INTROSPECT_H
