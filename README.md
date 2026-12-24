<p align="center"><img src="docs/logo.png" width="112" alt="logo"></p>

# IdeasTracker

管理科研 Idea / TODO 的多端应用：**服务器（Django：同步 API + 管理后台 + 网页版）**、**桌面端（Windows / Linux）**、**Android**、**网页版**。

- **端到端加密**：内容在设备上用 AES-256-GCM 加密后才上传，服务端只存密文。密钥由主密码经 Argon2id 派生。
- **本地优先**：数据保存在本机 SQLite（网页版保存在浏览器的 IndexedDB），断网时也能完整使用，联网后自动同步。
- **可以不登录**：所有客户端都能选择「仅在本机离线使用」，包括附件在内的所有功能都可用。以后登录或注册时，会询问是否把离线数据加密合并到账号并上传。
- **增量同步**：只提交发生变化的字段。打开应用时先用“版本号 + 状态哈希”判断是否已是最新，不是最新才增量拉取。冲突按字段级最后写入胜处理。
- **功能**：状态、优先级、项目分组、标签、截止日期和提醒、子任务、参考链接（支持 DOI）、加密附件（图片/PDF）、Markdown + LaTeX 正文、回收站、字段级历史版本与恢复。
- **查看 / 编辑分离**：打开条目默认是只读查看，正文直接渲染 Markdown 和公式。右侧有三个圆形按钮：✎ 修改 / ✓ 保存、🗑 删除（移到回收站，可撤销）、回到顶部。新建的条目直接进入编辑模式；编辑时内容会自动暂存。
- **导入 / 导出**：顶部工具栏的 ⇅ 按钮（设置页里也有入口）。
  - **完整备份（.zip）**：包含全部条目、项目和附件（附件为明文，请妥善保管），可在任意设备或账号导入。
  - **Markdown 导出**：便于阅读和打印，不能导入。
  - **导入**：支持 .zip 备份和旧版 .json 导出，与现有数据合并，同一条目以备份为准，只改动不同的字段。重复导入同一份备份不会产生任何修改；本机独有的条目和附件保持不变。
- **账号安全**：注册需要管理员下发的**一次性注册码**；设置里可以**重新生成恢复密钥**（需输入当前密码，旧恢复密钥立即失效）。

协议细节见 [docs/PROTOCOL.md](docs/PROTOCOL.md)。

```
server/   Django 服务器：同步 API、管理后台、网页版托管 + 测试
app/      Flutter 客户端（Windows / Linux / Android / Web 共用一套代码）
deploy/   Docker Compose：PostgreSQL + 服务器 + Caddy（自动 HTTPS）
buildenv/ 用 Docker 编译 Android / Linux / 网页版的构建镜像和脚本
docs/     协议文档、logo
```

## 安装包

编译产物在 `dist/` 下（不进 git）：

- **Windows**：`dist/windows/ideas-tracker-<版本>-windows-x64.zip`。解压后运行 `IdeasTracker/IdeasTracker.exe`，exe 需要和同目录的 DLL 及 `data/` 文件夹放在一起。
- **Android**：`dist/android/ideas-tracker-<版本>.apk`（目前为调试签名）。
- **Linux**：`dist/linux/ideas-tracker-<版本>-linux-x64.tar.gz`。
- **网页版**：`dist/web/`，同时复制到 `server/webapp/`，随服务器镜像一起部署。

首次打开可以登录 / 注册（需要注册码），也可以选择“不登录，仅在本机离线使用”。

## 部署服务器（VPS）

前提：一个指向 VPS 的域名，并开放 80/443 端口。

```bash
# 可选：先编译网页版（在开发机上执行，结果会放进 server/webapp/）
.\buildenv\build.ps1 web

cd deploy
cp .env.example .env
# 编辑 .env：DOMAIN、IT_SECRET_KEY（openssl rand -base64 48）、POSTGRES_PASSWORD、
#            IT_ADMIN_USERNAME / IT_ADMIN_PASSWORD（管理后台账号，首次启动时自动创建）
docker compose up -d --build
curl https://你的域名/api/v1/health
```

启动时会自动执行数据库迁移、创建管理员账号，并清理过期的历史记录和令牌。

### 管理后台：`https://你的域名/admin/`

- **概览**：用户数、近 7 天活跃、加密记录数、附件占用、可用注册码；网页版和注册的开关状态。
- **注册码**：「批量生成注册码」可以一次生成多个，可填备注（例如发给谁）和有效天数；每个注册码只能注册一个账号。列表里能看到每个码是否已用、被谁用了。也可以在服务器上运行 `python manage.py make_invites 5 --note 实验室 --days 30`。
- **用户**：查看注册时间、最近同步、记录数、附件占用、已登录设备；可以**停用 / 启用**用户（停用后无法登录和同步，数据保留）、让用户的所有设备重新登录、删除用户（连同全部数据和附件）。
  数据端到端加密，管理员看不到内容，也无法替用户重置密码；用户忘记密码只能用恢复密钥自助找回。
