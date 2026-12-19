// TextRepository 直接行为测试（不经桥 C ABI）：建表幂等、全列映射、NULL 默认值、
// 单列读取与缺表/未打开失败路径。
#include <catch_amalgamated.hpp>

#include "database/DatabaseManager.h"
#include "database/TextRepository.h"
#include "models/Text.h"

#include <string>
#include <vector>

TEST_CASE("TextRepository：getAllTexts 全列映射、排序、NULL 默认值与空表", "[repository][text]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    TextRepository repo(&db);
    REQUIRE(repo.initTable());
    REQUIRE(repo.initTable());  // 幂等

    SECTION("空表：getAllTexts 空、getCount 0、isEmpty true") {
        REQUIRE(repo.getAllTexts().empty());
        REQUIRE(repo.getCount() == 0);
        REQUIRE(repo.isEmpty());
    }

    SECTION("全列映射、难度向量顺序与 id 升序") {
        REQUIRE(db.executeSQL(
            "INSERT INTO classical_text (id, title, author, dynasty, background, source, content, "
            "char_count, f1_avg_sentence_length, f3_sentence_count, f5_function_word_ratio, "
            "f6_avg_char_log_freq, f8_tongjiazi_density, f9_ppl_ancient, f10_ppl_modern, "
            "f11_mattr, f12_allusion_density, f13_semantic_complexity) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
            std::vector<SqlParam>{
                2, std::string("第二篇"), std::string("乙"), std::string("宋"),
                std::string("背景二"), std::string("来源二"), std::string("正文二"), 20,
                0.12, 0.22, 0.32, 0.42, 0.52, 0.62, 0.72, 0.82, 0.92, 0.99}));
        REQUIRE(db.executeSQL(
            "INSERT INTO classical_text (id, title, author, dynasty, background, source, content, "
            "char_count, f1_avg_sentence_length, f3_sentence_count, f5_function_word_ratio, "
            "f6_avg_char_log_freq, f8_tongjiazi_density, f9_ppl_ancient, f10_ppl_modern, "
            "f11_mattr, f12_allusion_density, f13_semantic_complexity) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
            std::vector<SqlParam>{
                1, std::string("第一篇"), std::string("甲"), std::string("唐"),
                std::string("背景一"), std::string("来源一"), std::string("正文一"), 10,
                0.10, 0.20, 0.30, 0.40, 0.50, 0.60, 0.70, 0.80, 0.90, 1.00}));

        const auto texts = repo.getAllTexts();
        REQUIRE(texts.size() == 2);
        REQUIRE(texts[0].getId() == 1);  // ORDER BY id
        REQUIRE(texts[1].getId() == 2);
        REQUIRE(texts[0].getTitle() == "第一篇");
        REQUIRE(texts[0].getAuthor() == "甲");
        REQUIRE(texts[0].getDynasty() == "唐");
        REQUIRE(texts[0].getBackground() == "背景一");
        REQUIRE(texts[0].getSource() == "来源一");
        REQUIRE(texts[0].getContent() == "正文一");
        REQUIRE(texts[0].getCharCount() == 10);
        const double expectedDims[10] = {0.10, 0.20, 0.30, 0.40, 0.50,
                                         0.60, 0.70, 0.80, 0.90, 1.00};
        for (int j = 0; j < 10; ++j) {
            REQUIRE(texts[0].getDifficulty(j) == Catch::Approx(expectedDims[j]));
        }
        REQUIRE(texts[1].getTitle() == "第二篇");
        REQUIRE(texts[1].getDifficulty(9) == Catch::Approx(0.99));

        REQUIRE(repo.getCount() == 2);
        REQUIRE_FALSE(repo.isEmpty());
    }

    SECTION("NULL 列与缺省列保持模型默认值") {
        REQUIRE(db.executeSQL("INSERT INTO classical_text (id, content) VALUES (7, '仅正文');"));
        const auto texts = repo.getAllTexts();
        REQUIRE(texts.size() == 1);
        REQUIRE(texts[0].getId() == 7);
        REQUIRE(texts[0].getContent() == "仅正文");
        REQUIRE(texts[0].getTitle().empty());  // NULL title 不覆盖默认值
        REQUIRE(texts[0].getAuthor().empty());
        REQUIRE(texts[0].getDynasty().empty());
        REQUIRE(texts[0].getCharCount() == 0);
        for (int j = 0; j < 10; ++j) {
            REQUIRE(texts[0].getDifficulty(j) == Catch::Approx(0.0));
        }
    }

    SECTION("缺表：getAllTexts 空、getCount 0、isEmpty true（查询失败按空处理）") {
        DatabaseManager emptyDb;
        REQUIRE(emptyDb.open(":memory:"));
        TextRepository emptyRepo(&emptyDb);
        REQUIRE(emptyRepo.getAllTexts().empty());
        REQUIRE(emptyRepo.getCount() == 0);
        REQUIRE(emptyRepo.isEmpty());
        REQUIRE_FALSE(emptyDb.getLastError().empty());
    }

    SECTION("连接未打开：getAllTexts 空、getCount 0、isEmpty true") {
        DatabaseManager closedDb;
        TextRepository closedRepo(&closedDb);
        REQUIRE(closedRepo.getAllTexts().empty());
        REQUIRE(closedRepo.getCount() == 0);
        REQUIRE(closedRepo.isEmpty());
    }

    SECTION("已有数据时删表：getCount 归 0，不崩溃") {
        REQUIRE(db.executeSQL("INSERT INTO classical_text (id, content) VALUES (1, '正文');"));
        REQUIRE(repo.getCount() == 1);
        REQUIRE(db.executeSQL("DROP TABLE classical_text;"));
        REQUIRE(repo.getCount() == 0);
        REQUIRE(repo.getAllTexts().empty());
        REQUIRE(repo.isEmpty());
    }
}

