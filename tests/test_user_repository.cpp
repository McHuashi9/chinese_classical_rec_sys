// UserRepository 直接行为测试：getUser 映射/NULL/失败语义，saveUser 时间戳与旧库值回归，
// isInitialized 失败语义。均直接走仓储，不经桥 C ABI。
#include <catch_amalgamated.hpp>

#include "core/Config.h"
#include "database/DatabaseManager.h"
#include "database/LearningIncrementRepository.h"
#include "database/ReadingHistoryRepository.h"
#include "database/UserRepository.h"
#include "models/User.h"
#include "utils/Logger.h"

#include <cstdint>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iterator>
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

// 日志脱敏用例专用：把 Logger 单例切到独立的临时日志目录，析构时 reset 并清理。
class ScopedLoggerDir {
public:
    explicit ScopedLoggerDir(const std::string& tag) : dir_(workDir(tag) + "/logs")
    {
        Logger::getInstance().resetForTest();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }
    ~ScopedLoggerDir()
    {
        Logger::getInstance().resetForTest();
        std::error_code ec;
        fs::remove_all(dir_, ec);
    }
    ScopedLoggerDir(const ScopedLoggerDir&) = delete;
    ScopedLoggerDir& operator=(const ScopedLoggerDir&) = delete;

    bool init() { return Logger::getInstance().init(dir_); }
    std::string logPath() const { return dir_ + "/app.log"; }

private:
    std::string dir_;
};

