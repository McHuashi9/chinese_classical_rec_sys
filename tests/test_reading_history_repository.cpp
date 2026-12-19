// ReadingHistoryRepository 直接行为测试（不经桥 C ABI）：
// 阅读记录/计数、已读标记去重隔离、旧 text_tracking 主键迁移与失败路径。
#include <catch_amalgamated.hpp>

#include "database/DatabaseManager.h"
#include "database/ReadingHistoryRepository.h"

#include <cstdint>
#include <ctime>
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

}  // namespace

TEST_CASE("ReadingHistoryRepository：阅读记录读写、倒序/上限、计数与时间戳精度",
          "[repository][history]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    ReadingHistoryRepository repo(&db);
    REQUIRE(repo.initTable());
    REQUIRE(repo.initTable());  // 幂等

    SECTION("空集：成功且输出清空、计数为 0") {
        std::vector<ReadingRecord> out;
        ReadingRecord stale{};
        stale.id = 99;
        out.push_back(stale);
        REQUIRE(repo.getRecentRecords(1, 10, out));
        REQUIRE(out.empty());
        int count = -1;
        REQUIRE(repo.getTotalReadCount(1, count));
        REQUIRE(count == 0);
    }

    SECTION("按用户隔离、按时间戳倒序、limit 截断") {
        REQUIRE(repo.addRecord(1, 1, 30.5, 1000));
        REQUIRE(repo.addRecord(1, 2, 60.0, 3000));
        REQUIRE(repo.addRecord(1, 1, 15.0, 2000));
        REQUIRE(repo.addRecord(2, 3, 90.0, 4000));

        std::vector<ReadingRecord> out;
        REQUIRE(repo.getRecentRecords(1, 10, out));
        REQUIRE(out.size() == 3);
        REQUIRE(out[0].textId == 2);
        REQUIRE(out[0].readTime == Catch::Approx(60.0));
        REQUIRE(out[0].timestamp == 3000);
        REQUIRE(out[0].id > 0);
        REQUIRE(out[1].textId == 1);
        REQUIRE(out[1].readTime == Catch::Approx(15.0));
        REQUIRE(out[1].timestamp == 2000);
        REQUIRE(out[2].textId == 1);
        REQUIRE(out[2].readTime == Catch::Approx(30.5));
        REQUIRE(out[2].timestamp == 1000);

        REQUIRE(repo.getRecentRecords(1, 2, out));
        REQUIRE(out.size() == 2);
        REQUIRE(out[0].textId == 2);
        REQUIRE(out[1].timestamp == 2000);
        REQUIRE(repo.getRecentRecords(1, 1, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].textId == 2);

        REQUIRE(repo.getRecentRecords(2, 10, out));
        REQUIRE(out.size() == 1);
        REQUIRE(out[0].textId == 3);
        REQUIRE(repo.getRecentRecords(3, 10, out));
        REQUIRE(out.empty());

        int c1 = -1, c2 = -1, c3 = -1;
        REQUIRE(repo.getTotalReadCount(1, c1));
        REQUIRE(c1 == 3);
        REQUIRE(repo.getTotalReadCount(2, c2));
        REQUIRE(c2 == 1);
        REQUIRE(repo.getTotalReadCount(3, c3));
        REQUIRE(c3 == 0);
    }

    SECTION("int64 时间戳往返：>2^31 与 2^53+1 不丢精度") {
        REQUIRE(repo.addRecord(1, 1, 10.0, static_cast<time_t>(1700000000LL)));
        if constexpr (sizeof(time_t) >= 8) {
            REQUIRE(repo.addRecord(1, 2, 20.0, static_cast<time_t>(4102444800LL)));
            REQUIRE(repo.addRecord(1, 3, 30.0, static_cast<time_t>(9007199254740993LL)));
            std::vector<ReadingRecord> out;
            REQUIRE(repo.getRecentRecords(1, 10, out));
            REQUIRE(out.size() == 3);
            REQUIRE(out[0].textId == 3);
            REQUIRE(static_cast<int64_t>(out[0].timestamp) == 9007199254740993LL);
            REQUIRE(out[1].textId == 2);
            REQUIRE(static_cast<int64_t>(out[1].timestamp) == 4102444800LL);
            REQUIRE(out[2].textId == 1);
            REQUIRE(static_cast<int64_t>(out[2].timestamp) == 1700000000LL);
        } else {
            std::vector<ReadingRecord> out;
            REQUIRE(repo.getRecentRecords(1, 10, out));
            REQUIRE(out.size() == 1);
            REQUIRE(static_cast<int64_t>(out[0].timestamp) == 1700000000LL);
        }
    }

    SECTION("查询失败：表缺失返回 false，输出清空/计数归 0") {
        REQUIRE(db.executeSQL("DROP TABLE reading_history;"));
        std::vector<ReadingRecord> out;
        ReadingRecord stale{};
        stale.id = 99;
        out.push_back(stale);
        REQUIRE_FALSE(repo.getRecentRecords(1, 10, out));
        REQUIRE(out.empty());
        int count = -1;
        REQUIRE_FALSE(repo.getTotalReadCount(1, count));
        REQUIRE(count == 0);
    }
}

