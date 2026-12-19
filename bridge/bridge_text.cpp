// 桥层文本域：text_get_count / text_get_all / text_get_detail /
// text_get_annotations / text_get_translation，共 5 个导出符号。
//
// annotations_raw / translation 单列读取 → TextRepository。

#include "bridge_internal.h"

#include <algorithm>
#include <string>

extern "C" CHINESE_CORE_EXPORT int text_get_count()
{
    return bridge_guard(g_mtx, [&]() -> int {
    if (!S().initialized) return BRIDGE_ERR_NOT_INIT;
    return static_cast<int>(S().texts->size());
    });
}

extern "C" CHINESE_CORE_EXPORT int text_get_all(TextInfo* out, int max_count)
{
    return bridge_guard(g_mtx, [&]() -> int {
    if (!S().initialized) return BRIDGE_ERR_NOT_INIT;
    if (!out || max_count <= 0) return BRIDGE_ERR_GENERIC;
    const int n = std::min(max_count, static_cast<int>(S().texts->size()));
    for (int i = 0; i < n; i++) {
        const auto& t = (*S().texts)[i];
        out[i].id = t.getId();
        copyCString(out[i].title, sizeof(out[i].title), t.getTitle().c_str());
        copyCString(out[i].author, sizeof(out[i].author), t.getAuthor().c_str());
        copyCString(out[i].dynasty, sizeof(out[i].dynasty), t.getDynasty().c_str());
        copyCString(out[i].source, sizeof(out[i].source), t.getSource().c_str());
    }
    return n;
    });
}

extern "C" CHINESE_CORE_EXPORT int text_get_detail(int id, TextDetail* out)
{
    return bridge_guard(g_mtx, [&]() -> int {
    if (!S().initialized) return BRIDGE_ERR_NOT_INIT;
    if (!out) return BRIDGE_ERR_GENERIC;

    auto it = S().textIndex->find(id);
    if (it == S().textIndex->end()) {
        return BRIDGE_ERR_TEXT;
    }

    const auto& text = (*S().texts)[it->second];
    out->id = text.getId();
    copyCString(out->title, sizeof(out->title), text.getTitle().c_str());
    copyCString(out->author, sizeof(out->author), text.getAuthor().c_str());
    copyCString(out->dynasty, sizeof(out->dynasty), text.getDynasty().c_str());
    copyCString(out->source, sizeof(out->source), text.getSource().c_str());
    copyCString(out->background, sizeof(out->background), text.getBackground().c_str());
    const std::string& content = text.getContent();
    const size_t contentWritten =
        copyCString(out->content, sizeof(out->content), content.c_str());
    if (contentWritten < content.size()) {
        LOG_WARN("bridge: text_id={} 内容截断 ({} > {} 字节，UTF-8 安全边界写入 {} 字节)", id,
                 content.size(), sizeof(out->content) - 1, contentWritten);
    }
    out->char_count = text.getCharCount();
    for (int i = 0; i < kNumDims; i++) {
        out->difficulties[i] = text.getDifficulty(i);
    }
    return BRIDGE_OK;
    });
}

// ─── annotations ──────────────────────────────────────────────────────────────

// 单列文本回填：查库（TextRepository）→ 截断 → 写定长缓冲。
// 无该行 → BRIDGE_ERR_TEXT；NULL/空串 → 空串 + BRIDGE_OK（与原实现一致）。
static int copyTextColumn(int id, char* out, int max_len, const std::string& value,
                          const char* label)
{
    const size_t written = copyCString(out, static_cast<size_t>(max_len), value.c_str());
    if (written < value.size()) {
        LOG_WARN("bridge: text_id={} {} 截断 ({} > {} 字节，UTF-8 安全边界写入 {} 字节)", id, label,
                 value.size(), static_cast<size_t>(max_len) - 1, written);
    }
    return BRIDGE_OK;
}

extern "C" CHINESE_CORE_EXPORT int text_get_annotations(int id, char* out, int max_len)
{
    return bridge_guard(g_mtx, [&]() -> int {
    if (!S().initialized) return BRIDGE_ERR_NOT_INIT;
    if (!out || max_len <= 0) return BRIDGE_ERR_GENERIC;

    std::string raw;
    if (!S().textRepo->getAnnotationsRaw(id, raw)) return BRIDGE_ERR_TEXT;
    return copyTextColumn(id, out, max_len, raw, "annotations_raw");
    });
}

extern "C" CHINESE_CORE_EXPORT int text_get_translation(int id, char* out, int max_len)
{
    return bridge_guard(g_mtx, [&]() -> int {
    if (!S().initialized) return BRIDGE_ERR_NOT_INIT;
    if (!out || max_len <= 0) return BRIDGE_ERR_GENERIC;

    std::string raw;
    if (!S().textRepo->getTranslation(id, raw)) return BRIDGE_ERR_TEXT;
    return copyTextColumn(id, out, max_len, raw, "translation");
    });
}
