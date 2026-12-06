# novel-backend

Rails API 后端。使用 Ruby 3.4.13、Rails 8.1.4.1、PostgreSQL 和 Redis。开发环境需要启动 PostgreSQL 和 Redis，并确保本机 PostgreSQL 用户有建库权限。

## 本地启动

```sh
rvm use 3.4.13
bundle install
bin/rails db:prepare
bin/rails server
```

在另一个终端运行 `bundle exec sidekiq -C config/sidekiq.yml`。确认应用已启动可执行 `curl -f http://localhost:3000/up`。定时任务定义在 `config/schedule.yml`。

在本机开发环境可打开 `/sidekiq` 查看队列和 Worker 状态。管理页面由 Rails 提供，使用 Rails 的端口。

CarrierWave 将公开上传文件存放在 `public/uploads/`，部署时需要持久化并提供该目录的静态访问。此配置适用于经过校验的公开封面等资源。私有文件需要独立存储和带授权的下载入口。

## 本地小说浏览

运行 `bin/rails server -b 127.0.0.1`，访问 [本地小说浏览器](http://127.0.0.1:3000/novel-browser)。页面只在开发环境接受本机请求，直接读取 `novels/<小说名>/` 下的设定集、大纲及章节文件。文件更新后刷新页面即可查看。

章节默认显示摘要，可切换详细正文和精简正文。在任一版本的草稿页点击「审核通过」，只会更新该版本文件头的状态和时间。详细正文的状态决定章节所在的目录标签。

在 macOS 上，摘要页的「用本地 Codex 修改摘要」可生成候选稿。启动本机 Redis、Sidekiq Worker 和支持 Responses API 的 `llama-server`。可以用此前下载的模型：

```sh
llama-server -m tmp/novel-import/runtime/qwen.gguf --host 127.0.0.1 --port 18765 --alias novel-qwen --parallel 1 --ctx-size 16384 --no-webui
bundle exec sidekiq -C config/sidekiq.yml
```

上面两个进程分别在终端运行。Worker 优先使用 `NOVEL_CODEX_COMMAND` 指定的 Codex，其次查找 `PATH`，也支持本机 VS Code Codex 扩展自带的 CLI。自定义模型端口时，在 Worker 环境中设置 `NOVEL_MODEL_PORT`。Codex 子进程的网络只允许访问该本机端口。候选稿保存在本机的 `tmp/novel-browser/rewrites/`，点击「应用候选稿」才会更新摘要文件，更新后仍需审核。

摘要有内容且正文为空时，摘要页也会显示「生成正文」。本地 Codex 依据当前摘要、设定集和大纲等内容生成正文，保存为 `drafts/NNNN.txt` 草稿，完成后自动打开正文页。生成期间如果摘要被修改或正文已有内容，任务会停止写入。

正文页的「用本地 Codex 修改正文」使用同样的候选稿流程。应用候选稿后只更新当前章正文，正文恢复为草稿，等待重新审核。


「自动写作」默认尝试 5 章，每次最多 10 章，可填写补充提示词。同一本小说同时只运行一个任务。任务依次生成并审核摘要、生成并审核正文、整体复核，最终将接受的章节一起写入本机 PostgreSQL。每个审核阶段最多自动修改两轮，复审仍有修改意见时接受当前稿件并继续，意见留在审计日志。写作版本、审核结论和阶段进度保存在本机任务表和审计表，页面可查看进度、继续失败的任务。也可以通过 Rails console 调用 `NovelWritingTask.start!(book_name: "小说目录名", count: 3, prompt: "补充方向")`，章数和提示词均可省略。

自动写作从最早的未入库章节开始，跳过数据库中已有的章号。已有摘要或正文直接进入审核，缺少的稿件由模型补写。最终入库前校验本地稿件版本，运行期间被手动改动的章节会跳过。

入库后按章号逐个给本次新增章节评分，保存总分和评分明细。单章评分失败会记录在写作审计日志里，其余章节继续评分。

逐章审核结束后，整体审核提交一份按章号排列的摘要时间线。已入库章节的摘要作为固定参照。只涉及措辞的意见修改摘要，情节调整同时修改摘要和正文，正文优先局部改写。改稿后复核本章两份稿件是否一致，发现冲突则保留上一组稿件。后续整体复核聚焦已指出的问题和相邻章节的衔接。

正文审核通过后，可在正文页手动入库到本机 PostgreSQL。入库按小说标题和章号定位，读取同章的正文、摘要和精简正文并去掉文件头。入库成功后，正文和有内容的摘要会标为已审核，文件头的更新时间会同步为入库时间。首次创建小说时自动关联「佚名」作者，已有小说沿用原作者。已入库的章节在网页上为只读。

数据库章节的发布状态为「未发布」或「已发布」。入库时设为「未发布」。发布流程留待后续对接小说平台。

章节目录的「已入库」标签从本机 PostgreSQL 分页读取章节。入库后的章节集中在该标签，打开章节可以查看数据库里的摘要、正文和精简正文。

## 环境变量

- `DATABASE_URL` 用于覆盖开发数据库连接，部署时由运行环境提供。开发默认使用本机的 `novel_backend_development`。
- `TEST_DATABASE_URL` 只指向专用测试数据库，默认使用本机的 `novel_backend_test`。
- `REDIS_URL` 用于 Rails Redis 客户端和 Sidekiq，默认是 `redis://127.0.0.1:6379/2`。给每个部署环境配置独立的 Redis 实例或数据库。
- `NOVEL_SCHEDULED_WRITING_BOOK_IDS` 是逗号分隔的小说数据库 ID，例如 `2,5`。开发环境会在启动时读取项目根目录的 `.env`，进程已有的环境变量优先。定时 Job 在每小时第 0 和 30 分钟执行，为每本空闲小说提交 2 章，遇到该小说已有待执行或运行中的任务就跳过。留空时停用定时提交。
- `CORS_ORIGINS` 是逗号分隔的前端来源列表，例如 `http://localhost:5173`。未设置时不启用跨域访问。
- `SECRET_KEY_BASE` 由生产运行环境提供。使用 Rails 加密凭据时，运行环境还需提供能解密对应文件的 `RAILS_MASTER_KEY`。

## 测试与检查

```sh
RAILS_ENV=test bin/rails db:prepare
bundle exec rspec
bundle exec rubocop
bin/rails zeitwerk:check
```

RSpec 默认使用数据库事务，并通过 WebMock 禁止真实 HTTP 请求。给需要 Redis 替身的用例加上 `:mock_redis`。需要跨连接读取已提交记录的测试组可设置 `self.use_transactional_tests = false`，再通过 `:database_rewinder` 标记该组以清理已插入的记录。

覆盖率输出到 `coverage/`。在开发环境运行 `bundle exec annotaterb models` 生成模型字段注释。
