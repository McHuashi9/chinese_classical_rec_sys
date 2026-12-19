// 桥层日志域：log_write / log_set_level，共 2 个导出符号。

#include "bridge_internal.h"

#include <string>

extern "C" CHINESE_CORE_EXPORT void log_write(int level, const char* message)
{
    bridge_guard_void(g_mtx, [&] {
        // 级别映射：0=DEBUG / 1=INFO / 2=WARN / 3=ERROR；越界取值按 INFO 记录。
        // message 为 NULL 时记 "<null>"，避免格式化空指针。
        const char* text = (message != nullptr) ? message : "<null>";
        switch (level) {
            case 0: LOG_DEBUG("{}", text); break;
            case 1: LOG_INFO("{}", text);  break;
            case 2: LOG_WARN("{}", text);  break;
            case 3: LOG_ERROR("{}", text); break;
            default: LOG_INFO("{}", text); break;
        }
    });
}

extern "C" CHINESE_CORE_EXPORT void log_set_level(const char* level)
{
    bridge_guard_void(g_mtx, [&] {
        // 回执用 ERROR 级：切到 error 时 INFO 回执会被过滤，ERROR 在任何合法级别下可见。
        if (level == nullptr) {
            LOG_ERROR("bridge: 日志级别为 NULL，保持当前级别");
            return;
        }
        const std::string requested = level;
        if (!Logger::getInstance().setLevel(requested)) {
            LOG_ERROR("bridge: 未知日志级别 “{}”，保持当前级别", requested);
            return;
        }
        LOG_ERROR("bridge: 日志级别切换为 {}", requested);
    });
}
