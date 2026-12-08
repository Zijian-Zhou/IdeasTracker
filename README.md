<p align="center"><img src="docs/logo.png" width="112" alt="logo"></p>

# IdeasTracker · 科研 Ideas

管理科研 Idea / TODO 的三端应用：**云同步服务**、**桌面端（Windows / Linux）**、**Android**。

- **端到端加密**：内容在设备上用 AES-256-GCM 加密后才上传，服务端只存密文。密钥由主密码经 Argon2id 派生。
- **本地优先**：数据保存在本机 SQLite，断网时也能完整使用，联网后自动同步。
- **可以不登录**：桌面端和手机端都能选择「仅在本机离线使用」，包括附件在内的所有功能都可用。以后登录或注册时，会询问是否把离线数据加密合并到账号并上传。
- **增量同步**：只提交发生变化的字段。打开应用时先用“版本号 + 状态哈希”判断是否已是最新，不是最新才增量拉取。冲突按字段级最后写入胜处理。
- **功能**：状态、优先级、项目分组、标签、截止日期和提醒、子任务、参考链接（支持 DOI）、加密附件（图片/PDF）、Markdown + LaTeX 正文、回收站、字段级历史版本与恢复。
- **查看 / 编辑分离**：打开条目默认是只读查看，正文直接渲染 Markdown 和公式；点右侧圆形按钮 ✎ 进入编辑，✓ 保存。新建的条目直接进入编辑模式。右侧另有一个“回到顶部”按钮。编辑时内容会自动暂存，忘了保存也不会丢。
- **导入 / 导出**：顶部工具栏的 ⇅ 按钮（设置页里也有入口）。
  - **完整备份（.zip）**：包含全部条目、项目和附件（附件为明文，请妥善保管），可在任意设备或账号导入。
  - **Markdown 导出**：便于阅读和打印，不能导入。
  - **导入**：支持 .zip 备份和旧版 .json 导出，与现有数据合并，同一条目以备份为准，只改动不同的字段。重复导入同一份备份不会产生任何修改；本机独有的条目和附件保持不变。

协议细节见 [docs/PROTOCOL.md](docs/PROTOCOL.md)。

## 安装包

编译产物在 `dist/` 下（不进 git）：

- **Windows**：`dist/windows/ideas-tracker-<版本>-windows-x64.zip`。解压后运行 `IdeasTracker/ideas_tracker.exe`，exe 需要和同目录的 DLL 及 `data/` 文件夹放在一起。
- **Android**：`dist/android/ideas-tracker-<版本>.apk`（目前为调试签名）。
- **Linux**：`dist/linux/ideas-tracker-<版本>-linux-x64.tar.gz`。

首次打开可以登录/注册，也可以选择“不登录，仅在本机离线使用”。

```
server/   FastAPI 同步服务（Python）+ 测试
app/      Flutter 客户端（Windows / Linux / Android 共用一套代码）
deploy/   Docker Compose：PostgreSQL + API + Caddy（自动 HTTPS）
buildenv/ 用 Docker 编译 Android / Linux 的构建镜像和脚本
tools/    make_logo.py：生成 logo 和各平台图标
docs/     协议文档、logo
```

## 部署云服务（VPS）

前提：一个指向 VPS 的域名，并开放 80/443 端口。

```bash
cd deploy
cp .env.example .env
# 编辑 .env：DOMAIN、IT_SECRET_KEY（openssl rand -base64 48）、POSTGRES_PASSWORD
docker compose up -d --build
curl https://你的域名/api/v1/health
```

账号注册完后，建议在 `.env` 中设置 `IT_ALLOW_REGISTRATION=false`，再执行 `docker compose up -d`。

备份：PostgreSQL 卷 `pgdata` 和附件卷 `blobs`。里面全是密文，丢失主密码和恢复密钥就无法解密。

## 本地开发

### 服务端

```bash
cd server
python -m venv .venv
.venv/Scripts/pip install -r requirements-dev.txt   # Linux/macOS: .venv/bin/pip
.venv/Scripts/python -m pytest -q                    # 25 个测试
.venv/Scripts/python -m uvicorn app.main:app --reload --port 8000
```

默认使用 SQLite（`server/data/app.db`）。配置项见 `server/app/config.py`，环境变量统一用 `IT_` 前缀。

### 客户端

Flutter SDK 已放在 `.tools/flutter`，不进 git；也可以使用你自己安装的 Flutter。

```bash
cd app
../.tools/flutter/bin/flutter pub get
../.tools/flutter/bin/flutter test                     # 加密互通、备份导入导出等单元测试
IT_TEST_SERVER=http://127.0.0.1:8000 ../.tools/flutter/bin/flutter test   # 外加真实服务器上的同步测试
../.tools/flutter/bin/flutter run -d windows
../.tools/flutter/bin/flutter build windows --release  # 输出 build/windows/x64/runner/Release/
```

**用 Docker 编译 Android APK 和 Linux 版本（无需在本机安装 Android SDK）：**

```powershell
.\buildenv\build.ps1 android   # → dist/android/ideas-tracker-<版本>.apk
.\buildenv\build.ps1 linux     # → dist/linux/ideas-tracker-<版本>-linux-x64.tar.gz
```

构建镜像（`buildenv/Dockerfile`）会固定 Flutter 3.50.1，并包含 Android SDK 37 和 Linux 桌面依赖；构建镜像时会接受 Android SDK 许可协议。Gradle 内存已调低（2 GB），以免 Docker 虚拟机内存耗尽。如果其他容器很多，建议 Android 和 Linux 分开编译。

- **Windows**：需要 Visual Studio 或 Build Tools（含 C++ 桌面开发工作负载，以及 **C++ ATL** 组件：安全存储和系统通知插件依赖它），并在“设置 → 系统 → 开发者选项”中开启**开发者模式**（Flutter 插件需要符号链接）。
- **Linux**：`sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libnotify-dev zenity`，然后运行 `flutter build linux --release`。
- **Android**：需要 Android SDK 和 JDK 17 及以上。执行 `flutter config --android-sdk <路径>`，再运行 `flutter build apk --release`。正式发布前请在 `android/app/build.gradle.kts` 中配置你自己的签名。Manifest 允许明文 HTTP，方便局域网调试；生产环境请使用 HTTPS。

**Logo / 图标**：由 `tools/make_logo.py` 绘制（需要 `pip install pillow`），运行后会重新生成 `app/assets/logo.png`、Windows 的 `app_icon.ico` 和 Android 各分辨率的启动图标。

## 安全说明

- 忘记主密码时，只能用注册时显示的**恢复密钥**重置。两者都丢失，数据永久无法解密。
- 本机数据库是明文的，依赖操作系统的磁盘加密保护。登录令牌和数据密钥保存在系统安全存储中：Windows 凭据管理器、Linux libsecret、Android Keystore。
- 导出的 .zip 备份**不加密**（附件和正文都是明文），请像对待原始资料一样保管。
- 服务端能看到的元数据：用户名、随机记录 ID、字段名、修改时间、密文大小。
