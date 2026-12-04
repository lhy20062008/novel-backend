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

CarrierWave 将公开上传文件存放在 `public/uploads/`，部署时需要持久化并提供该目录的静态访问。此配置适用于经过校验的公开封面等资源。私有文件需要独立存储和带授权的下载入口。

## 本地小说浏览

运行 `bin/rails server -b 127.0.0.1`，访问 [本地小说浏览器](http://127.0.0.1:3000/novel-browser)。页面只在开发环境接受本机请求，直接读取 `novels/<小说名>/` 下的设定集、大纲及章节文件。文件更新后刷新页面即可查看。

章节默认显示摘要，可切换详细正文和精简正文。在任一版本的草稿页点击「审核通过」，只会更新该版本文件头的状态和时间。详细正文的状态决定章节所在的目录标签。

## 环境变量

- `DATABASE_URL` 用于覆盖开发数据库连接，部署时由运行环境提供。开发默认使用本机的 `novel_backend_development`。
- `TEST_DATABASE_URL` 只指向专用测试数据库，默认使用本机的 `novel_backend_test`。
- `REDIS_URL` 用于 Rails Redis 客户端和 Sidekiq，默认是 `redis://127.0.0.1:6379/0`。给每个部署环境配置独立的 Redis 实例或数据库。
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
