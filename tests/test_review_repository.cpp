// ReviewRepository 直接行为测试（不经桥 C ABI）：到期列表/计数/总数同源、
// 悬空过滤开关、错题入队/streak 状态流转与失败路径。
#include <catch_amalgamated.hpp>

#include "database/DatabaseManager.h"
#include "database/ReviewRepository.h"

#include <cstdint>
#include <string>
#include <vector>

namespace {

void createReviewTable(DatabaseManager& db)
{
    REQUIRE(db.executeSQL(
        "CREATE TABLE review_items ("
        "question_id INTEGER NOT NULL, "
        "user_id INTEGER NOT NULL DEFAULT 1, "
        "text_id INTEGER NOT NULL, "
        "correct_streak INTEGER DEFAULT 0, "
        "wrong_count INTEGER DEFAULT 0, "
        "next_review_at INTEGER NOT NULL, "
        "PRIMARY KEY (user_id, question_id));"));
}

void insertItem(DatabaseManager& db, int userId, int questionId, int textId, int streak,
                int wrongCount, int64_t nextReviewAt)
{
    REQUIRE(db.executeSQL(
        "INSERT INTO review_items (user_id, question_id, text_id, correct_streak, wrong_count, "
        "next_review_at) VALUES (?, ?, ?, ?, ?, ?);",
        std::vector<SqlParam>{userId, questionId, textId, streak, wrongCount, nextReviewAt}));
}

}  // namespace

TEST_CASE("ReviewRepository：到期列表、到期数与总数同源、过滤/排序/上限与失败路径",
          "[repository][review]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    createReviewTable(db);
    ReviewRepository repo(&db);

    SECTION("空集：成功且输出清空、计数为 0") {
        std::vector<ReviewItem> out;
        out.push_back(ReviewItem{});
        REQUIRE(repo.listDue(1, 0, 1000, 10, out));
        REQUIRE(out.empty());
        int count = -1;
        REQUIRE(repo.dueCount(1, 0, 1000, count));
        REQUIRE(count == 0);
        count = -1;
        REQUIRE(repo.totalCount(1, 0, count));
        REQUIRE(count == 0);
        count = -1;
        REQUIRE(repo.itemCountForText(1, 1, count));
        REQUIRE(count == 0);
    }

    SECTION("到期过滤、按篇过滤、用户隔离、排序与上限") {
        insertItem(db, 1, 1, 1, 2, 1, 100);
        insertItem(db, 1, 2, 2, 0, 3, 50);
        insertItem(db, 1, 3, 1, 1, 2, 200);
        insertItem(db, 1, 4, 1, 0, 1, 300);
        insertItem(db, 2, 1, 1, 1, 4, 50);

        std::vector<ReviewItem> out;
        REQUIRE(repo.listDue(1, 0, 150, 10, out));
        REQUIRE(out.size() == 2);
        REQUIRE(out[0].questionId == 2);  // next_review_at 升序
        REQUIRE(out[0].textId == 2);
        REQUIRE(out[0].wrongCount == 3);
        REQUIRE(out[0].nextReviewAt == 50);
        REQUIRE(out[1].questionId == 1);
        REQUIRE(out[1].correctStreak == 2);
        REQUIRE(out[1].nextReviewAt == 100);

        int count = -1;
        REQUIRE(repo.dueCount(1, 0, 150, count));
        REQUIRE(count == 2);
        count = -1;
        REQUIRE(repo.totalCount(1, 0, count));
        REQUIRE(count == 4);

        // 按篇过滤：到期/总数/现役计数口径不同（现役计数不含到期/悬空过滤）
        REQUIRE(repo.listDue(1, 1, 150, 10, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].questionId == 1);
        REQUIRE(repo.dueCount(1, 1, 150, count));
        REQUIRE(count == 1);
        REQUIRE(repo.totalCount(1, 1, count));
        REQUIRE(count == 3);
        REQUIRE(repo.itemCountForText(1, 1, count));
        REQUIRE(count == 3);
        REQUIRE(repo.listDue(1, 2, 150, 10, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].questionId == 2);
        REQUIRE(repo.dueCount(1, 2, 150, count));
        REQUIRE(count == 1);
        REQUIRE(repo.totalCount(1, 2, count));
        REQUIRE(count == 1);

        // 用户隔离
        REQUIRE(repo.listDue(2, 0, 150, 10, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].questionId == 1);
        REQUIRE(repo.dueCount(2, 0, 150, count));
        REQUIRE(count == 1);
        REQUIRE(repo.totalCount(2, 0, count));
        REQUIRE(count == 1);
        REQUIRE(repo.itemCountForText(2, 1, count));
        REQUIRE(count == 1);
        REQUIRE(repo.listDue(3, 0, 150, 10, out));
        REQUIRE(out.empty());
        REQUIRE(repo.dueCount(3, 0, 150, count));
        REQUIRE(count == 0);

        // 到期边界：next_review_at <= now
        REQUIRE(repo.listDue(1, 0, 100, 10, out));
        REQUIRE(out.size() == 2);
        REQUIRE(repo.listDue(1, 0, 99, 10, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].questionId == 2);
        REQUIRE(repo.dueCount(1, 0, 100, count));
        REQUIRE(count == 2);
        REQUIRE(repo.dueCount(1, 0, 99, count));
        REQUIRE(count == 1);

        // maxCount 截断与非法上限
        REQUIRE(repo.listDue(1, 0, 150, 1, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].questionId == 2);
        out.push_back(ReviewItem{});
        REQUIRE_FALSE(repo.listDue(1, 0, 150, 0, out));
        REQUIRE(out.empty());
        REQUIRE_FALSE(repo.listDue(1, 0, 150, -1, out));
    }

    SECTION("查询失败：表缺失返回 false，输出清空/计数归 0") {
        REQUIRE(db.executeSQL("DROP TABLE review_items;"));
        std::vector<ReviewItem> out;
        out.push_back(ReviewItem{});
        REQUIRE_FALSE(repo.listDue(1, 0, 1000, 10, out));
        REQUIRE(out.empty());
        int count = -1;
        REQUIRE_FALSE(repo.dueCount(1, 0, 1000, count));
        REQUIRE(count == 0);
        count = -1;
        REQUIRE_FALSE(repo.totalCount(1, 0, count));
        REQUIRE(count == 0);
        count = -1;
        REQUIRE_FALSE(repo.itemCountForText(1, 1, count));
        REQUIRE(count == 0);
    }

    SECTION("连接未打开：查询与写入均失败") {
        DatabaseManager closedDb;
        ReviewRepository closedRepo(&closedDb);
        std::vector<ReviewItem> out;
        REQUIRE_FALSE(closedRepo.listDue(1, 0, 1000, 10, out));
        int count = -1;
        REQUIRE_FALSE(closedRepo.dueCount(1, 0, 1000, count));
        REQUIRE(count == 0);
        REQUIRE_FALSE(closedRepo.totalCount(1, 0, count));
        REQUIRE_FALSE(closedRepo.itemCountForText(1, 1, count));
        REQUIRE_FALSE(closedRepo.upsertWrong(1, 1, 1, 1000));
        REQUIRE_FALSE(closedRepo.streak(1, 1, count));
        REQUIRE_FALSE(closedRepo.removeItem(1, 1));
        REQUIRE_FALSE(closedRepo.bumpStreak(1, 1, 1, 2000));
    }
}

