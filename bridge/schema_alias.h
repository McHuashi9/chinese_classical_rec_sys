#ifndef BRIDGE_SCHEMA_ALIAS_H
#define BRIDGE_SCHEMA_ALIAS_H

#include <string>
#include <string_view>

// 桥层允许写入 SQL 的 schema 别名白名单：
//   ""        主库（不写 schema 前缀）
//   "content" 内容库（db_open/db_replace 的 ATTACH 别名）
// 其余值一律拒绝；schema 不参与自由标识符拼接。
namespace bridge_schema {

// 写出白名单内的 SQL schema 前缀：主库为 ""，内容库为 "\"content\"."。
// 不在白名单返回 false（out 不被修改）。
inline bool schemaPrefix(std::string_view schema, std::string& out)
{
    if (schema.empty()) {
        out.clear();
        return true;
    }
    if (schema == "content") {
        out = "\"content\".";
        return true;
    }
    return false;
}

}  // namespace bridge_schema

#endif  // BRIDGE_SCHEMA_ALIAS_H