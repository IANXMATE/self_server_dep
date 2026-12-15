# Self Server Deployment

个人云服务器部署与日常管理指南：在一台轻量 Ubuntu 云服务器上运行 Codex 定时信息查询、腾讯云资源监控，并通过 PushMe 将报告和监控结果发送到 Android 手机。

项目仓库：[IANXMATE/self_server_dep](https://github.com/IANXMATE/self_server_dep)

不需要 Docker、数据库、桌面环境或额外的 OpenAI API Key。日常只需要修改两个配置文件，无须学习 systemd 或修改调度脚本。

> **首次使用 / 更换服务器：** 直接从下方 [从零部署](#2-从零部署) 开始。已经部署完成的用户，可以直接查看 [自定义定时报告](#4-自定义定时报告) 和 [日常管理](#6-日常管理)。

## 目录

- [1. 可以做什么](#1-可以做什么)
- [2. 从零部署](#2-从零部署)
- [3. 配置密钥与云服务器信息](#3-配置密钥与云服务器信息)
- [4. 自定义定时报告](#4-自定义定时报告)
- [5. 自定义资源监控](#5-自定义资源监控)
- [6. 日常管理](#6-日常管理)
- [7. 更换服务器与迁移](#7-更换服务器与迁移)
- [8. 更新项目与保存配置](#8-更新项目与保存配置)
- [9. 常见问题](#9-常见问题)

## 1. 可以做什么

| 功能 | 说明 | 仓库默认配置 |
| --- | --- | --- |
| AI 定时报告 | 使用已登录 ChatGPT 的 Codex CLI 查询公开信息，并生成中文 Markdown 报告 | 北京时间 09:00、15:00、21:00 |
| 自定义查询 | 每个任务可有独立标题、Prompt 和开关，每个任务会单独调用 Codex、单独推送 | 卓威 EC-EW 发布动态；OpenAI 与 Codex 动态 |
| 资源监控 | 查询腾讯云轻量应用服务器的 CPU、内存、磁盘、公网出入带宽、流量包 | 每 30 分钟监控一次 |
| 图表通知 | CPU、内存、磁盘、流量包分别以图表展示，并提供资源详情 | PushMe 图表 / 文本 |
| 调度状态 | 独立显示 Codex 定时任务开关与当前任务状态 | 已开启为绿色加粗，其他调度状态为红色 |
| 自动运行 | 支持 SSH、VS Code 断开后继续运行；重启服务器后恢复已启用的定时器 | 启动后生效 |
| 通知历史 | 在 PushMe 客户端查看已收到的报告，历史保留行为取决于客户端 | 项目不另建历史数据库 |

### 部署条件

- 一台 Ubuntu **24.04 LTS 或 26.04 LTS** 服务器（x86_64/amd64 或 aarch64/arm64），使用支持 systemd 的正常云服务器镜像。
- 一个可以 SSH 连接服务器、拥有 sudo 权限的普通用户，例如 `ubuntu`。
- 服务器能访问 GitHub、ChatGPT/Codex 服务、PushMe；启用腾讯云监控时还需要能访问腾讯云 API。
- Android 手机安装 PushMe，并完成接收端配置。
- 启用 AI 报告时：ChatGPT 账号必须支持 Codex，且所选模型和推理档位对当前账号可用。调用使用对应账号的 Codex 使用额度，不保证无限或免费。
- 启用腾讯云监控时：需要腾讯云 **轻量应用服务器（Lighthouse）** 及拥有相应查询权限的 API 密钥。

2 核 4 GB 是已实际运行的配置。AI 推理由远端服务完成，本机不是大模型推理服务器。当前项目无需额外开放 HTTP/HTTPS 入站端口；保留用于管理的 SSH 入口即可。如果满足前述部署条件，可以部署到其他厂商的 Ubuntu 云服务器上，但腾讯云监控始终查询配置中的 Lighthouse 实例，不会自动监控其他厂商的主机。

### 需要认识的文件

```text
self_server_dep/
├── bootstrap_ubuntu.sh                # 基础环境安装
├── bootstrap_services.sh              # Codex CLI 安装与 PATH 配置
├── bootstrap_scheduler.sh             # 启停调度、查看状态、手动执行
├── tencent_usage_monitor_sample.bash  # 腾讯云资源监控
├── config/
│   ├── schedule.toml                  # 报告内容、模型、时间、监控频率（可提交 Git）
│   ├── credentials.env.example       # 空白密钥示例（可提交 Git）
│   └── credentials.env               # 本地真实密钥及实例信息（初始化生成，禁止提交）
└── .gitignore                         # 忽略真实密钥文件
```

通常只修改 `config/schedule.toml` 和 `config/credentials.env`。

## 2. 从零部署

以下命令除特别注明外，均在**云服务器的 SSH 终端**里执行，不是在 Mac/Windows 本地终端中脱离 SSH 执行。使用普通用户，不要用 root 安装 Codex 或运行调度脚本。

### 2.1 连接云服务器

购买服务器时选择 Ubuntu 镜像，在云厂商控制台配置 SSH 登录方式。假设登录用户名为 `ubuntu`，在自己电脑上执行：

```bash
ssh ubuntu@YOUR_SERVER_IP
```

把 `YOUR_SERVER_IP` 换成新服务器公网 IP；若厂商提供的用户名不是 `ubuntu`，使用实际用户名。若使用专用 SSH 私钥，可通过 `ssh -i ~/.ssh/your_private_key ubuntu@YOUR_SERVER_IP` 指定。不要把 SSH 私钥上传到 GitHub。

也可以使用 VS Code 的 Remote - SSH 扩展连接服务器，在远程资源管理器中打开项目目录。这样编辑 TOML 和 ENV 文件就和编辑本地代码类似。

### 2.2 下载项目

```bash
cd ~
# 仅当新系统还没有 git 时执行：sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/IANXMATE/self_server_dep.git
cd self_server_dep
```

已经下载过项目的服务器无需再 `clone`，直接 `cd ~/self_server_dep`。

### 2.3 安装基础环境和 Codex

依次执行：

```bash
bash bootstrap_ubuntu.sh
bash bootstrap_services.sh
source ~/.bashrc
codex --version
```

- 第一个脚本补齐缺失的 `ca-certificates`、`curl`、`git`、`python3`、`python3-venv`；可能要求输入当前用户的 sudo 密码。不会主动执行整机软件升级。
- 第二个脚本使用官方方式安装用户级 Codex CLI 并配置 PATH。已安装的组件会跳过，不会重新安装一遍。
- 第三个命令让新 PATH 在当前 Bash 终端生效，无需重新连接 SSH。
- 如果仅使用 PushMe 和资源监控，不需要 `--web`。该选项只安装额外的 Flask/Waitress 依赖，并不创建网站或 HTTP 服务。

如果 `codex --version` 仍提示找不到命令，可以先使用 `~/.local/bin/codex --version` 验证安装，再重新连接 SSH 或执行 `source ~/.bashrc`。

### 2.4 登录 ChatGPT 账号（只在启用 AI 报告时需要）

```bash
codex login --device-auth
```

按照终端显示的设备登录网址和一次性代码，在自己的电脑或手机浏览器打开并登录 ChatGPT 账号，完成授权。不要向别人发送设备码。

如果页面提示未启用设备代码登录：进入 ChatGPT **设置 → 安全**，开启适用于 Codex 的设备代码登录选项，再重新运行登录命令。如果使用组织账号，需要该工作区允许设备代码登录。

确认登录状态：

```bash
codex login status
```

预期显示 `Logged in using ChatGPT`。可以用一个短提示测试（此测试也会消耗 Codex 使用额度）：

```bash
codex exec --sandbox read-only "只回复 OK"
```

登录信息由 Codex 保存在该服务器当前用户自己的凭据存储中，无需写入 `credentials.env`。更换服务器时重新登录，正常重启不需要每次登录。

### 2.5 创建本地配置文件

```bash
bash tencent_usage_monitor_sample.bash --init-config
```

这条指令创建 `config/credentials.env`，权限为 `600`，并确保 Git 忽略它。已有文件会保留原值，只补齐缺失字段。**初始化脚本自带原作者实例的地域和 ID 默认值，即使首次使用也必须检查并替换成自己的实际实例。**

接下来按照第 3 节填写密钥，并按照第 4、5 节决定想启用的功能。

### 2.6 验证配置并启动

```bash
# 检查调度配置、预计调用次数和执行时间（不会启动任务）
bash bootstrap_scheduler.sh plan

# 仅当启用了腾讯云监控并填好腾讯云密钥时执行；查询真实数据但不推送
bash tencent_usage_monitor_sample.bash --dry-run
```

确认没有异常后：

```bash
sudo loginctl enable-linger "$USER"
bash bootstrap_scheduler.sh start
```

`enable-linger` 每个服务器用户第一次配置一次即可；允许其定时服务在 SSH 断开后继续运行，也支持重启服务器后恢复已启用的定时器。它不会额外开放端口、赋予 Codex root 权限或改变 SSH 登录方式。

`start` 会停止本项目原定时器及其受管理的任务进程，按新配置启动定时器，并立即在后台执行一次已启用的报告和资源监控；之后再按计划执行。不需要再手动运行 `systemctl`。

手机收到资源卡片和每个 AI 报告后即可关闭 VS Code 或 SSH。注意：终端显示定时器已启动，仅说明调度已注册；首次报告是否成功，以 PushMe 收到的内容及日志为准。

## 3. 配置密钥与云服务器信息

### 3.1 配置文件格式（实际值仅留在服务器）

在 VS Code Remote - SSH 中打开 `config/credentials.env`，或在远程终端使用 `nano config/credentials.env`（若系统装有 nano），保留以下五个字段：

```dotenv
TENCENTCLOUD_REGION=ap-seoul
TENCENTCLOUD_INSTANCE_ID=lhins-REPLACE_ME
TENCENTCLOUD_SECRET_ID=REPLACE_WITH_YOUR_SECRET_ID
TENCENTCLOUD_SECRET_KEY=REPLACE_WITH_YOUR_SECRET_KEY
PUSHME_KEY=REPLACE_WITH_YOUR_PUSHME_KEY
```

上述为**示例，不是可直接使用的值**。地域示例为首尔；实例 ID、密钥全部换成自己的。每行使用 `KEY=value`，不加引号，不写 `export`，同一个字段只出现一次。单独一行的 `#` 可用于注释。

| 字段 | 从哪里获取 | 何时必须填写 |
| --- | --- | --- |
| `TENCENTCLOUD_REGION` | 腾讯云轻量应用服务器实例详情中的地域对应的 API 地域代码 | 腾讯云资源监控 |
| `TENCENTCLOUD_INSTANCE_ID` | 实例详情中的实例 ID（`lhins-...`，不是云服务器名称或 IP） | 腾讯云资源监控 |
| `TENCENTCLOUD_SECRET_ID` | 腾讯云 CAM 子账号访问密钥 | 腾讯云资源监控 |
| `TENCENTCLOUD_SECRET_KEY` | 创建上述 API 密钥时保存的 SecretKey | 腾讯云资源监控 |
| `PUSHME_KEY` | 手机 PushMe 的推送配置/接口示例中的 `push_key` | 任一需要推送的功能 |

如果只启用 AI 报告，全部腾讯云字段可以留空，仅需有效的 `PUSHME_KEY` 和已登录的 ChatGPT 账号。相关开关见第 4、5 节。使用长期访问密钥时不需要额外的 `TENCENTCLOUD_TOKEN`；如果使用腾讯云临时凭据，可另加该字段并在凭据过期前更新整组凭据。

每次创建、迁移或编辑密钥文件后，都可以执行：

```bash
chmod 600 config/credentials.env
git check-ignore -v config/credentials.env
```

第一条确保仅当前用户可读写；第二条确认 Git 已忽略真实密钥文件。不要使用 `sudo` 编辑或初始化密钥，以免普通用户不是文件所有者。

### 3.2 获取腾讯云地域与实例 ID

打开 [腾讯云轻量应用服务器控制台](https://console.cloud.tencent.com/lighthouse/instance)，找到需要监控的实例，进入实例详情：

1. 查看实例所在地域（例如首尔、香港、硅谷）。
2. 复制实例 ID（以 `lhins-` 开头）。
3. 将地域转换为对应 API 代码，填写上面的两个字段。

常见代码仅供参考，实际购买的地域以 [腾讯云查询地域列表文档](https://cloud.tencent.com/document/product/1207/55555) 或 API 控制台为准：

| 地域 | `TENCENTCLOUD_REGION` |
| --- | --- |
| 首尔 | `ap-seoul` |
| 中国香港 | `ap-hongkong` |
| 新加坡 | `ap-singapore` |
| 东京 | `ap-tokyo` |
| 广州 | `ap-guangzhou` |
| 上海 | `ap-shanghai` |
| 北京 | `ap-beijing` |

地域不是可用区名称，如“首尔二区”仍填写 `ap-seoul`，不要填写 `ap-seoul-2`。同一实例正常重启不会改变实例 ID 或地域；新购、更换、重建为新实例时必须重新确认。公网 IP 或 SSH 用户名不参与腾讯云监控 API 配置。

### 3.3 创建腾讯云 API 密钥（推荐只读子账号）

账号需要有权限管理腾讯云 CAM。若没有该权限，请让账号管理员创建一个专用的只读子账号，不要为了运行监控而授予管理员权限。

1. 打开 [腾讯云访问管理 CAM 控制台](https://console.cloud.tencent.com/cam)。
2. 在 **用户 → 用户列表** 中新建一个用于监控的子用户（例如 `self-server-monitor`），根据页面提示允许 API 访问。
3. 在子用户权限设置中关联最小权限策略，只允许该项目实际需要的查询操作。如果使用自定义策略，可在 CAM 策略生成器中选择：
   - 腾讯云可观测平台：`monitor:GetMonitorData`（监控指标）。
   - 轻量应用服务器：`lighthouse:DescribeInstancesTrafficPackages`（流量包详情）。
   - 在 API 和 CAM 支持的情况下，将权限范围限制为需要监控的实例；按腾讯云控制台允许的资源粒度配置。不要添加启动、停止、删除、修改、购买或其他管理权限。
4. 进入该子用户详情中的 **API 密钥 → 新建密钥**，保存 `SecretId` 和 `SecretKey`。SecretKey 通常只能在创建时看到，请妥善保存。
5. 填入第 3.1 节对应字段；执行 `--dry-run` 验证两类 API 均有查询权限。

官方参考：[子账号访问密钥管理](https://cloud.tencent.com/document/product/598/37140) · [使用 API 拉取监控数据](https://cloud.tencent.com/document/product/248/51270) · [轻量服务器流量包查询](https://cloud.tencent.com/document/product/1207/48681)。

同一只读子用户的访问密钥是否可以用于新的实例，取决于其策略授权范围，不取决于服务器的 SSH 密钥。更换账号或实例后，必须重新验证权限。

### 3.4 获取 PushMe 推送密钥

1. 在 Android 手机上从 [PushMe 官方下载页](https://push.i-i.me/docs/download) 下载并安装应用。首次打开即可使用，无需注册账号。
2. 打开左上角设置侧栏，展开 **Push Key / push_key**，选择获取；复制生成的密钥，不是链接全文或腾讯云密钥。
3. 在服务器将该值填入 `PUSHME_KEY`，在 App 的权限设置中允许通知，并按需配置后台运行、自启动与电池优化。
4. 可以通过 [PushMe 官网](https://push.i-i.me/) 的在线测试发送第一条消息，或手动执行单次监控/AI 报告确认服务器能推送（详见第 6 节）。
5. AI 报告在 App 的普通消息列表中查看；主页面右下角的圆形按钮可以进入数据小屏，查看监控图表、资源详情及状态卡片。相同标题的数据消息会更新现有卡片，而不是不断增加一张新图。

更多手机端操作：[PushMe 使用文档](https://push.i-i.me/docs/guide)。

同一个 PushMe 接收端的密钥仍有效时，迁移服务器通常可以复用。重新生成 PushMe 密钥时，同时修改所有仍在使用该密钥的服务器。

### 3.5 关于密钥安全

- 真实的 `config/credentials.env` 已在 `.gitignore` 中排除，不要用 `git add -f` 强制提交。公开或私有 Git 仓库都不是明文密钥存储位置。
- `.env.example` 只能填写空值或占位符。不要把 ChatGPT/Codex 登录凭据、SSH 私钥、API SecretKey、PushMe Key 放在 `schedule.toml`、README、截图、日志或 Prompt 中。
- 在密码管理器或加密备份中保存必要的凭据，方便新服务器恢复。GitHub 只保存脚本和非敏感配置。
- 如果发现密钥曾经被提交、发布或发送到不应出现的地方，立即在对应服务撤销/禁用旧密钥并生成新密钥，更新服务器配置后测试；仅删除 Git 中的文件不能保证旧密钥不再存在于历史中。
- 在服务器确认忽略规则：`git check-ignore -v config/credentials.env`。若文件早已被 Git 跟踪，先停止提交并执行 `git rm --cached -- config/credentials.env`，确认保留本机文件、确认 `.gitignore`，再处理旧凭据和历史。

## 4. 自定义定时报告

打开 `config/schedule.toml`。以下是可独立使用的完整最小结构（包含一个示例任务；仓库原始配置包含两个任务）：

```toml
timezone = "Asia/Shanghai"

[codex_report]
enabled = true
hours = [9, 15, 21]
model = "gpt-6.1-terra"
reasoning_effort = "low"
timeout_seconds = 600
max_report_chars = 1800

[resource_monitor]
enabled = true
interval_minutes = 30

[[codex_report.tasks]]
enabled = true
title = "卓威 EC-EW 发布动态"
prompt = """
查询 ZOWIE EC-EW 系列最新发布、预售、上市时间与价格。
优先核查中国大陆及海外官方渠道，区分已确认消息和传闻。
给出消息发布日期与可点击的原始来源链接；无实质性更新则明确说明。
"""
```

### 4.1 全局参数说明

| 参数 | 默认值 | 如何修改 |
| --- | --- | --- |
| `timezone` | `"Asia/Shanghai"` | 保持不变；当前脚本固定使用北京时间 UTC+8，不受服务器本地时区影响 |
| `codex_report.enabled` | `true` | `false` 关闭整个 AI 报告调度 |
| `hours` | `[9, 15, 21]` | 北京时间整点，填写非空列表，元素为 0–23 的整数；自动排序并去重 |
| `model` | `"gpt-6.1-terra"` | 填写 Codex CLI 支持的真实模型 ID |
| `reasoning_effort` | `"low"` | 可配置 `none`、`low`、`medium`、`high`、`xhigh`、`max`，以模型实际支持为准 |
| `timeout_seconds` | `600` | 单个报告最长等待时间，30–1800 秒 |
| `max_report_chars` | `1800` | 单个报告正文目标字符长度，200–8000；不是 token 数量，推送可能因额外标题、提示等稍长 |
| `resource_monitor.enabled` | `true` | `false` 关闭全部定时资源监控 |
| `interval_minutes` | `30` | 见第 5.2 节 |

例如只想每天早上 9 点和晚上 9 点收到报告：

```toml
hours = [9, 21]
```

当前版本不支持在 `hours` 中写 `9:30` 等非整点，所有任务共用一份时间列表和模型设置；也不支持为每个 Prompt 单独指定模型或执行时刻。不要新增脚本不认识的字段来尝试这种功能。

### 4.2 添加、修改、暂停、删除一个报告

每项报告都使用独立的 `[[codex_report.tasks]]` 块。只需在文件末尾追加，可以同时配置多个任务：

```toml
[[codex_report.tasks]]
enabled = true
title = "AI 行业新闻"
prompt = """
查询过去 24 小时的大模型行业重要消息。
优先查看厂商官方公告和可信技术媒体。
按重要性输出三到五条摘要，附发布时间和来源链接。
无可靠新消息则直接说明。
"""

[[codex_report.tasks]]
enabled = false
title = "关注产品价格"
prompt = """
查看我关注的产品是否有新的官方促销，记录价格、地区、活动截止时间和链接。
未发现新优惠时，说明未查到可靠的新消息。
"""
```

- `title`：通知的独立标题，必须非空、互不重复，不超过 100 字符且不能换行。
- `prompt`：告诉 Codex 要查什么、重点渠道、时间范围以及输出格式。建议三引号 `"""` 书写多行内容，不超过 16000 字符。
- `enabled`：设置为 `false` 暂停该任务，其他任务不受影响。重新设置为 `true` 即可恢复。
- 修改已有报告时直接改 `title` 或 `prompt`；删除整个块即可移除该任务。

已启用的任务按文件顺序逐个执行，每个任务使用独立的 Codex 调用，并分别发送成功报告或失败通知。单个任务报错不会阻止批次尝试执行后续任务。当前版本无跨报告历史记忆/去重数据库；即使没有新的信息，也可能发送说明未发现进展的报告。

### 4.3 修改模型与推理强度

在 SSH 终端输入：

```bash
codex
```

进入交互界面后输入 `/model`，查看当前账号可选模型及推理档位。退出界面后，在 `schedule.toml` 的 `[codex_report]` 区域修改 `model` 和 `reasoning_effort`。

默认：

```toml
model = "gpt-6.1-terra"
reasoning_effort = "low"
```

日常简单资讯查询可以尝试（仅当账号实际支持时）：

```toml
model = "gpt-6-luna"
reasoning_effort = "none"
```

较复杂的分析可以根据 `/model` 选择能力更强的模型和档位。模型的额度消耗与实际查询、工具调用及账号规则有关，不能只按通知字数估算。

在正式启用前，建议用所选模型和档位试跑（替换成配置文件中的值）：

```bash
codex exec --sandbox read-only \
  --model gpt-6.1-terra \
  -c 'model_reasoning_effort="low"' \
  "只回复 OK"
```

### 4.4 减少 Codex 额度消耗

每天计划调用次数 = **不同的已配置小时数 × 已启用报告任务数**。例如 `[9, 15, 21]` 和两个已启用的任务，会计划每天调用 6 次；每次执行 `start`、`restart` 或手动 `run-report` 还会额外调用一次各个已启用报告。

减少报告频率、停用不重要的任务、选用适合简单查询的模型和低推理档位，并让 Prompt 聚焦明确的来源与时间窗口。实时网页查询也可能产生较多输入 token。`max_report_chars` 只限制输出报告的字符长度，不是整次调用的 token 上限，缓存 token 也不能直接等同于会员额度消耗。

### 4.5 保存配置并应用

```bash
bash bootstrap_scheduler.sh plan
bash bootstrap_scheduler.sh restart
```

`plan` 先校验配置并展示计划，不联网、不启动任务；`restart` 与 `start` 行为一致，重新应用时间及开关配置，并额外立即执行一次已启用的全部任务。首次执行时间不一定正好位于计划整点。

## 5. 自定义资源监控

### 5.1 默认监控内容

| 手机端内容 | 展示内容 |
| --- | --- |
| CPU 使用率 | 当前有效采样的百分比图表 |
| 内存使用率 | 百分比图表 |
| 磁盘使用率 | 百分比图表 |
| 流量包使用率 | 已用流量占当前有效流量包总量的比例图表 |
| 腾讯云资源详情 | 查询时间、地域、实例 ID、CPU/内存/磁盘、公网入带宽与出带宽（Mbps）、流量包已用/总额/剩余/超额及到期时间 |
| Codex 调度状态 | 独立文本样式状态卡片：调度是否开启、当前报告任务是否执行中/空闲/失败 |

数据来自腾讯云 API 的最新有效监控采样，不是脚本执行瞬间的本机数据。资源卡片的固定标题有利于 PushMe 合并/更新图表。查询失败时不会用 0 假装真实指标，对应旧图表不会更新，请查看资源详情中的本次异常。不限流量套餐可能无有效流量包，此时流量饼图不更新，但其他可正常查询的指标仍会推送。

状态卡片的“已开启”表示定时器正在调度，不代表此刻始终存在 Codex 进程；报告任务显示“空闲”是两次执行之间的正常状态。“未安装”通常意味着此前没有注册调度服务。

### 5.2 修改资源监控频率 / 开关

修改 `config/schedule.toml`：

```toml
[resource_monitor]
enabled = true
interval_minutes = 30
```

当前版本只接受 60 的正整数因数作为分钟间隔：`1, 2, 3, 4, 5, 6, 10, 12, 15, 20, 30, 60`。

- `30`：每天 48 次监控，整点及半点执行。
- `15`：每天 96 次监控。
- `60`：每小时整点一次，每天 24 次。
- `enabled = false`：关闭定时监控及其即时启动任务，不影响 Codex 报告。

每次监控会产生多条 PushMe 卡片/通知，因此“48 次监控”不是“48 条消息”。修改后执行 `bash bootstrap_scheduler.sh restart`。

### 5.3 更改监控指标或文字展示（进阶，可选）

当前没有单独的 TOML 字段控制每项资源指标或图表。若只想改变监控频率、目标实例、关闭整个监控功能，不需要修改脚本。

如果确实需要删减已有 CPU、内存、磁盘、入带宽、出带宽指标，可在 `tencent_usage_monitor_sample.bash` 中搜索 `METRICS = [`，其中每一行代表一个指标。原始列表如下：

```python
METRICS = [
    ("CpuUsage", "CPU使用率", True),
    ("MemUsage", "内存使用率", True),
    ("DiskUsage", "磁盘使用率", True),
    ("LighthouseIntraffic", "公网入带宽", False),
    ("LighthouseOuttraffic", "公网出带宽", False),
]
```

第一列必须为腾讯云 Lighthouse 的真实指标名；第二列为手机端显示名称；第三列表示是否为百分比指标（`True` 会生成百分比饼图，`False` 在当前实现中按带宽 MB/s 处理并显示为 Mbps）。例如不想显示公网入带宽，可以删除/注释对应行。不要把任意非百分比指标直接加进去，因为新指标可能需要其他单位转换。尽量保留原图表标题，避免客户端产生新卡片。流量包和 Codex 调度状态是独立的内容，不在这个列表中；更改它们或新增系统盘 IO 等指标需要扩展脚本，目前没有单独的用户配置开关。官方指标表：[轻量应用服务器监控指标](https://cloud.tencent.com/document/product/248/60127)。

保存后先进行不推送的检查：

```bash
bash tencent_usage_monitor_sample.bash --self-test
bash tencent_usage_monitor_sample.bash --dry-run
```

确认正确后单次运行 `bash tencent_usage_monitor_sample.bash`，或者按需重新启动调度。

### 5.4 只使用其中一个功能

| 用法 | `codex_report.enabled` | `resource_monitor.enabled` |
| --- | --- | --- |
| 默认全部开启 | `true` | `true` |
| 只要 AI 报告 | `true` | `false` |
| 只要资源监控 | `false` | `true` |
| 两者均禁用 | `false` | `false` |

保留 TOML 中两个配置节以及必要字段；只修改 `enabled`，不需要删除整个配置节。两个功能均禁用时，`start` 不触发即时任务。只需要资源监控时不需要 ChatGPT 登录；只需要 AI 报告时不需要腾讯云 API 密钥。停用资源监控后，不再自动发送独立 Codex 调度状态卡片。

## 6. 日常管理

下列命令都在 `~/self_server_dep` 目录下使用。脚本不需要 `sudo`。

| 操作 | 命令 |
| --- | --- |
| 启动/重新启动全部已启用功能 | `bash bootstrap_scheduler.sh start` |
| 修改配置后应用并立即执行一次 | `bash bootstrap_scheduler.sh restart` |
| 停止两个自动调度及受管理的运行中任务 | `bash bootstrap_scheduler.sh stop` |
| 查看定时器与报告任务状态 | `bash bootstrap_scheduler.sh status` |
| 查看配置计划（无执行） | `bash bootstrap_scheduler.sh plan` |
| 只手动运行一次 AI 报告批次 | `bash bootstrap_scheduler.sh run-report` |
| 只手动运行一次资源监控（尊重其开关） | `bash bootstrap_scheduler.sh run-monitor` |
| 直接运行资源监控，不受定时开关控制 | `bash tencent_usage_monitor_sample.bash` |
| 查询真实云监控但不发送通知 | `bash tencent_usage_monitor_sample.bash --dry-run` |
| 离线自检，不需要密钥或联网 | `bash tencent_usage_monitor_sample.bash --self-test` |

`start`、`restart`、`install` 功能等价，会清理先前本项目受管理的运行中任务、重新设置定时器，并额外立即触发所有已启用功能。默认直接执行 `bash bootstrap_scheduler.sh` 相当于 `plan`，不会启动任务。

`run-report` 和 `run-monitor` 在当前终端直接执行，尊重相应启用开关，不更改定时计划，也不一定在后台运行。请避免在同类型定时任务正在执行时重复手动触发，防止重复推送或消耗额度。需要只触发一次时，先查看状态。

### 查看日志

查看最近一次报告、监控结果：

```bash
journalctl --user -u self-server-codex-report.service -n 50 --no-pager
journalctl --user -u self-server-resource-monitor.service -n 50 --no-pager
```

实时观察某个正在执行的任务：

```bash
journalctl --user -u self-server-codex-report.service -f
```

`-f` 持续监听日志，即使任务已执行成功，终端也不会自动退出。按 `Ctrl+C` 只停止监听，不会关闭 systemd 后台服务。成功记录通常为 `批次结束：成功 N，失败 0`；监控成功为 `本次运行完成`。

### 查看下一次执行时间

```bash
bash bootstrap_scheduler.sh status
```

也可运行 `systemctl --user list-timers --all`。等待期间显示 service 为 `inactive` 是正常的，表示本次任务已结束，timer 仍然可以开启并等待下一执行时间。`systemctl` 终端时间显示可能受服务器当前时区影响，而配置按北京时间触发。

## 7. 更换服务器与迁移

### 7.1 提前准备（旧服务器）

1. 确认有 GitHub 仓库或备份的项目代码、自己的 `config/schedule.toml` 和自定义监控脚本修改。
2. 在可信密码管理器或加密备份中保存 PushMe Key、腾讯云 SecretId/SecretKey，以及使用临时凭据所需的信息（若适用）。不要仅依赖 GitHub 保存这些信息。
3. 记下需要被监控的真实地域和实例 ID。如果计划监控的是新服务器，购买新实例后重新获取这两个值。
4. 准备好 ChatGPT 登录方式；不要上传或复制整个 `~/.codex` 目录到公开存储。
5. 切换前停止旧服务器的自动调度，以免同一手机收到重复报告：

```bash
cd ~/self_server_dep
bash bootstrap_scheduler.sh stop
```

如果业务不能中断，可在新服务器上先完成安装、配置和非推送检查，最后停旧、启新。确认新服务器收到通知再释放旧实例。

### 7.2 新服务器恢复清单

| 步骤 | 操作 |
| --- | --- |
| 1 | 新购 Ubuntu 24.04/26.04，配置 SSH，连接新服务器 |
| 2 | `cd ~`、`git clone https://github.com/IANXMATE/self_server_dep.git`、`cd self_server_dep` |
| 3 | `bash bootstrap_ubuntu.sh` |
| 4 | `bash bootstrap_services.sh`，然后 `source ~/.bashrc` |
| 5 | `codex login --device-auth`；`codex login status`（启用 AI 报告时） |
| 6 | `bash tencent_usage_monitor_sample.bash --init-config`；填写本机 `config/credentials.env` |
| 7 | 恢复自定义 `config/schedule.toml` 与所需脚本修改；检查模型、时间、开关 |
| 8 | `chmod 600 config/credentials.env`；`bash bootstrap_scheduler.sh plan` |
| 9 | 启用腾讯云监控时运行 `bash tencent_usage_monitor_sample.bash --dry-run`，检查是否查询的是正确实例 |
| 10 | `sudo loginctl enable-linger "$USER"`；`bash bootstrap_scheduler.sh start` |
| 11 | 确认 PushMe 收到预期通知；`bash bootstrap_scheduler.sh status` |

### 7.3 哪些参数需要更改？

| 项目 | 相同实例重启 | 换一台服务器并监控新实例 |
| --- | --- | --- |
| SSH 地址与登录方式 | 通常保留，按控制台实际情况 | 使用新地址/用户名，并配置自己的 SSH 登录方式 |
| `TENCENTCLOUD_REGION` | 不变 | 改为新实例实际地域 |
| `TENCENTCLOUD_INSTANCE_ID` | 不变 | 必须改成新实例 ID |
| `TENCENTCLOUD_SECRET_ID/KEY` | 通常不变 | 同账户及权限范围允许复用；否则重新授权或创建 |
| `PUSHME_KEY` | 通常不变 | 同一接收端的密钥仍有效则复用 |
| ChatGPT 登录 | 通常无需重新登录 | 在新服务器的普通用户下重新登录 |
| `schedule.toml` | 保留 | 恢复自己的非敏感配置，可直接复制或通过 Git 获取 |
| linger 和定时器 | 已启用的会恢复 | 新用户环境需要重新启用 linger、运行 `start` |

服务器迁移不要求修改 Python 代码或定位旧 IP 写死的位置。关键是还原配置、重新完成账号登录并确认密钥权限。若仍希望新服务器监控原先腾讯云实例，则保持原实例的地域和 ID，监控的是远端 API 指定的目标，不是运行脚本的那一台机器。如果迁移到其他品牌的云服务器且不再有 Lighthouse 实例，请将 `[resource_monitor]` 的 `enabled` 设置为 `false`；AI 报告仍可运行。

## 8. 更新项目与保存配置

建议将非敏感的 `config/schedule.toml`（如果 Prompt 不涉及个人隐私）和自行修改的脚本提交到自己的 GitHub 仓库，之后换服务器时直接 clone 即可；真实凭据单独备份。

更新之前，先停止调度，查看本地是否有未提交的修改：

```bash
cd ~/self_server_dep
bash bootstrap_scheduler.sh stop
git status --short
```

如果有自行修改的 `schedule.toml` 或脚本，先备份或提交非敏感修改，再合并仓库的新版本。不要用强制重置覆盖自己的配置。确认没有冲突后：

```bash
git pull --ff-only
bash bootstrap_ubuntu.sh
bash bootstrap_services.sh
source ~/.bashrc
bash tencent_usage_monitor_sample.bash --init-config
bash bootstrap_scheduler.sh plan
bash bootstrap_scheduler.sh start
```

初始化不会覆盖已有密钥值。查看 Git 状态后，仅对准备提交的非敏感文件执行 `git add`，避免误提交。公开仓库可以直接以 HTTPS clone；若自己需要 push 代码，要使用有写权限的 GitHub 登录方式。脚本安装不会自动升级已装好的 Codex CLI，CLI 更新需要按其官方发布指引另行处理，更新后重新测试模型和参数兼容性。

## 9. 常见问题

| 现象 | 怎么处理 |
| --- | --- |
| `codex: command not found` | 执行 `source ~/.bashrc`，或重新连接 SSH；检查 `~/.local/bin/codex --version` |
| 设备代码登录提示不允许 | 在 ChatGPT 安全设置启用设备代码登录，再执行 `codex login --device-auth` |
| 没收到 AI 报告 | 确认账号登录、模型名与推理档位，用第 4.3 节的命令验证，然后查看报告日志 |
| Codex 执行失败（退出码 2） | 优先检查 CLI 参数和兼容性。当前脚本已使用 `-c 'approval_policy="never"'`；旧版脚本若包含 `--ask-for-approval` 的不兼容调用，应更新至当前版本并重新测试 |
| 密钥文件权限错误 | 用当前普通用户创建/编辑文件，执行 `chmod 600 config/credentials.env`；如果之前由 root 创建，可执行 `sudo chown "$(id -u):$(id -g)" config/credentials.env` 后重新检查 |
| 提示缺少某个密钥字段 | 运行 `--init-config` 补齐字段，填写实际值；不要用引号，也不要重复写字段 |
| 腾讯云鉴权/权限错误 | 核对地域、实例 ID、SecretId、SecretKey 和 CAM 对两类只读 API 的授权；如使用临时凭据，检查是否过期 |
| 流量包获取失败 / 不限流量 | 可能没有当前有效的流量包；查看腾讯云控制台和资源详情，其余成功监控仍可用 |
| PushMe 未收到消息 | 检查接收端 `PUSHME_KEY`、App 通知权限、手机网络及服务器到 PushMe 的网络；手动单次执行并看日志 |
| 提示 Codex 调度未安装 | 尚未执行调度启动；配置完成后运行 `sudo loginctl enable-linger "$USER"` 和 `bash bootstrap_scheduler.sh start` |
| Codex 调度显示开启、报告任务显示空闲 | 正常，等待下一个计划时间。定时任务不需要常驻运行 |
| `journalctl -f` 看起来一直执行 | 它是在等待新日志，按 `Ctrl+C` 退出监听即可 |
| 修改了 TOML 但时间没变 | 运行 `bash bootstrap_scheduler.sh plan` 校验后执行 `restart`，重新注册时间表 |
| SSH 断开后服务停止 / 重启后没有调度 | 用 `loginctl show-user "$USER" -p Linger --value` 检查是否是 `yes`；必要时重新启用 linger 并 `start` |
| 服务器曾停机，错过了某个整点 | 当前设置不补跑停机期间错过的任务；可手动执行一次报告或监控 |
| Codex 提示额度限制 | 调低报告频率、暂停不重要任务或选用账号支持的较轻量模型；等待额度恢复 |
| Codex 提示未检测到 Web Search 事件 | 报告会标注实时性需核实，不能把这类内容当作已经验证的最新消息；检查来源或重试 |
| 提示找不到 bubblewrap，但 Codex 使用内置版本并正常运行 | 仅警告；若沙箱实际报错，可参考官方要求检查环境，按需执行 `sudo apt install bubblewrap`，不要关闭沙箱来绕过错误 |

更多官方帮助：[Codex CLI 及安装文档](https://developers.openai.com/codex/cli) · [Codex 认证](https://developers.openai.com/codex/auth) · [腾讯云轻量应用服务器](https://cloud.tencent.com/document/product/1207) · [PushMe](https://push.i-i.me/)。

---

日常使用只需要记住三件事：

1. 改报告、模型、时刻或监控频率：编辑 `config/schedule.toml`，运行 `bash bootstrap_scheduler.sh restart`。
2. 改监控目标、账号密钥或手机接收端：编辑本机 `config/credentials.env`，保持权限 600，先测试再使用。
3. 需要暂停或恢复服务：运行 `bash bootstrap_scheduler.sh stop` 或 `bash bootstrap_scheduler.sh start`。
