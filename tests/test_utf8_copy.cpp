// UTF-8 定长拷贝 helper 的单测：多字节边界、恰好占满缓冲、非法 UTF-8 与边界参数。
// 直接测 header-only helper，保证 bridge_text / bridge_user 的输出截断不劈字。
#include <catch_amalgamated.hpp>

#include "utf8_copy.h"

#include <cstring>
#include <initializer_list>
#include <string>
#include <string_view>

namespace {

std::string repeat(const std::string& unit, size_t count)
{
    std::string out;
    out.reserve(unit.size() * count);
    for (size_t i = 0; i < count; ++i) out += unit;
    return out;
}

// 把任意字节序列写成 string，避免十六进制转义吞掉后续字符
std::string bytes(std::initializer_list<unsigned char> values)
{
    std::string out;
    for (unsigned char c : values) out.push_back(static_cast<char>(c));
    return out;
}

}  // namespace

TEST_CASE("UTF-8 校验：合法序列与非法序列", "[utf8][bridge]") {
    // 合法：ASCII、2/3/4 字节、空串
    REQUIRE(bridge_utf8::isValidUtf8(""));
    REQUIRE(bridge_utf8::isValidUtf8("abc"));
    REQUIRE(bridge_utf8::isValidUtf8("文言文"));
    REQUIRE(bridge_utf8::isValidUtf8(bytes({0xC3, 0xA9})));              // é
    REQUIRE(bridge_utf8::isValidUtf8(bytes({0xF0, 0x9F, 0x98, 0x80})));  // 😀
    REQUIRE(bridge_utf8::isValidUtf8("a文😀b"));

    // 非法：孤立续字节、截断序列、overlong、代理项、越界码点、非法起始字节
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0x80})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xC2})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xE4, 0xB8})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xF0, 0x9F, 0x98})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xC0, 0xAF})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xE0, 0x80, 0xAF})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xF0, 0x80, 0x80, 0xAF})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xED, 0xA0, 0x80})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xED, 0xBF, 0xBF})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xF4, 0x90, 0x80, 0x80})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xF5, 0x80, 0x80, 0x80})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xFF})));
    REQUIRE_FALSE(bridge_utf8::isValidUtf8(bytes({0xE4, 0x41, 0x80})));  // 续字节非法
    // 合法前缀后跟非法字节
    REQUIRE_FALSE(bridge_utf8::isValidUtf8("文" + bytes({0xFF})));
}

TEST_CASE("UTF-8 截断：多字节边界与恰好占满缓冲", "[utf8][bridge]") {
    const std::string wen = "文";                  // 3 字节
    const std::string emoji = bytes({0xF0, 0x9F, 0x98, 0x80});  // 4 字节

    SECTION("单字符恰好占满上限") {
        REQUIRE(bridge_utf8::truncatedLength("abc", 3) == 3);
        REQUIRE(bridge_utf8::truncatedLength(wen, 3) == 3);
        REQUIRE(bridge_utf8::truncatedLength(emoji, 4) == 4);
        REQUIRE(bridge_utf8::truncatedLength(wen, 2) == 0);
        REQUIRE(bridge_utf8::truncatedLength(emoji, 3) == 0);
        REQUIRE(bridge_utf8::truncatedLength("", 8) == 0);
        REQUIRE(bridge_utf8::truncatedLength("abc", 0) == 0);
    }

    SECTION("截断点回退到字符起始字节") {
        // "a文b" 字节布局：a(1) 文(3) b(1)
        const std::string s = "a" + wen + "b";
        REQUIRE(bridge_utf8::truncatedLength(s, 1) == 1);
        REQUIRE(bridge_utf8::truncatedLength(s, 2) == 1);
        REQUIRE(bridge_utf8::truncatedLength(s, 3) == 1);
        REQUIRE(bridge_utf8::truncatedLength(s, 4) == 4);
        REQUIRE(bridge_utf8::truncatedLength(s, 5) == 5);

        // "a😀b" 字节布局：a(1) 😀(4) b(1)
        const std::string e = "a" + emoji + "b";
        REQUIRE(bridge_utf8::truncatedLength(e, 1) == 1);
        REQUIRE(bridge_utf8::truncatedLength(e, 4) == 1);
        REQUIRE(bridge_utf8::truncatedLength(e, 5) == 5);
        REQUIRE(bridge_utf8::truncatedLength(e, 6) == 6);

        // 上限恰好落在字符末尾：不触发回退
        const std::string two = wen + wen;  // 6 字节
        REQUIRE(bridge_utf8::truncatedLength(two, 6) == 6);
        REQUIRE(bridge_utf8::truncatedLength(two, 5) == 3);
        REQUIRE(bridge_utf8::truncatedLength(two, 4) == 3);
    }

    SECTION("恰好占满缓冲区：内容完整保留且不截断") {
        char buf[16];
        std::memset(buf, 'X', sizeof(buf));
        const std::string exact = repeat("字", 5);  // 15 字节，正好填满 buf[16] 的可用字节
        const size_t n = bridge_utf8::copyBounded(buf, sizeof(buf), exact);
        REQUIRE(n == 15);
        REQUIRE(std::string(buf) == exact);
        REQUIRE(buf[15] == '\0');
        REQUIRE(bridge_utf8::isValidUtf8(std::string_view(buf)));
    }

    SECTION("缓冲区仅差 1 字节时回退到前一个字符") {
        char buf[16];
        // 5 个汉字 = 15 字节；buf 容量 15 → 可用 14 字节 → 只能放 4 个汉字 = 12 字节
        const std::string five = repeat(wen, 5);
        const size_t n = bridge_utf8::copyBounded(buf, 15, five);
        REQUIRE(n == 12);
        REQUIRE(std::string(buf) == repeat(wen, 4));
        REQUIRE(buf[n] == '\0');
        REQUIRE(bridge_utf8::isValidUtf8(std::string_view(buf)));
    }

    SECTION("4 字节字符跨边界时整字回退") {
        char buf[6];  // 可用 5 字节
        const std::string s = "ab" + emoji + "cd";  // a b 😀 c d = 8 字节
        const size_t n = bridge_utf8::copyBounded(buf, sizeof(buf), s);
        REQUIRE(n == 2);  // 2 + 4 > 5，emoji 整体不写入
        REQUIRE(std::string(buf) == "ab");
        REQUIRE(bridge_utf8::isValidUtf8(std::string_view(buf)));
    }
}

