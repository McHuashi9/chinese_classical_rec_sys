// LearningIncrementRepository 直接行为测试（不经桥 C ABI）：
// getIncrementCount 空集/查询失败可区分、按用户与维度删除、时间戳往返。
#include <catch_amalgamated.hpp>

#include "database/DatabaseManager.h"
#include "database/LearningIncrementRepository.h"

#include <cstdint>
#include <ctime>
#include <vector>

TEST_CASE("LearningIncrementRepository：getIncrementCount 区分空集与查询失败",
          "[repository][increment]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    LearningIncrementRepository repo(&db);
    REQUIRE(repo.initTable());
    REQUIRE(repo.initTable());  // 幂等

    SECTION("空集：成功返回 true 且出参为 0") {
        int count = -1;
        REQUIRE(repo.getIncrementCount(1, count));
        REQUIRE(count == 0);
        REQUIRE(repo.getIncrementCount(42, count));
        REQUIRE(count == 0);
    }

    SECTION("按用户计数、排序取值与删除后回落") {
        REQUIRE(repo.addIncrement(1, 2, -0.03, 1000, "quiz"));
        REQUIRE(repo.addIncrement(1, 1, 0.05, 1000, "read"));
        REQUIRE(repo.addIncrement(1, 2, 0.02, 2000));  // 默认 type=read
        REQUIRE(repo.addIncrement(2, 1, 0.04, 3000, "read"));

        int c1 = -1, c2 = -1, c3 = -1;
        REQUIRE(repo.getIncrementCount(1, c1));
        REQUIRE(c1 == 3);
        REQUIRE(repo.getIncrementCount(2, c2));
        REQUIRE(c2 == 1);
        REQUIRE(repo.getIncrementCount(3, c3));
        REQUIRE(c3 == 0);

        const auto incs = repo.getAllIncrements(1);
        REQUIRE(incs.size() == 3);
        // 排序：dimension ASC, timestamp ASC
        REQUIRE(incs[0].dimension == 1);
        REQUIRE(incs[1].dimension == 2);
        REQUIRE(incs[1].timestamp == 1000);
        REQUIRE(incs[1].type == "quiz");
        REQUIRE(incs[2].timestamp == 2000);
        REQUIRE(incs[2].type == "read");
        REQUIRE(incs[2].delta == Catch::Approx(0.02));

        REQUIRE(repo.deleteIncrements({incs[0].id, incs[1].id}));
        REQUIRE(repo.getIncrementCount(1, c1));
        REQUIRE(c1 == 1);
        REQUIRE(repo.getIncrementCount(2, c2));
        REQUIRE(c2 == 1);
        // 空列表删除是成功且无副作用
        REQUIRE(repo.deleteIncrements({}));
        REQUIRE(repo.getIncrementCount(1, c1));
        REQUIRE(c1 == 1);
    }

    SECTION("deleteByDimensions：空列表成功；按用户与维度精确删除") {
        REQUIRE(repo.addIncrement(1, 1, 0.01, 1000));
        REQUIRE(repo.addIncrement(1, 2, 0.02, 1000));
        REQUIRE(repo.addIncrement(1, 3, 0.03, 1000));
        REQUIRE(repo.addIncrement(2, 1, 0.04, 1000));
        REQUIRE(repo.deleteByDimensions(1, {}));
        int c1 = -1, c2 = -1;
        REQUIRE(repo.getIncrementCount(1, c1));
        REQUIRE(c1 == 3);
        REQUIRE(repo.deleteByDimensions(1, {1, 2}));
        REQUIRE(repo.getIncrementCount(1, c1));
        REQUIRE(c1 == 1);
        REQUIRE(repo.getIncrementCount(2, c2));
        REQUIRE(c2 == 1);
    }

    SECTION("查询失败：表缺失返回 false，出参归 0（与空集可区分）") {
        REQUIRE(db.executeSQL("DROP TABLE learning_increments;"));
        int count = -1;
        REQUIRE_FALSE(repo.getIncrementCount(1, count));
        REQUIRE(count == 0);
    }

    SECTION("查询失败：连接未打开返回 false") {
        db.close();
        int count = -1;
        REQUIRE_FALSE(repo.getIncrementCount(1, count));
        REQUIRE(count == 0);
    }
}

TEST_CASE("LearningIncrementRepository：时间戳往返、NULL type 回退与失败写入",
          "[repository][increment]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    LearningIncrementRepository repo(&db);
    REQUIRE(repo.initTable());

    SECTION("int64 时间戳往返（含 >2^31；64 位 time_t 下含 2^53+1）") {
        const int64_t int32Ts = 1700000000LL;
        REQUIRE(repo.addIncrement(1, 1, 0.1, static_cast<time_t>(int32Ts)));
        if constexpr (sizeof(time_t) >= 8) {
            REQUIRE(repo.addIncrement(1, 2, 0.2, static_cast<time_t>(4102444800LL)));
            REQUIRE(repo.addIncrement(1, 3, 0.3, static_cast<time_t>(9007199254740993LL)));
        }
        const auto incs = repo.getAllIncrements(1);
        REQUIRE(!incs.empty());
        REQUIRE(static_cast<int64_t>(incs[0].timestamp) == int32Ts);
        if constexpr (sizeof(time_t) >= 8) {
            REQUIRE(incs.size() == 3);
            REQUIRE(static_cast<int64_t>(incs[1].timestamp) == 4102444800LL);
            REQUIRE(static_cast<int64_t>(incs[2].timestamp) == 9007199254740993LL);
        }
    }

    SECTION("type：默认 read；NULL 回退 read；空串保持空串") {
        REQUIRE(repo.addIncrement(1, 1, 0.1, 1000));
        REQUIRE(db.executeSQL(
            "INSERT INTO learning_increments (user_id, dimension, delta, timestamp, type) "
            "VALUES (1, 2, 0.2, 1000, NULL);"));
        REQUIRE(db.executeSQL(
            "INSERT INTO learning_increments (user_id, dimension, delta, timestamp, type) "
            "VALUES (1, 3, 0.3, 1000, '');"));
        const auto incs = repo.getAllIncrements(1);
        REQUIRE(incs.size() == 3);
        REQUIRE(incs[0].type == "read");
        REQUIRE(incs[1].type == "read");   // NULL 回退
        REQUIRE(incs[2].type.empty());      // 空串不回退
    }

    SECTION("连接未打开：写删均失败") {
        DatabaseManager closedDb;
        LearningIncrementRepository closedRepo(&closedDb);
        REQUIRE_FALSE(closedRepo.addIncrement(1, 1, 0.1, 1000));
        REQUIRE_FALSE(closedRepo.deleteIncrements({1}));
        REQUIRE_FALSE(closedRepo.deleteByDimensions(1, {1}));
    }
}