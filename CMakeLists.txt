cmake_minimum_required(VERSION 3.28)

# 版本号唯一源 pubspec.yaml；登记为配置依赖，pubspec 变更后增量构建自动重新 configure
set(PUBSPEC_FILE "${CMAKE_CURRENT_SOURCE_DIR}/flutter_app/pubspec.yaml")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${PUBSPEC_FILE}")
file(READ "${PUBSPEC_FILE}" _PUBSPEC)
string(REGEX MATCH "version: ([0-9]+\\.[0-9]+\\.[0-9]+)" _ ${_PUBSPEC})
set(APP_VERSION ${CMAKE_MATCH_1})
project(chinese_classical_rec_sys VERSION ${APP_VERSION})

# 全局启用所有日志级别。运行时通过 spdlog::set_level 控制输出。
add_definitions(-DSPDLOG_ACTIVE_LEVEL=SPDLOG_LEVEL_DEBUG)

# 设置 C++ 标准
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# MSVC 编译选项（UTF-8 编码支持 + 告警开关）
if(MSVC)
    add_compile_options(/utf-8 /W4 /WX)
    # strncpy 截断为刻意设计（定长缓冲+手动补 \0），豁免安全 CRT 弃用告警
    add_compile_definitions(_CRT_SECURE_NO_WARNINGS)
    set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")
else()
    # GCC/Clang 告警开关（告警即错误）
    add_compile_options(-Wall -Wextra -Werror)
endif()

# 包含头文件目录
include_directories(${CMAKE_SOURCE_DIR}/include)

# 添加 spdlog 日志库（仅头文件）
include_directories(${CMAKE_SOURCE_DIR}/third_party/spdlog-1.17.0/include)

# 添加 Boost.Nowide 库（用于跨平台 UTF-8 编码支持）
# Windows 上需要编译源文件来实现 console buffer 和全局 cin/cout/cerr 对象
# 使用 standalone 模式避免 Boost 依赖
if(WIN32)
    add_library(nowide_static STATIC
        ${CMAKE_SOURCE_DIR}/third_party/nowide/src/console_buffer.cpp
        ${CMAKE_SOURCE_DIR}/third_party/nowide/src/iostream.cpp
    )
    target_include_directories(nowide_static PUBLIC
        ${CMAKE_SOURCE_DIR}/third_party/nowide/include
        ${CMAKE_SOURCE_DIR}/third_party/nowide/src
    )
else()
    # 非 Windows 平台，nowide 是 header-only
    include_directories(${CMAKE_SOURCE_DIR}/third_party/nowide/include)
endif()

# Windows 平台启用 spdlog 宽字符文件名支持
if(WIN32)
    add_compile_definitions(SPDLOG_WCHAR_FILENAMES)
endif()

# 静态编译 SQLite3
add_library(sqlite3_static STATIC
    ${CMAKE_SOURCE_DIR}/third_party/sqlite3/sqlite3.c
)
target_include_directories(sqlite3_static PUBLIC
    ${CMAKE_SOURCE_DIR}/third_party/sqlite3
)
# Ubuntu 26.04（GCC 15）在 -O3 下对第三方 sqlite3.c 报 stringop-overread；
# third_party 不参与本项目的“告警即错误”门禁，按编译器豁免该告警。
if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
    target_compile_options(sqlite3_static PRIVATE -Wno-stringop-overread)
endif()

# ─── 核心逻辑静态库 ───────────────────────────────────────────────────────────
file(GLOB_RECURSE LIB_SOURCES "src/*.cpp")
add_library(chinese_classical_lib STATIC ${LIB_SOURCES})

# 设置 PUBLIC 包含目录，使链接此库的目标自动获得头文件路径
target_include_directories(chinese_classical_lib PUBLIC
    ${CMAKE_SOURCE_DIR}/include
    ${CMAKE_SOURCE_DIR}/third_party/spdlog-1.17.0/include
)

# 链接 SQLite3
target_link_libraries(chinese_classical_lib PUBLIC sqlite3_static)

# 为静态库提供版本宏（供 Logger.cpp session 标记使用）
target_compile_definitions(chinese_classical_lib PUBLIC APP_VERSION="${CMAKE_PROJECT_VERSION}")
set_target_properties(chinese_classical_lib PROPERTIES POSITION_INDEPENDENT_CODE ON)

# Windows 平台链接 nowide（包含 cin/cout/cerr 全局对象定义）
if(WIN32)
    target_link_libraries(chinese_classical_lib PUBLIC nowide_static)
endif()

# ─── Flutter FFI 共享库 (chinese_core) ──────────────────────────────────────────

# v1.4.0 工作项 3：bridge.cpp 按域拆为 8 个 .cpp（bridge_internal.h 不入列）。
# 共享域（bridge_shared.cpp）持有 EngineState/S()/g_mtx + 跨域 helper + SqlTransaction/execRawSql，
# 必须在 chinese_core target 内编译（hidden visibility），不得下沉到 src/。
add_library(chinese_core SHARED
    "bridge/bridge_shared.cpp"
    "bridge/bridge_lifecycle.cpp"
    "bridge/bridge_user.cpp"
    "bridge/bridge_text.cpp"
    "bridge/bridge_tracker.cpp"
    "bridge/bridge_quiz.cpp"
    "bridge/bridge_history.cpp"
    "bridge/bridge_log.cpp"
)
target_include_directories(chinese_core PUBLIC
    ${CMAKE_SOURCE_DIR}/bridge
)
target_link_libraries(chinese_core PRIVATE chinese_classical_lib)

# Linux: 确保 SQLite3 以 -fPIC 编译（共享库必需）
set_target_properties(sqlite3_static PROPERTIES POSITION_INDEPENDENT_CODE ON)
set_target_properties(chinese_core PROPERTIES
    POSITION_INDEPENDENT_CODE ON
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES
)
target_compile_definitions(chinese_core PRIVATE CHINESE_CORE_EXPORTS)
target_compile_definitions(chinese_core PRIVATE APP_VERSION="${CMAKE_PROJECT_VERSION}")

# ─── 测试 ───────────────────────────────────────────────────────────────────────

# 单元测试
enable_testing()
add_subdirectory(tests)