TEST_CASE("TextRepository：getAnnotationsRaw/getTranslation 单列读取与失败路径",
          "[repository][text]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    TextRepository repo(&db);
    REQUIRE(repo.initTable());
    // 真实内容库由数据管线补 annotations_raw/translation 两列；initTable 只建基础内容列
    REQUIRE(db.executeSQL("ALTER TABLE classical_text ADD COLUMN annotations_raw TEXT DEFAULT '';"));
    REQUIRE(db.executeSQL("ALTER TABLE classical_text ADD COLUMN translation TEXT DEFAULT '';"));

    SECTION("有值 / NULL / 空串 / 无该行") {
        REQUIRE(db.executeSQL(
            "INSERT INTO classical_text (id, content, annotations_raw, translation) "
            "VALUES (1, '正文一', '〔1〕注释甲', '译文甲');"));
        REQUIRE(db.executeSQL(
            "INSERT INTO classical_text (id, content, annotations_raw, translation) "
            "VALUES (2, '正文二', NULL, NULL);"));
        REQUIRE(db.executeSQL(
            "INSERT INTO classical_text (id, content, annotations_raw, translation) "
            "VALUES (3, '正文三', '', '');"));

        std::string out = "stale";
        REQUIRE(repo.getAnnotationsRaw(1, out));
        REQUIRE(out == "〔1〕注释甲");
        REQUIRE(repo.getTranslation(1, out));
        REQUIRE(out == "译文甲");

        out = "stale";
        REQUIRE(repo.getAnnotationsRaw(2, out));
        REQUIRE(out.empty());  // NULL 列按空串
        out = "stale";
        REQUIRE(repo.getTranslation(2, out));
        REQUIRE(out.empty());

        out = "stale";
        REQUIRE(repo.getAnnotationsRaw(3, out));
        REQUIRE(out.empty());
        out = "stale";
        REQUIRE(repo.getTranslation(3, out));
        REQUIRE(out.empty());

        // 无该行：false 且出参被清空
        out = "stale";
        REQUIRE_FALSE(repo.getAnnotationsRaw(999, out));
        REQUIRE(out.empty());
        out = "stale";
        REQUIRE_FALSE(repo.getTranslation(999, out));
        REQUIRE(out.empty());
    }

    SECTION("缺表：单列查询失败返回 false 且出参清空") {
        DatabaseManager emptyDb;
        REQUIRE(emptyDb.open(":memory:"));
        TextRepository emptyRepo(&emptyDb);
        std::string out = "stale";
        REQUIRE_FALSE(emptyRepo.getAnnotationsRaw(1, out));
        REQUIRE(out.empty());
        out = "stale";
        REQUIRE_FALSE(emptyRepo.getTranslation(1, out));
        REQUIRE(out.empty());
    }

    SECTION("连接未打开：单列查询失败返回 false") {
        DatabaseManager closedDb;
        TextRepository closedRepo(&closedDb);
        std::string out = "stale";
        REQUIRE_FALSE(closedRepo.getAnnotationsRaw(1, out));
        REQUIRE(out.empty());
        REQUIRE_FALSE(closedRepo.getTranslation(1, out));
    }
}