TEST_CASE("ReadingHistoryRepository：markAsTracked/getTrackedTextIds 去重、隔离与失败",
          "[repository][history]") {
    DatabaseManager db;
    REQUIRE(db.open(":memory:"));
    ReadingHistoryRepository repo(&db);
    REQUIRE(repo.initTable());

    SECTION("空集成功；同文去重；按用户隔离") {
        std::vector<int> ids;
        ids.push_back(99);
        REQUIRE(repo.getTrackedTextIds(1, ids));
        REQUIRE(ids.empty());

        REQUIRE(repo.markAsTracked(1, 5));
        REQUIRE(repo.markAsTracked(1, 5));  // 重复标记幂等
        REQUIRE(repo.markAsTracked(1, 7));
        REQUIRE(repo.markAsTracked(2, 5));

        REQUIRE(repo.getTrackedTextIds(1, ids));
        REQUIRE(std::set<int>(ids.begin(), ids.end()) == std::set<int>({5, 7}));
        REQUIRE(repo.getTrackedTextIds(2, ids));
        REQUIRE(ids == std::vector<int>({5}));
        REQUIRE(repo.getTrackedTextIds(3, ids));
        REQUIRE(ids.empty());
    }

    SECTION("查询/写入失败：表缺失返回 false") {
        REQUIRE(db.executeSQL("DROP TABLE text_tracking;"));
        std::vector<int> ids;
        ids.push_back(99);
        REQUIRE_FALSE(repo.getTrackedTextIds(1, ids));
        REQUIRE(ids.empty());
        REQUIRE_FALSE(repo.markAsTracked(1, 5));
    }

    SECTION("连接未打开：全部方法失败") {
        DatabaseManager closedDb;
        ReadingHistoryRepository closedRepo(&closedDb);
        std::vector<ReadingRecord> out;
        REQUIRE_FALSE(closedRepo.getRecentRecords(1, 10, out));
        int count = -1;
        REQUIRE_FALSE(closedRepo.getTotalReadCount(1, count));
        REQUIRE(count == 0);
        REQUIRE_FALSE(closedRepo.addRecord(1, 1, 10.0, 1000));
        REQUIRE_FALSE(closedRepo.markAsTracked(1, 1));
        std::vector<int> ids;
        REQUIRE_FALSE(closedRepo.getTrackedTextIds(1, ids));
    }
}

TEST_CASE("ReadingHistoryRepository：initTable 迁移旧 text_tracking 并保留数据",
          "[repository][history][migration]") {
    SECTION("旧表无 user_id：数据归入默认档案 user_id=1") {
        const std::string dir = workDir("history_legacy_nouser");
        const std::string path = dir + "/legacy_nouser.db";
        std::error_code ec;
        fs::remove(path, ec);
        {
            DatabaseManager setup;
            REQUIRE(setup.open(path));
            REQUIRE(setup.executeSQL(
                "CREATE TABLE text_tracking (text_id INTEGER PRIMARY KEY, "
                "tracked_at INTEGER NOT NULL);"));
            REQUIRE(setup.executeSQL(
                "INSERT INTO text_tracking (text_id, tracked_at) VALUES (5, 111), (6, 222);"));
            setup.close();
        }
        DatabaseManager db;
        REQUIRE(db.open(path));
        ReadingHistoryRepository repo(&db);
        REQUIRE(repo.initTable());
        std::vector<Row> rows;
        REQUIRE(db.queryRows(
            "SELECT user_id, text_id, tracked_at FROM text_tracking ORDER BY text_id;", rows));
        REQUIRE(rows.size() == 2);
        REQUIRE(rows[0].integer("user_id") == 1);
        REQUIRE(rows[0].integer("text_id") == 5);
        REQUIRE(rows[0].integer("tracked_at") == 111);
        REQUIRE(rows[1].integer("user_id") == 1);
        REQUIRE(rows[1].integer("text_id") == 6);
        REQUIRE(rows[1].integer("tracked_at") == 222);
        std::vector<int> ids;
        REQUIRE(repo.getTrackedTextIds(1, ids));
        REQUIRE(std::set<int>(ids.begin(), ids.end()) == std::set<int>({5, 6}));
        // 重复 initTable 幂等：不重复迁移、不丢数据
        REQUIRE(repo.initTable());
        REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM text_tracking;", rows));
        REQUIRE(rows[0].integer("n") == 2);
    }

    SECTION("旧表单列主键但含 user_id：迁移为复合主键并保留 user_id") {
        const std::string dir = workDir("history_legacy_userid");
        const std::string path = dir + "/legacy_userid.db";
        std::error_code ec;
        fs::remove(path, ec);
        {
            DatabaseManager setup;
            REQUIRE(setup.open(path));
            REQUIRE(setup.executeSQL(
                "CREATE TABLE text_tracking (user_id INTEGER NOT NULL DEFAULT 1, "
                "text_id INTEGER PRIMARY KEY, tracked_at INTEGER NOT NULL);"));
            REQUIRE(setup.executeSQL(
                "INSERT INTO text_tracking (user_id, text_id, tracked_at) VALUES (2, 7, 333);"));
            setup.close();
        }
        DatabaseManager db;
        REQUIRE(db.open(path));
        ReadingHistoryRepository repo(&db);
        REQUIRE(repo.initTable());
        std::vector<Row> rows;
        REQUIRE(db.queryRows(
            "SELECT user_id, text_id, tracked_at FROM text_tracking ORDER BY text_id;", rows));
        REQUIRE(rows.size() == 1);
        REQUIRE(rows[0].integer("user_id") == 2);
        REQUIRE(rows[0].integer("text_id") == 7);
        REQUIRE(rows[0].integer("tracked_at") == 333);
        // 复合主键生效：不同用户可追踪同一 text_id
        REQUIRE(repo.markAsTracked(1, 7));
        REQUIRE(db.queryRows("SELECT COUNT(*) AS n FROM text_tracking;", rows));
        REQUIRE(rows[0].integer("n") == 2);
    }
}