TEST_CASE("ReviewRepository：upsertWrong/streak/bumpStreak/removeItem 状态流转",
          "[repository][review]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    createReviewTable(db);
    ReviewRepository repo(&db);

    SECTION("答错入队、再错累计、答对增 streak、移除") {
        REQUIRE(repo.upsertWrong(1, 10, 5, 1000));
        std::vector<Row> rows;
        REQUIRE(db.queryRows(
            "SELECT text_id, correct_streak, wrong_count, next_review_at "
            "FROM review_items WHERE user_id = 1 AND question_id = 10;",
            rows));
        REQUIRE(rows.size() == 1);
        REQUIRE(rows[0].integer("text_id") == 5);
        REQUIRE(rows[0].integer("correct_streak") == 0);
        REQUIRE(rows[0].integer("wrong_count") == 1);
        REQUIRE(rows[0].integer("next_review_at") == 1000);

        REQUIRE(repo.upsertWrong(1, 10, 5, 5000));
        REQUIRE(db.queryRows(
            "SELECT correct_streak, wrong_count, next_review_at "
            "FROM review_items WHERE user_id = 1 AND question_id = 10;",
            rows));
        REQUIRE(rows[0].integer("correct_streak") == 0);
        REQUIRE(rows[0].integer("wrong_count") == 2);
        REQUIRE(rows[0].integer("next_review_at") == 5000);

        REQUIRE(repo.bumpStreak(1, 10, 2, 9000));
        REQUIRE(db.queryRows(
            "SELECT correct_streak, wrong_count, next_review_at "
            "FROM review_items WHERE user_id = 1 AND question_id = 10;",
            rows));
        REQUIRE(rows[0].integer("correct_streak") == 2);
        REQUIRE(rows[0].integer("wrong_count") == 2);  // bumpStreak 不动 wrong_count
        REQUIRE(rows[0].integer("next_review_at") == 9000);

        int streak = -1;
        REQUIRE(repo.streak(1, 10, streak));
        REQUIRE(streak == 2);
        // 无该行：成功且 streak=0
        streak = -1;
        REQUIRE(repo.streak(1, 999, streak));
        REQUIRE(streak == 0);

        // 用户隔离：用户 2 的同题行独立
        REQUIRE(repo.upsertWrong(2, 10, 5, 1000));
        REQUIRE(repo.streak(2, 10, streak));
        REQUIRE(streak == 0);
        REQUIRE(repo.removeItem(1, 10));
        streak = -1;
        REQUIRE(repo.streak(1, 10, streak));
        REQUIRE(streak == 0);
        int count = -1;
        REQUIRE(repo.totalCount(1, 0, count));
        REQUIRE(count == 0);
        REQUIRE(repo.totalCount(2, 0, count));
        REQUIRE(count == 1);
        REQUIRE(repo.itemCountForText(2, 5, count));
        REQUIRE(count == 1);
    }

    SECTION("upsertWrong 再次答错会重置已有 streak") {
        REQUIRE(repo.upsertWrong(1, 20, 6, 1000));
        REQUIRE(repo.bumpStreak(1, 20, 3, 2000));
        REQUIRE(repo.upsertWrong(1, 20, 6, 3000));
        std::vector<Row> rows;
        REQUIRE(db.queryRows(
            "SELECT correct_streak, wrong_count, next_review_at "
            "FROM review_items WHERE user_id = 1 AND question_id = 20;",
            rows));
        REQUIRE(rows[0].integer("correct_streak") == 0);
        REQUIRE(rows[0].integer("wrong_count") == 2);
        REQUIRE(rows[0].integer("next_review_at") == 3000);
    }

    SECTION("写入失败：表缺失返回 false") {
        REQUIRE(db.executeSQL("DROP TABLE review_items;"));
        REQUIRE_FALSE(repo.upsertWrong(1, 10, 5, 1000));
        int streak = -1;
        REQUIRE_FALSE(repo.streak(1, 10, streak));
        REQUIRE(streak == 0);
        REQUIRE_FALSE(repo.removeItem(1, 10));
        REQUIRE_FALSE(repo.bumpStreak(1, 10, 1, 2000));
    }
}

