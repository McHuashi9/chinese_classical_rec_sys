// UserRepository 直接行为测试：getUser 映射/NULL/失败语义，saveUser 时间戳与旧库值回归，
// isInitialized 失败语义。均直接走仓储，不经桥 C ABI。
#include <catch_amalgamated.hpp>

#include "core/Config.h"
#include "database/DatabaseManager.h"
#include "database/UserRepository.h"
#include "models/User.h"

#include <cstdint>
#include <ctime>
#include <filesystem>
#include <string>
#include <vector>

namespace {

User makeDistinctUser()
{
    User u;
    for (int i = 0; i < 10; ++i) {
        u.setAbility(i, 0.1 + i * 0.05);
        u.setBaseAbility(i, 0.2 + i * 0.04);
        u.setQuizCount(i, i + 1);
    }
    u.setEta(0.11);
    u.setLastReadTime(static_cast<time_t>(1700000000LL));
    return u;
}

}  // namespace

TEST_CASE("UserRepository::getUser：全列映射、NULL 列保持调用方值与失败路径", "[repository][user]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    UserRepository repo(&db);

    SECTION("表未建立：查询失败返回 false 且 lastError 可用") {
        User u;
        REQUIRE_FALSE(repo.getUser(u, 1));
        REQUIRE_FALSE(db.getLastError().empty());
    }

    REQUIRE(repo.initTable());

    SECTION("无该行返回 false") {
        User u;
        REQUIRE_FALSE(repo.getUser(u, 999));
    }

    SECTION("全列映射：能力/基础能力/eta/答题数/时间戳") {
        const User expected = makeDistinctUser();
        REQUIRE(repo.saveUser(expected, 1));
        User loaded;
        REQUIRE(repo.getUser(loaded, 1));
        for (int i = 0; i < 10; ++i) {
            REQUIRE(loaded.getAbility(i) == Catch::Approx(expected.getAbility(i)));
            REQUIRE(loaded.getBaseAbility(i) == Catch::Approx(expected.getBaseAbility(i)));
            REQUIRE(loaded.getQuizCount(i) == expected.getQuizCount(i));
        }
        REQUIRE(loaded.getEta() == Catch::Approx(expected.getEta()));
        REQUIRE(loaded.getLastReadTime() == expected.getLastReadTime());
    }

    SECTION("NULL 列保持调用方传入值；非 NULL 列覆盖") {
        // 旧回调只在 argv[i] != nullptr 时赋值：NULL 列必须保持调用方原值
        REQUIRE(db.executeSQL(
            "INSERT INTO user (id, d1_ability, d1_base_ability, eta, d2_quiz_count, "
            "last_read_time) VALUES (3, NULL, NULL, NULL, NULL, NULL);"));
        User u;
        u.setAbility(0, 0.7);
        u.setBaseAbility(0, 0.6);
        u.setEta(0.12);
        u.setQuizCount(1, 5);
        u.setLastReadTime(static_cast<time_t>(1234));
        REQUIRE(repo.getUser(u, 3));
        REQUIRE(u.getAbility(0) == Catch::Approx(0.7));
        REQUIRE(u.getBaseAbility(0) == Catch::Approx(0.6));
        REQUIRE(u.getEta() == Catch::Approx(0.12));
        REQUIRE(u.getQuizCount(1) == 5);
        REQUIRE(u.getLastReadTime() == static_cast<time_t>(1234));
        // 其余列有 DEFAULT 非 NULL 值，按行内值覆盖（默认 0.0 / 0）
        REQUIRE(u.getAbility(1) == Catch::Approx(0.0));
        REQUIRE(u.getBaseAbility(1) == Catch::Approx(0.0));
        REQUIRE(u.getQuizCount(0) == 0);
    }

    SECTION("缺列的表：查询失败返回 false 且 lastError 可用") {
        DatabaseManager brokenDb;
        REQUIRE(brokenDb.open(":memory:"));
        REQUIRE(brokenDb.executeSQL("CREATE TABLE user (id INTEGER PRIMARY KEY);"));
        UserRepository brokenRepo(&brokenDb);
        User u;
        REQUIRE_FALSE(brokenRepo.getUser(u, 1));
        REQUIRE_FALSE(brokenDb.getLastError().empty());
    }

    SECTION("连接未打开返回 false") {
        DatabaseManager closedDb;
        UserRepository closedRepo(&closedDb);
        User u;
        REQUIRE_FALSE(closedRepo.getUser(u, 1));
    }
}
