#include <catch_amalgamated.hpp>

#include "log_redact.h"
#include "utils/Logger.h"

#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>

extern "C" {
void log_write(int level, const char* message);
void log_set_level(const char* level);
}

namespace {

struct TempLoggerDir {
    explicit TempLoggerDir(const std::string& tag)
    {
        path = std::filesystem::temp_directory_path() /
               ("chinese_core_logger_" + tag + "_" +
                std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        std::filesystem::create_directories(path);
    }

    ~TempLoggerDir()
    {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }

    std::string filePath() const
    {
        return (path / "app.log").string();
    }

    std::filesystem::path path;
};

std::string readFile(const std::filesystem::path& path)
{
    std::ifstream in(path, std::ios::binary);
    if (!in) return {};
    std::ostringstream out;
    out << in.rdbuf();
    return out.str();
}

// 返回包含 needle 的第一行；空串表示没有命中。spdlog 的 %l 输出小写级别标签
//（[debug] / [info] / [warn] / [error]），按标签断言时以小写为准。
std::string lineContaining(const std::string& content, const std::string& needle)
{
    std::istringstream in(content);
    std::string line;
    while (std::getline(in, line)) {
        if (line.find(needle) != std::string::npos) return line;
    }
    return {};
}

}  // namespace

TEST_CASE("Logger init 同目录幂等且日志写入同一文件", "[logger]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir dir("same");

    REQUIRE(Logger::getInstance().init(dir.path.string()));
    LOG_WARN("logger same dir first");
    REQUIRE(Logger::getInstance().init(dir.path.string()));
    LOG_WARN("logger same dir second");

    const auto content = readFile(dir.filePath());
    CHECK(content.find("logger same dir first") != std::string::npos);
    CHECK(content.find("logger same dir second") != std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("Logger init 异目录重建 sink", "[logger]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir first("first");
    TempLoggerDir second("second");

    REQUIRE(Logger::getInstance().init(first.path.string()));
    LOG_WARN("logger first dir");
    REQUIRE(Logger::getInstance().init(second.path.string()));
    LOG_WARN("logger second dir");

    const auto firstContent = readFile(first.filePath());
    const auto secondContent = readFile(second.filePath());
    CHECK(firstContent.find("logger first dir") != std::string::npos);
    CHECK(firstContent.find("logger second dir") == std::string::npos);
    CHECK(secondContent.find("logger second dir") != std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("Logger 异目录重建失败时保留旧 sink 并可恢复", "[logger]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir valid("valid");
    TempLoggerDir blocker("blocker");
    const auto blockerFile = blocker.path / "not_a_dir";
    {
        std::ofstream out(blockerFile);
        out << "block";
    }

    REQUIRE(Logger::getInstance().init(valid.path.string()));
    CHECK_FALSE(Logger::getInstance().init((blockerFile / "logs").string()));
    LOG_WARN("logger after failed reinit");
    CHECK(readFile(valid.filePath()).find("logger after failed reinit") !=
          std::string::npos);

    TempLoggerDir recovered("recovered");
    REQUIRE(Logger::getInstance().init(recovered.path.string()));
    LOG_WARN("logger recovered");
    CHECK(readFile(recovered.filePath()).find("logger recovered") !=
          std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("Logger 初始化失败后可在有效目录恢复", "[logger]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir blocker("blocker_first");
    const auto blockerFile = blocker.path / "not_a_dir";
    {
        std::ofstream out(blockerFile);
        out << "block";
    }
    CHECK_FALSE(Logger::getInstance().init((blockerFile / "logs").string()));

    TempLoggerDir valid("valid_after_failure");
    REQUIRE(Logger::getInstance().init(valid.path.string()));
    LOG_WARN("logger after first failure");
    CHECK(readFile(valid.filePath()).find("logger after first failure") !=
          std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("Logger INFO 日志无需显式 flush 即可在文件读到", "[logger]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir dir("info_flush");
    REQUIRE(Logger::getInstance().init(dir.path.string()));

    LOG_INFO("info tail before crash");
    // 不调用 flush：flush_on(info) 保证 INFO 及以上级别写入即落盘。
    // 若回退为 flush_on(warn) + error 路径显式 flush，本条断言应改为“ERROR 尾行
    // 可见、INFO 不保证可见”，并同步更新 Logger.h 的 flush 契约与日志文档。
    CHECK(readFile(dir.filePath()).find("info tail before crash") != std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("Logger 文件达到轮转阈值后生成 app.1.log", "[logger]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir dir("rotate");
    REQUIRE(Logger::getInstance().init(dir.path.string()));

    // 按 Logger 公开常量构造 (kRotateMaxFiles + 2) × 阈值的数据：足以生成
    // 第 kRotateMaxFiles 个历史文件并验证淘汰，且用大消息避免逐条小写入的格式开销。
    const std::string payload(64 * 1024, 'x');
    const std::size_t targetBytes =
        Logger::kRotateMaxBytes * (Logger::kRotateMaxFiles + 2);
    const std::size_t writes = targetBytes / payload.size();
    for (std::size_t i = 0; i < writes; ++i) {
        LOG_WARN("rotate {} {}", i, payload);
    }

    CHECK(std::filesystem::exists(dir.path / "app.1.log"));
    CHECK(std::filesystem::exists(dir.path / "app.log"));
    CHECK(std::filesystem::exists(
        dir.path / ("app." + std::to_string(Logger::kRotateMaxFiles) + ".log")));
    CHECK_FALSE(std::filesystem::exists(
        dir.path / ("app." + std::to_string(Logger::kRotateMaxFiles + 1) + ".log")));
    CHECK(std::filesystem::file_size(dir.path / "app.log") <= Logger::kRotateMaxBytes);
    CHECK(std::filesystem::file_size(dir.path / "app.1.log") <= Logger::kRotateMaxBytes);
    Logger::getInstance().resetForTest();
}

TEST_CASE("log_write 空消息指针以占位文本记录", "[logger][bridge]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir dir("bridge_null_message");
    REQUIRE(Logger::getInstance().init(dir.path.string()));

    log_write(1, nullptr);

    const auto line = lineContaining(readFile(dir.filePath()), "<null>");
    CHECK(line.find("[info]") != std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("log_set_level 非法值不切换级别且回执如实记录", "[logger][bridge]")
{
    Logger::getInstance().resetForTest();
    TempLoggerDir dir("bridge_invalid_level");
    REQUIRE(Logger::getInstance().init(dir.path.string()));

    // 先切到 debug，保证后续 DEBUG 级探针可见。
    log_set_level("debug");
    log_set_level("verbose");
    log_write(0, "debug-probe-after-invalid");
    // DEBUG 不触发 flush（flush_on(info)）；补一条 INFO 让前面的 DEBUG 行落盘。
    log_write(1, "flush-after-invalid");

    const auto content = readFile(dir.filePath());
    CHECK(content.find("bridge: 日志级别切换为 debug") != std::string::npos);
    CHECK(content.find("bridge: 未知日志级别 “verbose”，保持当前级别") != std::string::npos);
    CHECK(content.find("bridge: 日志级别切换为 verbose") == std::string::npos);
    CHECK(lineContaining(content, "debug-probe-after-invalid").find("[debug]") !=
          std::string::npos);

    // NULL 级别同样不崩溃、不切换级别。
    log_set_level(nullptr);
    log_write(0, "debug-probe-after-null");
    log_write(1, "flush-after-null");
    const auto afterNull = readFile(dir.filePath());
    CHECK(afterNull.find("bridge: 日志级别为 NULL，保持当前级别") != std::string::npos);
    CHECK(lineContaining(afterNull, "debug-probe-after-null").find("[debug]") !=
          std::string::npos);
    Logger::getInstance().resetForTest();
}

TEST_CASE("日志路径脱敏只保留 basename", "[logger][redact]")
{
    CHECK(bridge_log::redactPath("/home/alice/app/classical.db") ==
          "<appdata>/classical.db");
    CHECK(bridge_log::redactPath("C:\\Users\\alice\\AppData\\user.db") ==
          "<appdata>/user.db");
    CHECK(bridge_log::redactPath("") == "<path>");
}