TEST_CASE("ReviewRepository：悬空过滤开关与 questions 表存在性", "[repository][review]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    createReviewTable(db);
    REQUIRE(db.executeSQL("CREATE TABLE questions (id INTEGER PRIMARY KEY);"));
    REQUIRE(db.executeSQL("INSERT INTO questions (id) VALUES (10), (20);"));
    insertItem(db, 1, 10, 1, 0, 1, 100);
    insertItem(db, 1, 20, 2, 0, 1, 200);
    insertItem(db, 1, 99, 3, 0, 1, 300);  // 悬空：questions 无 id=99
    insertItem(db, 2, 99, 3, 0, 1, 50);

    ReviewRepository repo(&db);
    REQUIRE(repo.danglingFilter());  // 默认开启

    SECTION("默认开启且 questions 表存在：悬空条目被过滤") {
        std::vector<ReviewItem> out;
        REQUIRE(repo.listDue(1, 0, 1000, 10, out));
        REQUIRE(out.size() == 2);
        REQUIRE(out[0].questionId == 10);
        REQUIRE(out[1].questionId == 20);
        int count = -1;
        REQUIRE(repo.dueCount(1, 0, 1000, count));
        REQUIRE(count == 2);
        REQUIRE(repo.totalCount(1, 0, count));
        REQUIRE(count == 2);
        REQUIRE(repo.listDue(2, 0, 1000, 10, out));
        REQUIRE(out.empty());
        REQUIRE(repo.totalCount(2, 0, count));
        REQUIRE(count == 0);
        // 现役计数不套悬空过滤（与原 quiz_get_attempt_summary wrong 通道一致）
        REQUIRE(repo.itemCountForText(1, 3, count));
        REQUIRE(count == 1);
        REQUIRE(repo.itemCountForText(2, 3, count));
        REQUIRE(count == 1);
    }

    SECTION("关闭悬空过滤：可观察原始队列") {
        repo.setDanglingFilter(false);
        REQUIRE_FALSE(repo.danglingFilter());
        std::vector<ReviewItem> out;
        REQUIRE(repo.listDue(1, 0, 1000, 10, out));
        REQUIRE(out.size() == 3);
        REQUIRE(out[0].questionId == 10);
        REQUIRE(out[1].questionId == 20);
        REQUIRE(out[2].questionId == 99);
        int count = -1;
        REQUIRE(repo.dueCount(1, 0, 1000, count));
        REQUIRE(count == 3);
        REQUIRE(repo.totalCount(1, 0, count));
        REQUIRE(count == 3);
        REQUIRE(repo.listDue(2, 0, 1000, 10, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].questionId == 99);
    }

    SECTION("questions 表不存在时悬空过滤不生效（默认开启）") {
        REQUIRE(db.executeSQL("DROP TABLE questions;"));
        std::vector<ReviewItem> out;
        REQUIRE(repo.listDue(1, 0, 1000, 10, out));
        REQUIRE(out.size() == 3);
        int count = -1;
        REQUIRE(repo.dueCount(1, 0, 1000, count));
        REQUIRE(count == 3);
        REQUIRE(repo.totalCount(1, 0, count));
        REQUIRE(count == 3);
    }
}