- **站点设置**：
  - **开启网页版**：开启后，访问 `https://你的域名/` 就是网页版，可以在浏览器里完成和客户端相同的操作。关闭时根地址只显示提示页。
  - **开放注册**：关闭后即使持有注册码也不能注册。

备份：PostgreSQL 卷 `pgdata` 和附件卷 `blobs`。里面全是密文，丢失主密码和恢复密钥就无法解密。

## 本地开发

### 服务端

本地开发时先设置 `IT_DEBUG=1`（PowerShell：`$env:IT_DEBUG="1"`）；非 Debug 部署必须配置至少 32 字节的随机 `IT_SECRET_KEY`。

```bash
cd server
python -m venv .venv
.venv/Scripts/pip install -r requirements-dev.txt   # Linux/macOS: .venv/bin/pip
.venv/Scripts/python -m pytest -q                    # 33 个测试
.venv/Scripts/python manage.py migrate
.venv/Scripts/python manage.py createsuperuser       # 管理后台账号
.venv/Scripts/python manage.py make_invites 3        # 打印 3 个注册码
.venv/Scripts/python manage.py runserver 8000
```

默认使用 SQLite（`server/data/app.db`）。配置项见 `server/ideastracker/settings.py`，环境变量统一用 `IT_` 前缀（`IT_DATABASE_URL`、`IT_SECRET_KEY`、`IT_DATA_DIR`、`IT_WEB_DIR`、`IT_ALLOWED_HOSTS` 等）。

### 客户端

Flutter SDK 已放在 `.tools/flutter`，不进 git；也可以使用你自己安装的 Flutter。

```bash
cd app
../.tools/flutter/bin/flutter pub get
../.tools/flutter/bin/flutter test                     # 加密互通、备份导入导出等单元测试
# 外加真实服务器上的同步测试（需要 3 个未使用的注册码）：
IT_TEST_SERVER=http://127.0.0.1:8000 IT_TEST_INVITES="XXXX-XXXX-XXXX ..." ../.tools/flutter/bin/flutter test
../.tools/flutter/bin/flutter run -d windows
../.tools/flutter/bin/flutter build windows --release  # 输出 build/windows/x64/runner/Release/
```

**用 Docker 编译 Android APK、Linux 版本和网页版（无需在本机安装 Android SDK）：**

```powershell
.\buildenv\build.ps1 android   # → dist/android/ideas-tracker-<版本>.apk
.\buildenv\build.ps1 linux     # → dist/linux/ideas-tracker-<版本>-linux-x64.tar.gz
.\buildenv\build.ps1 web       # → dist/web/，并复制到 server/webapp/
```

构建镜像（`buildenv/Dockerfile`）会固定 Flutter 3.50.1，并包含 Android SDK 37 和 Linux 桌面依赖；构建镜像时会接受 Android SDK 许可协议。Gradle 内存已调低（2 GB），以免 Docker 虚拟机内存耗尽。如果其他容器很多，建议分开编译。

- **Windows**：需要 Visual Studio 或 Build Tools（含 C++ 桌面开发工作负载，以及 **C++ ATL** 组件：安全存储和系统通知插件依赖它），并在“设置 → 系统 → 开发者选项”中开启**开发者模式**（Flutter 插件需要符号链接）。
- **Linux**：`sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libnotify-dev zenity`，然后运行 `flutter build linux --release`。
- **Android**：需要 Android SDK 和 JDK 17 及以上。执行 `flutter config --android-sdk <路径>`，再运行 `flutter build apk --release`。正式发布前请在 `android/app/build.gradle.kts` 中配置你自己的签名。Manifest 允许明文 HTTP，方便局域网调试；生产环境请使用 HTTPS。
- **网页版**：`flutter build web --release --wasm`。SQLite 的 WebAssembly 文件 `web/sqlite3.wasm` 来自 sqlite3 包对应版本（3.9.2）的 GitHub release，升级 sqlite3 包时要一起更新。网页版需要 HTTPS（或 localhost）才能使用浏览器的安全存储和加密接口。

## 安全说明

- 忘记主密码时，只能用**恢复密钥**重置。恢复密钥丢了但还记得密码，可以在设置里重新生成。密码和恢复密钥都丢失，数据永久无法解密。
- 本机数据库字段和附件缓存以 AES-256-GCM 加密后落盘；账号空间使用数据密钥，离线空间密钥保存在系统安全存储中（Windows 凭据管理器、Linux libsecret、Android Keystore）。旧版明文数据会在解锁后迁移。外部程序打开附件时会在临时目录产生短暂的明文副本。
- 网页版必须在线登录；凭证只保留在当前页面内存，不写入浏览器存储。IndexedDB 中的账号数据和附件均加密；旧版网页离线数据需登录后合并到账号，合并后清除旧副本。
- 导出的 .zip 备份**不加密**（附件和正文都是明文），请像对待原始资料一样保管。
- 服务端能看到的元数据：用户名、随机记录 ID、字段名、修改时间、密文大小。

## 许可证

[MIT](LICENSE)
