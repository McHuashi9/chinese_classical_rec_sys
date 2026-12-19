#ifndef BRIDGE_UTF8_COPY_H
#define BRIDGE_UTF8_COPY_H

#include <algorithm>
#include <cstddef>
#include <cstring>
#include <string_view>

// FFI 定长字符串输出的 UTF-8 安全拷贝（header-only；不依赖日志与全局状态）。
// 契约：输入为合法 UTF-8 时，输出必为合法 UTF-8 且截断点不落在字符内部；
// 输入含非法字节时，非法字节按单字节原样处理，仍不切开结构上合法的多字节字符。
namespace bridge_utf8 {

// 从 pos 起一个合法 UTF-8 字符的编码长度（1-4）；非法、不完整、overlong、代理项或越界均返回 0。
inline size_t sequenceLength(std::string_view s, size_t pos)
{
    if (pos >= s.size()) return 0;
    const unsigned char c0 = static_cast<unsigned char>(s[pos]);
    if (c0 < 0x80) return 1;
    size_t len = 0;
    if (c0 >= 0xC2 && c0 <= 0xDF) {
        len = 2;
    } else if (c0 >= 0xE0 && c0 <= 0xEF) {
        len = 3;
    } else if (c0 >= 0xF0 && c0 <= 0xF4) {
        len = 4;
    } else {
        return 0;
    }
    if (pos + len > s.size()) return 0;

    const auto continuation = [](unsigned char c) { return (c & 0xC0) == 0x80; };
    const unsigned char c1 = static_cast<unsigned char>(s[pos + 1]);
    if (!continuation(c1)) return 0;
    if (len == 2) return 2;
    const unsigned char c2 = static_cast<unsigned char>(s[pos + 2]);
    if (!continuation(c2)) return 0;
    if (len == 3) {
        if (c0 == 0xE0 && c1 < 0xA0) return 0;  // overlong
        if (c0 == 0xED && c1 > 0x9F) return 0;  // UTF-16 代理项 U+D800..U+DFFF
        return 3;
    }
    const unsigned char c3 = static_cast<unsigned char>(s[pos + 3]);
    if (!continuation(c3)) return 0;
    if (c0 == 0xF0 && c1 < 0x90) return 0;      // overlong
    if (c0 == 0xF4 && c1 > 0x8F) return 0;      // > U+10FFFF
    return 4;
}

// 严格校验整个字节串是否为合法 UTF-8（不含 BOM 特判；NUL 字节也算合法 ASCII）。
inline bool isValidUtf8(std::string_view s)
{
    size_t i = 0;
    while (i < s.size()) {
        const size_t len = sequenceLength(s, i);
        if (len == 0) return false;
        i += len;
    }
    return true;
}

// 不超过 maxBytes 的最长 UTF-8 安全前缀字节数。
// 完整字符会越过上限时，回退到该字符起始字节；输入合法时输出必为合法 UTF-8。
inline size_t truncatedLength(std::string_view s, size_t maxBytes)
{
    const size_t limit = std::min(s.size(), maxBytes);
    size_t i = 0;
    while (i < limit) {
        const size_t len = sequenceLength(s, i);
        if (len == 0) {
            ++i;  // 非法字节按单字节处理
            continue;
        }
        if (i + len > limit) break;
        i += len;
    }
    return i;
}

// 拷贝 s 的 UTF-8 安全前缀到定长缓冲：dstSize>0 时最多写 dstSize-1 字节并补 NUL。
// 返回写入字节数（不含 NUL）。dst 为空或 dstSize==0 时不写入并返回 0。
// NUL 之后的字节保持原值（调用方需要清零时自行 memset）。
inline size_t copyBounded(char* dst, size_t dstSize, std::string_view s)
{
    if (!dst || dstSize == 0) return 0;
    const size_t n = truncatedLength(s, dstSize - 1);
    if (n > 0) std::memcpy(dst, s.data(), n);
    dst[n] = '\0';
    return n;
}

// 以 NUL 结尾的 C 串重载：src 为空指针时写入空串并返回 0。
inline size_t copyBounded(char* dst, size_t dstSize, const char* src)
{
    if (!src) return copyBounded(dst, dstSize, std::string_view());
    return copyBounded(dst, dstSize, std::string_view(src));
}

}  // namespace bridge_utf8

#endif  // BRIDGE_UTF8_COPY_H