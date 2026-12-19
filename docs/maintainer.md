# 维护者操作手册

> 面向维护者；普通贡献者不需要阅读。
> 本文件是**数据管线 / 数据库结构（DB Schema）/ 数据发布 / 版本发版**的权威源；构建与测试命令仍以 [README.md](../README.md) 为准。

## 环境依赖

- Python ≥ 3.10（脚本使用 PEP 604 语法）
- `numpy`、`pypinyin`（音近干扰项读音权威源；缺失自动关闭换质）
- `fonttools`（新增文章后跑 `scripts/subset_fonts.py` 时需要）
- `external/tongjiazi`（未入库素材）：缺失时音近/形近换质自动关闭，退化为纯本字池，不影响建库
- 推荐先激活 `venv/`：`source venv/bin/activate`

## 常规数据重建

输出 `build/data/classical.db` 并同步到应用资产：

```bash
# 重建前从旧库导出题目指纹 q_key→id 映射，保老用户复习数据 id 稳定（首次建库可跳过）
# 默认读 build/data/classical.db；旧库仅存在于应用资产时传 flutter_app/assets/data/classical.db
python3 scripts/project/export_question_id_map.py flutter_app/assets/data/classical.db

# 生成题库 questions.json（可选；不跑则 questions 表为空）
python3 scripts/project/generate_questions.py --json

# 有语义改题登记时先审核映射（--old-db 传重建前旧库；见“语义改题（C′ 映射）”）
python3 scripts/project/question_semantic_map.py --old-db flutter_app/assets/data/classical.db

# 建库；无 id 映射时省略 --id-map；有语义映射登记时加 --semantic-map
python3 scripts/project/init_data.py --id-map build/data/question_id_map.json

cp build/data/classical.db flutter_app/assets/data/
```

源文件解析失败、题库 0 题或全局 `q_key` 重复时，生成/建库以非零码退出且不写目标库；先修源文件，确需跳过的文件按显式白名单处理。

## 数据库结构（DB Schema）变更

严格按以下顺序执行：

```bash
# 1. 旧库 id 映射（首次建库跳过）
python3 scripts/project/export_question_id_map.py flutter_app/assets/data/classical.db

# 2. 重新生成题库
python3 scripts/project/generate_questions.py --json

# 3. 删除旧内容库并重建
rm build/data/classical.db
python3 scripts/project/init_data.py --id-map build/data/question_id_map.json

# 4. 同步到应用资产
cp build/data/classical.db flutter_app/assets/data/

# 5. 先 commit 数据变更，再运行版本号刷新并 amend
bash scripts/project/gen_db_version.sh

# 6. 显式提交 DB 文件
git add flutter_app/assets/data/classical.db flutter_app/assets/data/db_version.txt
```

若同时有语义改题，按“语义改题（C′ 映射）”登记，并在 `init_data.py` 建库时加 `--semantic-map`。

## 语义改题（C′ 映射）

改 `stem` / `answer` / `title` / `author` / `q_type` 会改变 `q_key`，自动 id-map 认领不到旧 id。需要保留旧用户记录时，在 `scripts/project/question_semantic_map.json` 登记后再重建。

### 映射文件

`scripts/project/question_semantic_map.json` 与自动生成的 `build/data/question_id_map.json` 分开维护：

```json
{
  "schema": 1,
  "entries": [
    {
      "old_id": 123,
      "old_q_key": "0123456789abcdef",
      "new_q_key": "fedcba9876543210",
      "reason": "修正题干歧义，仍为同一题"
    },
    {
      "old_id": 456,
      "old_q_key": "0123456789abcdef",
      "retired": true,
      "reason": "题目事实错误，已删除"
    }
  ]
}
```

- `old_id` / `old_q_key`：旧内容库中的 `questions.id` 与该题按旧内容现算的 q_key。
- `new_q_key`：改题后新题库中该题的 q_key；重建时新题沿用 `old_id`。
- `retired: true`：旧题已从题库删除、无后继；不分配新题。
- `reason` 必填；`new_q_key` 与 `retired` 二选一；`old_id`、`new_q_key` 在文件内唯一。

### 登记与审核

