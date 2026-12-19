// QuizRepository 直接行为测试（不经桥 C ABI）：双库布局（main quiz_attempts + ATTACH content questions）
// 下正常取题/取单题/按 id 取题/摘要，以及“表存在但查询失败→Error”与“真正缺表→MissingTable”的区分。
#include <catch_amalgamated.hpp>

#include "database/DatabaseManager.h"
#include "database/QuizRepository.h"
#include "database/schema_introspect.h"

#include <cstdint>
#include <filesystem>
#include <set>
#include <string>
#include <vector>

namespace {

namespace fs = std::filesystem;

std::string workDir(const std::string& tag)
{
    const std::string dir = std::string(TEST_DB_PATH) + "." + tag + ".dir";
    std::error_code ec;
    fs::create_directories(dir, ec);
    return dir;
}

// content 库：完整 questions 表 + 两题（text_id=1）
void createFullQuestionsDb(DatabaseManager& db)
{
    REQUIRE(db.executeSQL(
        "CREATE TABLE questions ("
        "id INTEGER PRIMARY KEY, text_id INTEGER, seq INTEGER, q_key TEXT, q_type TEXT, "
        "stem TEXT, options TEXT, dims TEXT, answer_index INTEGER, explanation TEXT, "
        "difficulty REAL, context TEXT, mark_start INTEGER, mark_len INTEGER);"));
    REQUIRE(db.executeSQL(
        "INSERT INTO questions (id, text_id, seq, q_key, q_type, stem, options, dims, "
        "answer_index, explanation, difficulty, context, mark_start, mark_len) VALUES "
        "(1, 1, 1, 'k1', 'shici', '题干一', '[\"A\",\"B\",\"C\",\"D\"]', '3,4,9', "
        "1, '解析一', 0.5, '原句一', 0, 2), "
        "(2, 1, 2, 'k2', 'shici', '题干二', '[\"A\",\"B\",\"C\",\"D\"]', '3,4,9', "
        "2, '解析二', 0.6, '原句二', 0, 2);"));
}

// main 库：作答流水表（取题池的排除已答子查询依赖它）
void createMainTables(DatabaseManager& db)
{
    REQUIRE(db.executeSQL(
        "CREATE TABLE quiz_attempts ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL DEFAULT 1, "
        "question_id INTEGER NOT NULL, text_id INTEGER NOT NULL, correct INTEGER NOT NULL, "
        "is_review INTEGER DEFAULT 0, is_init INTEGER DEFAULT 0, answered_at INTEGER NOT NULL);"));
}

}  // namespace