std::string readTextFile(const std::string& path)
{
    std::ifstream in(path, std::ios::binary);
    return std::string((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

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
        // NULL 列必须保持调用方传入值，不能被默认值覆盖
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

TEST_CASE("UserRepository::saveUser/getUser：last_read_time int64 往返与旧库值回归",
          "[repository][user]") {
    SECTION("int64 绑定：以 INTEGER 存储，大值不丢精度") {
        DatabaseManager db;
        REQUIRE(db.open(":memory:"));
        UserRepository repo(&db);
        REQUIRE(repo.initTable());

        const auto verifyRoundtrip = [&](int64_t ts) {
            User u;
            u.setAbility(0, 0.42);
            u.setLastReadTime(static_cast<time_t>(ts));
            REQUIRE(repo.saveUser(u, 1));

            std::vector<Row> rows;
            REQUIRE(db.queryRows(
                "SELECT typeof(last_read_time) AS t, last_read_time AS v FROM user WHERE id = 1;",
                rows));
            REQUIRE(rows.size() == 1);
            REQUIRE(rows[0].text("t") == "integer");
            REQUIRE(rows[0].integer("v") == ts);

            User loaded;
            REQUIRE(repo.getUser(loaded, 1));
            REQUIRE(static_cast<int64_t>(loaded.getLastReadTime()) == ts);
            REQUIRE(loaded.getAbility(0) == Catch::Approx(0.42));
        };

        verifyRoundtrip(0);
        verifyRoundtrip(1700000000LL);  // int32 范围内的秒级时间戳
        if constexpr (sizeof(time_t) >= 8) {
            verifyRoundtrip(4102444800LL);        // > 2^31 的秒级时间戳
            verifyRoundtrip(9007199254740993LL);  // 2^53+1：double 绑定会丢低位
        }

        // UPSERT 更新同一行，不产生重复行
        std::vector<Row> rows;
        REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM user WHERE id = 1;", rows));
        REQUIRE(rows[0].integer("n") == 1);
    }

    SECTION("旧库值回归：旧 schema 直写的 int64 时间戳可读、可再保存") {
        const std::string dir = workDir("user_ts_legacy");
        const std::string path = dir + "/legacy_user.db";
        std::error_code ec;
        fs::remove(path, ec);

        const bool wideTime = sizeof(time_t) >= 8;
        const int64_t legacyTs = wideTime ? 4102444800LL : 1700000000LL;
        const int64_t bigTs = 9007199254740993LL;  // 2^53+1

        // 旧库：只有 10 维能力 + last_read_time（其余列由 initTable 按列存在性补齐）
        DatabaseManager setup;
        REQUIRE(setup.open(path));
        REQUIRE(setup.executeSQL(
            "CREATE TABLE user (id INTEGER PRIMARY KEY, "
            "d1_ability REAL DEFAULT 0.0, d2_ability REAL DEFAULT 0.0, "
            "d3_ability REAL DEFAULT 0.0, d4_ability REAL DEFAULT 0.0, "
            "d5_ability REAL DEFAULT 0.0, d6_ability REAL DEFAULT 0.0, "
            "d7_ability REAL DEFAULT 0.0, d8_ability REAL DEFAULT 0.0, "
            "d9_ability REAL DEFAULT 0.0, d10_ability REAL DEFAULT 0.0, "
            "last_read_time INTEGER DEFAULT 0);"));
        REQUIRE(setup.executeSQL(
            "INSERT INTO user (id, d1_ability, last_read_time) VALUES (?, ?, ?);",
            std::vector<SqlParam>{1, 0.5, legacyTs}));
        if (wideTime) {
            REQUIRE(setup.executeSQL(
                "INSERT INTO user (id, last_read_time) VALUES (?, ?);",
                std::vector<SqlParam>{2, bigTs}));
        }
        setup.close();

        DatabaseManager db;
        REQUIRE(db.open(path));
        UserRepository repo(&db);
        REQUIRE(repo.initTable());

        User loaded;
        REQUIRE(repo.getUser(loaded, 1));
        REQUIRE(static_cast<int64_t>(loaded.getLastReadTime()) == legacyTs);
        if (wideTime) {
            User big;
            REQUIRE(repo.getUser(big, 2));
            REQUIRE(static_cast<int64_t>(big.getLastReadTime()) == bigTs);
        }

        // 再保存新时间戳：落库为 INTEGER，重开仍精确
        const int64_t newTs = wideTime ? 4102444801LL : 1700000001LL;
        loaded.setLastReadTime(static_cast<time_t>(newTs));
        REQUIRE(repo.saveUser(loaded, 1));
        std::vector<Row> rows;
        REQUIRE(db.queryRows(
            "SELECT typeof(last_read_time) AS t, last_read_time AS v FROM user WHERE id = 1;",
            rows));
        REQUIRE(rows.size() == 1);
        REQUIRE(rows[0].text("t") == "integer");
        REQUIRE(rows[0].integer("v") == newTs);
        db.close();

        DatabaseManager reopenedDb;
        REQUIRE(reopenedDb.open(path));
        UserRepository reopenedRepo(&reopenedDb);
        User reopened;
        REQUIRE(reopenedRepo.getUser(reopened, 1));
        REQUIRE(static_cast<int64_t>(reopened.getLastReadTime()) == newTs);
        if (wideTime) {
            User big;
            REQUIRE(reopenedRepo.getUser(big, 2));
            REQUIRE(static_cast<int64_t>(big.getLastReadTime()) == bigTs);
        }
    }
}

TEST_CASE("UserRepository::isInitialized：无行/未初始化/已初始化/查询失败可区分",
          "[repository][user]") {
    SECTION("表未建立：查询失败返回 false") {
        DatabaseManager db;
        REQUIRE(db.open(":memory:"));
        UserRepository repo(&db);
        bool initialized = true;
        REQUIRE_FALSE(repo.isInitialized(1, initialized));
        REQUIRE_FALSE(initialized);
    }

    SECTION("查询失败：缺列或连接未打开返回 false") {
        DatabaseManager brokenDb;
        REQUIRE(brokenDb.open(":memory:"));
        REQUIRE(brokenDb.executeSQL("CREATE TABLE user (id INTEGER PRIMARY KEY);"));
        UserRepository brokenRepo(&brokenDb);
        bool initialized = true;
        REQUIRE_FALSE(brokenRepo.isInitialized(1, initialized));
        REQUIRE_FALSE(initialized);

        DatabaseManager closedDb;
        UserRepository closedRepo(&closedDb);
        initialized = true;
        REQUIRE_FALSE(closedRepo.isInitialized(1, initialized));
        REQUIRE_FALSE(initialized);
    }

    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    UserRepository repo(&db);
    REQUIRE(repo.initTable());
    // 档案继承会复制各历史表，测试按真实启动顺序建齐用户域表
    ReadingHistoryRepository historyRepo(&db);
    LearningIncrementRepository incrementRepo(&db);
    REQUIRE(historyRepo.initTable());
    REQUIRE(incrementRepo.initTable());

    SECTION("无该行：查询成功且 initialized=false（空集不是失败）") {
        bool initialized = true;
        REQUIRE(repo.isInitialized(999, initialized));
        REQUIRE_FALSE(initialized);
    }

    SECTION("行存在但 initialized=0 → 成功且 false；setInitialized 后 true") {
        REQUIRE(repo.saveUser(User{}, 1));
        bool initialized = true;
        REQUIRE(repo.isInitialized(1, initialized));
        REQUIRE_FALSE(initialized);
        REQUIRE(repo.setInitialized(1));
        REQUIRE(repo.isInitialized(1, initialized));
        REQUIRE(initialized);
        // 非 0 值（历史脏值）按已初始化处理
        REQUIRE(db.executeSQL("UPDATE user SET initialized = 2 WHERE id = 1;"));
        initialized = false;
        REQUIRE(repo.isInitialized(1, initialized));
        REQUIRE(initialized);
    }

    SECTION("createProfileInherit：源档案未初始化拒绝，初始化后成功且新档案已初始化") {
        int sourceId = 0;
        REQUIRE(repo.createProfile("源档案", sourceId));
        REQUIRE(sourceId > 0);
        int inheritId = 0;
        REQUIRE_FALSE(repo.createProfileInherit("继承档案", sourceId, inheritId));
        bool initialized = true;
        REQUIRE(repo.isInitialized(sourceId, initialized));
        REQUIRE_FALSE(initialized);
        REQUIRE(repo.setInitialized(sourceId));
        REQUIRE(repo.createProfileInherit("继承档案", sourceId, inheritId));
        REQUIRE(inheritId > sourceId);
        initialized = false;
        REQUIRE(repo.isInitialized(inheritId, initialized));
        REQUIRE(initialized);
    }
}

TEST_CASE("UserRepository：档案名失败日志脱敏（不输出档案名内容）",
          "[repository][user][logger]") {
    ScopedLoggerDir loggerDir("profile_log_redact");
    REQUIRE(loggerDir.init());

    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    UserRepository repo(&db);
    REQUIRE(repo.initTable());
    // 档案继承会复制各历史表，按真实启动顺序建齐用户域表
    ReadingHistoryRepository historyRepo(&db);
    LearningIncrementRepository incrementRepo(&db);
    REQUIRE(historyRepo.initTable());
    REQUIRE(incrementRepo.initTable());

    const std::string dupName = "重名探针_Alpha_7f3a";
    const std::string dupInheritName = "继承重名探针_Beta_8b4c";
    const std::string limitName = "超限探针_Gamma_9c5d";
    const std::string limitInheritName = "继承超限探针_Delta_0e6f";

    int outId = 0;
    // createProfile 重名拒绝
    REQUIRE(repo.createProfile(dupName, outId));
    REQUIRE_FALSE(repo.createProfile(dupName, outId));

    // createProfileInherit 重名拒绝（源档案先初始化；同名档案先存在）
    int sourceId = 0;
    REQUIRE(repo.createProfile("日志源档案", sourceId));
    REQUIRE(repo.setInitialized(sourceId));
    REQUIRE(repo.createProfile(dupInheritName, outId));
    REQUIRE_FALSE(repo.createProfileInherit(dupInheritName, sourceId, outId));

    // 补满到上限：createProfile / createProfileInherit 均触发上限拒绝
    int profileCount = 3;
    while (profileCount < kMaxProfiles) {
        REQUIRE(repo.createProfile("填充档案_" + std::to_string(profileCount), outId));
        ++profileCount;
    }
    REQUIRE_FALSE(repo.createProfile(limitName, outId));
    REQUIRE_FALSE(repo.createProfileInherit(limitInheritName, sourceId, outId));

    // WARN 及以上级别写入即 flush，可直接读日志文件
    const std::string log = readTextFile(loggerDir.logPath());
    REQUIRE_FALSE(log.empty());
    REQUIRE(log.find("createProfile 重名拒绝") != std::string::npos);
    REQUIRE(log.find("createProfileInherit 重名拒绝") != std::string::npos);
    REQUIRE(log.find("createProfile 已达上限") != std::string::npos);
    REQUIRE(log.find("createProfileInherit 已达上限") != std::string::npos);
    // 档案名内容不得进入日志
    REQUIRE(log.find(dupName) == std::string::npos);
    REQUIRE(log.find(dupInheritName) == std::string::npos);
    REQUIRE(log.find(limitName) == std::string::npos);
    REQUIRE(log.find(limitInheritName) == std::string::npos);
    REQUIRE(log.find("填充档案") == std::string::npos);
}