1. 生成新 `questions.json` 后写映射条目：`old_id` / `old_q_key` 取自旧库，`new_q_key` 取自新 `questions.json`。同一题再次改题时更新该条目的 `old_q_key` 与 `new_q_key`；删题时改为 `retired`。
2. 重建前用旧库审核（`--old-db` 必须是待重建前的旧内容库，如尚未被新库替换的 assets 版本）：

   ```bash
   python3 scripts/project/question_semantic_map.py --old-db flutter_app/assets/data/classical.db
   ```

   校验：旧库仍存在的 `old_id`，未生效条目的 `old_q_key` 必须与旧库一致（已生效条目按“旧库 q_key 已等于 `new_q_key`”幂等通过；若旧题内容后来作为新题重新入库，保留条目会与现役归属冲突而报错，此时应移除或更新条目）；`new_q_key` 在新题库唯一命中且不是旧库其他题的 q_key；旧 q_key 仍在新题库时不能 remap / retired；remap 不跨篇（`title` + `author` 一致）。旧库已不存在的 retired `old_id` 无法核验其历史 `old_q_key`，只能依赖历史上界（`max(questions.id)` 与 `sqlite_sequence.seq` 较大值）要求 `old_id` 不超过上界，并检查 `old_q_key` 不得是旧库现役题目的 q_key（否则会指出该 q_key 现属哪个 id）。`init_data.py` 只持 id-map，对不在 id-map 的 retired 条目只能按 `max(id-map old_id) + 不在 id-map 的 retired 条目数` 做宽松上界，不校验历史空洞；上界与现役归属校验以本预检为准，**发布前必做**。**不得在重建或拷贝后用新库替代旧库跑预检**：新库中 `old_id` 的 q_key 已等于 `new_q_key`，首次生效的 remap 会被判定为已生效，且跨篇检查失效。
3. 重建时带 `--semantic-map`：

   ```bash
   python3 scripts/project/export_question_id_map.py flutter_app/assets/data/classical.db
   python3 scripts/project/generate_questions.py --json
   python3 scripts/project/init_data.py --id-map build/data/question_id_map.json \
     --semantic-map scripts/project/question_semantic_map.json
   ```

4. 核对重建输出中的“语义映射条目”摘要与 `check_content_db.py`，再按发布流程提交与发布。

### 效果与限制

- `new_q_key` 对应新题沿用 `old_id`：用户库 `quiz_attempts` / `review_items` 的 `question_id` 不变，自动指向新题；旧作答视为已答（不重复出题），旧错题按原复习进度继续进入复习队列。remap 必须先通过旧库预检保证同篇（`title` + `author` 一致）；直接运行 `init_data.py` 不校验同篇，否则旧 `review_items.text_id` 按篇分组/过滤会失配。同篇与 `text_id` 分组的共同前提是文章集/顺序不变：`classical_text` 按文件枚举顺序插入、`text_id` 无映射，增删文章或换环境重建可能使 `text_id` 整体移位。
- `retired` 条目不分配新题；旧 `old_id` 计入尾部追加下界，不会被后续新题复用。用户库行不删除：`review_items` 悬空条目被复习列表/到期数/错题总数与文章“错题数”过滤隐藏；`quiz_attempts` 保留，文章“已答”计数仍可能统计该记录，这是当前 App 的已知口径。已退休高 id 依赖旧库 `sqlite_sequence` 保留历史高水位（`init_data.py` 重建会写入）；旧库历史空洞且 `old_q_key` 从未在旧库出现时无法识别，按历史上界放行。
- 映射条目发布后保留：再次重建时已生效条目按幂等跳过；保留 `retired` 条目可维持旧 id 不复用下界。有登记条目时必须同时提供 JSON 对象形态的 `--id-map`（`[]`/`null` 等非对象报错）；已生效 remap 在后续重建由自动 id-map 认领，首次生效的 remap 若旧 q_key 仍在新题库会被拒绝。

## 新增文章

1. 新增文章后必跑 `python3 scripts/subset_fonts.py`（需 `fonttools`；字体原文件来自 `fonts-v1` Release tag，勿删）。字体缓存默认 `~/.cache/chinese-classical-fonts`，可用 `--cache-dir` 或环境变量 `CCRS_FONT_CACHE` 指定；`HOME` 未设置/为空或缓存目录不可写时回退系统临时目录。
2. 如需随文答题，先 `python3 scripts/project/generate_questions.py --json`，再跑 `init_data.py`。
3. 题库重建必须按上面的顺序先导出旧库 id 映射，避免老用户复习数据漂移。
4. 题干、答案等 q_key 输入字段即使只做引号/空白等外观性编辑，也会改变题目身份；不要直接改文案了事：先按题库重建流程导出旧映射，改题时在 `question_semantic_map.json` 登记并随内容库一起发布新版本。

## 发布数据包

数据提交后运行：

```bash
bash scripts/project/publish_data.sh
```

一键完成：

1. 刷新 `db_version.txt`（调 `gen_db_version.sh`）并修订提交（amend）进数据提交；`SKIP_AMEND=1` 跳过版本号刷新与 amend。
2. 题库可复现性检查（`check_questions_reproducible.sh`，连跑两次生成比对哈希）；`SKIP_REPRO_CHECK=1` 跳过。
3. 内容库一致性校验（`check_content_db.py`，硬闸门：表集合 / user_version / 初始化 q_key / q_key 唯一 / 题数 / 外键完整性（`PRAGMA foreign_key_check`）/ db_version blob hash）。
4. 压缩 DB 发布为 GitHub 预发布（prerelease）。

约束：

- 数据管线改动由 CI `repro-check.yml` 串行把关：题库可复现性检查后运行数据管线测试（`tests/python/test_init_data_transaction.py` 覆盖建库事务/回滚/外键闸门；`test_pipeline_hygiene.py` 覆盖归一化、划线原句提取与失败语义；`test_question_semantic_map.py` 覆盖 C′ 映射校验与迁移/退休流程），失败会阻断该 workflow。
- 数据变更须先 commit，工作树除 `db_version.txt` 外必须干净，否则脚本拒绝。
- 客户端启动时自动检查并同步新数据包，无需发布 App 新版本。