TEST_CASE("QuizRepository：ATTACH content 下取题正常、Error 与 MissingTable 可区分",
          "[repository][quiz]") {
    const std::string dir = workDir("quiz_dual_db");
    const std::string mainPath = dir + "/user.db";
    const std::string contentPath = dir + "/content.db";
    std::error_code ec;
    fs::remove(mainPath, ec);
    fs::remove(contentPath, ec);
    {
        DatabaseManager content;
        REQUIRE(content.open(contentPath));
        createFullQuestionsDb(content);
    }

    DatabaseManager db;
    REQUIRE(db.open(mainPath));
    createMainTables(db);
    REQUIRE(db.attachDatabase("content", contentPath));
    // 运行时布局：main 无 questions，未限定 SQL 解析到 content
    REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "questions"));
    REQUIRE(dbschema::tableExistsInAnySchema(db.getConnection(), "questions"));
    QuizRepository repo(&db);

    SECTION("content 挂载下正常取题/取单题/按 id 取题/摘要") {
        const QuizQuestionPool pool = repo.getUnansweredByText(1, 1, 10);
        REQUIRE(pool.status == QuizStatus::Ok);
        REQUIRE(pool.total == 2);
        REQUIRE(pool.rows.size() == 2);
        std::set<int> ids;
        for (const Row& row : pool.rows) ids.insert(static_cast<int>(row.integer("id")));
        REQUIRE(ids == std::set<int>({1, 2}));

        const QuizQuestionInfo info1 = repo.getQuestionInfo(1);
        REQUIRE(info1.status == QuizStatus::Ok);
        REQUIRE(info1.found);
        REQUIRE(info1.qKey == "k1");
        REQUIRE(info1.textId == 1);
        REQUIRE(info1.answerIndex == 1);
        REQUIRE(info1.dims == "3,4,9");
        const QuizQuestionInfo missing = repo.getQuestionInfo(999);
        REQUIRE(missing.status == QuizStatus::Ok);
        REQUIRE_FALSE(missing.found);

        const int reqIds[3] = {2, 1, 999};
        const QuizQuestions byIds = repo.getByIds(reqIds, 3, 10);
        REQUIRE(byIds.status == QuizStatus::Ok);
        REQUIRE(byIds.rows.size() == 2);
        REQUIRE(byIds.rows[0].integer("id") == 2);
        REQUIRE(byIds.rows[1].integer("id") == 1);

        // 已答排除：quiz_attempts 解析到 main，questions 解析到 content
        REQUIRE(repo.insertAttempt(1, 1, 1, 1, 0, 0, 1700000000));
        const QuizQuestionPool after = repo.getUnansweredByText(1, 1, 10);
        REQUIRE(after.status == QuizStatus::Ok);
        REQUIRE(after.total == 2);
        REQUIRE(after.rows.size() == 1);
        REQUIRE(after.rows[0].integer("id") == 2);
        const QuizQuestionPool otherUser = repo.getUnansweredByText(2, 1, 10);
        REQUIRE(otherUser.status == QuizStatus::Ok);
        REQUIRE(otherUser.rows.size() == 2);

        QuizRepository::AttemptSummary summary;
        REQUIRE(repo.attemptSummary(1, 1, summary));
        REQUIRE(summary.total == 2);
        REQUIRE(summary.answered == 1);
    }

    SECTION("content 有 questions 表但缺被查询列：Error 而非 MissingTable") {
        REQUIRE(db.executeSQL("DROP TABLE content.questions;"));
        REQUIRE(db.executeSQL("CREATE TABLE content.questions (id INTEGER PRIMARY KEY);"));
        REQUIRE(db.executeSQL("INSERT INTO content.questions (id) VALUES (1);"));
        // main 仍无 questions；content 的表可被未限定解析到 → 表“存在”
        REQUIRE_FALSE(dbschema::tableExists(db.getConnection(), "questions"));
        REQUIRE(dbschema::tableExistsInAnySchema(db.getConnection(), "questions"));

        // count 查询失败（缺 text_id）：表存在 → Error（不能误判 MissingTable）
        const QuizQuestionPool pool = repo.getUnansweredByText(1, 1, 10);
        REQUIRE(pool.status == QuizStatus::Error);
        REQUIRE(pool.rows.empty());
        // 单题查询失败（缺 q_key/text_id/answer_index/dims）：表存在 → Error
        const QuizQuestionInfo info = repo.getQuestionInfo(1);
        REQUIRE(info.status == QuizStatus::Error);
        REQUIRE_FALSE(info.found);
    }

    SECTION("真正缺表（content 与 main 均无 questions）：MissingTable") {
        REQUIRE(db.executeSQL("DROP TABLE content.questions;"));
        REQUIRE_FALSE(dbschema::tableExistsInAnySchema(db.getConnection(), "questions"));
        const QuizQuestionPool pool = repo.getUnansweredByText(1, 1, 10);
        REQUIRE(pool.status == QuizStatus::MissingTable);
        REQUIRE(pool.rows.empty());
        REQUIRE(pool.total == 0);
        const QuizQuestionInfo info = repo.getQuestionInfo(1);
        REQUIRE(info.status == QuizStatus::MissingTable);
        REQUIRE_FALSE(info.found);
    }
}