TEST_CASE("UTF-8 非法输入：不切开合法字符，非法字节按单字节保留", "[utf8][bridge]") {
    SECTION("非法前缀后的多字节字符不被切开") {
        const std::string incomplete = bytes({0xE4, 0xB8});  // 截断的 3 字节序列
        const std::string s = incomplete + "文";            // 2 非法字节 + 3 字节合法字符
        REQUIRE(bridge_utf8::truncatedLength(s, 4) == 2);
        REQUIRE(bridge_utf8::truncatedLength(s, 5) == 5);
        char buf[5];  // 可用 4 字节
        const size_t n = bridge_utf8::copyBounded(buf, sizeof(buf), s);
        REQUIRE(n == 2);
        REQUIRE(std::memcmp(buf, incomplete.data(), 2) == 0);
        REQUIRE(buf[n] == '\0');
    }

    SECTION("非法尾字节不会让前一个合法字符被回退") {
        const std::string s = "文" + bytes({0xFF});
        REQUIRE(bridge_utf8::truncatedLength(s, 3) == 3);
        REQUIRE(bridge_utf8::truncatedLength(s, 4) == 4);
        char buf[4];  // 可用 3 字节
        REQUIRE(bridge_utf8::copyBounded(buf, sizeof(buf), s) == 3);
        REQUIRE(std::string(buf) == "文");
    }

    SECTION("孤立续字节按单字节处理") {
        const std::string s = bytes({0x80, 0x80}) + "a";
        REQUIRE(bridge_utf8::truncatedLength(s, 2) == 2);
        REQUIRE(bridge_utf8::truncatedLength(s, 3) == 3);
    }
}

TEST_CASE("copyBounded：空指针/零容量/空串/空源边界", "[utf8][bridge]") {
    char buf[8];
    std::memset(buf, 'X', sizeof(buf));

    SECTION("dst 为空或容量为 0 不写入") {
        REQUIRE(bridge_utf8::copyBounded(nullptr, 8, "abc") == 0);
        REQUIRE(bridge_utf8::copyBounded(buf, 0, "abc") == 0);
        REQUIRE(buf[0] == 'X');
    }

    SECTION("容量 1 只写 NUL") {
        REQUIRE(bridge_utf8::copyBounded(buf, 1, "abc") == 0);
        REQUIRE(buf[0] == '\0');
        REQUIRE(buf[1] == 'X');  // NUL 之后不写
    }

    SECTION("空串与空源写空串") {
        REQUIRE(bridge_utf8::copyBounded(buf, sizeof(buf), "") == 0);
        REQUIRE(buf[0] == '\0');
        std::memset(buf, 'X', sizeof(buf));
        REQUIRE(bridge_utf8::copyBounded(buf, sizeof(buf), static_cast<const char*>(nullptr)) == 0);
        REQUIRE(buf[0] == '\0');
    }

    SECTION("NUL 后的缓冲字节保持原值") {
        REQUIRE(bridge_utf8::copyBounded(buf, sizeof(buf), "ab") == 2);
        REQUIRE(std::string(buf) == "ab");
        REQUIRE(buf[3] == 'X');
    }
}