## 版本号与发版

- 版本号唯一源：`flutter_app/pubspec.yaml`。
- 格式 `major.minor.patch`，Git tag 加 `v` 前缀。
- 发版入口：`bash scripts/project/bump_version.sh X.Y.Z`（自动同步版本号、CHANGELOG 与 `flutter_app/assets/data/announcement.md` 的 id/版本改动）；脚本用临时文件替换写盘，Linux/macOS 通用，不依赖 GNU `sed -i`。
- 公告 `id` 规则为 `v{version}`；存量旧式 `vX.Y.Z-1` 不回改，下次公告同步时替换为 `v{version}`。
- 公告作者的话维护在 `flutter_app/assets/data/announcement.md`；发版脚本只自动同步“版本改动”段，作者的话需维护者手动更新。若整理 CHANGELOG 后需要重新同步，先执行 `bash scripts/project/sync_announcement.sh X.Y.Z --dry-run` 检查 unified diff，确认后再去掉 `--dry-run` 正式写入。
- 公告同步脚本的保护测试：`python3 tests/python/test_sync_announcement.py`（验证作者的话不被覆盖、dry-run 不写盘、失败不改文件）。
- 数据独立发布用 `publish_data.sh`（tag `data-*` 预发布 + gz），**先于 App 发布**。
- 每次功能变更同时更新 `CHANGELOG.md`。

### App 发版步骤

1. 开发期间持续更新 `CHANGELOG.md`（只写用户可感知变化）。
2. 执行 `bash scripts/project/bump_version.sh X.Y.Z`：
   - 自动更新 `flutter_app/pubspec.yaml`、`flutter_app/lib/state/coordinator.dart`、`packaging/nsis/installer.nsi`
   - 在 CHANGELOG 生成 `[X.Y.Z]` 头部和版本链接
   - 自动把最新 CHANGELOG 的 Added / Changed / Fixed 同步到 `flutter_app/assets/data/announcement.md` 的“版本改动”，并更新 front matter `id`
3. 人工检查/整理 CHANGELOG 的发布描述；若改动过 CHANGELOG 文案，先跑 `bash scripts/project/sync_announcement.sh X.Y.Z --dry-run` 核对 diff，再重跑 `bash scripts/project/sync_announcement.sh X.Y.Z`。
   - 注意公告“版本改动”按 `### Added|Changed|Fixed` 下的 `- ` 条目逐条抓取，**引用块（`>`）不会进公告**；条目写太长会原样显示在 App 内公告里，压到一两句为宜。
4. **改完版本号要重新 configure**：根 `CMakeLists.txt` 与 `flutter_app/android/app/CMakeLists.txt` 都把 `flutter_app/pubspec.yaml` 登记为配置依赖，CMake 构建被触发时会重新 configure。Gradle 未把 `pubspec.yaml` 计入 `externalNativeBuild` 输入，Android 增量构建仍可能跳过 CMake 而沿用 `.cxx` 里的旧版本号，表现为 APK `versionName` 已是新版本、原生启动横幅仍是旧版本。改完版本号后本地构建/验收前执行：

   ```bash
   rm -rf flutter_app/android/app/.cxx   # Android 增量构建仍显示旧版本横幅时执行
   cmake --build build -j$(nproc) --target chinese_core
   strings build/libchinese_core.so | grep -x 'X.Y.Z'   # 应输出新版本号；库内另含 SQLite 版本串
   ```

   CI 从干净环境构建，不受此影响（纯本地陷阱）。
5. 人工编辑 `flutter_app/assets/data/announcement.md` 的作者的话（脚本不会覆盖该部分）。
6. 提交并推送 `dev`（提交信息可参考 `CONTRIBUTING.md`，例如 `release: vX.Y.Z`）。
7. 打 tag `vX.Y.Z` 并推送（tag 打在 `dev` 的发布提交上）。
8. **让 `main` 前进到该 tag**：`git switch main && git merge --ff-only vX.Y.Z && git push origin main`。
   - `main` 的语义 = **最近一次发布点**（不保证等于更早的发布点）；只在发版时前进，用 `--ff-only`，不要 `--no-ff`、不要产生合并提交。
   - 非发版期**不要**把 `dev` 合进 `main`；`main` 因此可能落后 `dev` 若干提交，这是预期状态。
   - 若 `--ff-only` 失败（`main` 有未发布提交），说明 `main` 被误改过，先查 `git log --oneline main --not dev` 再决定。
   - 推送 `main` 只触发 `flutter-build` 的 main 分支构建（`release.yml` 是 tag 专属，不会重复发版）。
9. 等待 CI 构建/发布；如使用 `gh` 可关注 release 状态：`gh run list --limit 5` / `gh run watch <id>`。
