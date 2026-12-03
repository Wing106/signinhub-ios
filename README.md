# 签到中心 · iOS 非官方移植版（巨魔 / TrollStore 可装）

WorkBuddy 签到工具的 iOS 版本，源码骨架与签到逻辑移植自
[Ayanguser/SigninHub](https://github.com/Ayanguser/SigninHub) v3.1.5（CC BY-NC-SA 4.0）。
**这不是官方 iOS 版**，上游目前只有 Android。

---

## 先说清楚三件事

1. **ipa 不能在这台 Windows 上生成。** IPA 必须由 macOS + iOS SDK 编译出 arm64 Mach-O 再打包，
   Windows 上没有这套工具链，任何“转换”都是假的。所以本仓库的做法是：把工程推到 GitHub，
   用 **GitHub Actions 的 macOS 机器编译**，几分钟后下载真正的 ipa。
2. **巨魔只解决签名，不解决编译。** TrollStore 绕过的是 Apple 的签名校验（装完永久有效、不需要证书），
   但 app 本身仍然必须是被 iOS SDK 编译出来的二进制。
3. **当前移植了 3 个平台：WorkBuddy、华为码道、百度搭子。** 上游 Android 版有 2 万行 Kotlin
   （9 个平台 + 任务中心 + OTA），一次性全量移植不现实。已有的能力：多账号管理、余额查询、
   每日签到、签到记录、失败原因。其余平台按同样的方式逐个补（见文末）。

---

## 出 ipa 的完整步骤（只需一次配置）

### 1. 建仓库并推上去

```bash
cd SigninHub-iOS
git init
git add .
git commit -m "iOS port skeleton: WorkBuddy check-in"
git branch -M main
git remote add origin https://github.com/<你的账号>/<仓库名>.git
git push -u origin main
```

### 2. 等 Actions 跑完

推送后自动触发 `Build iOS IPA`：

- `Actions` → `Build iOS IPA` → 等 3~6 分钟
- 如果编译报错，把红色那段的 `error:` 行发我，我按行修（本机没有 Swift 工具链，编译只能靠这步验证）

### 3. 下载 ipa

- 这次运行页面底部 `Artifacts` → `SigninHub-iOS-ipa` → 解压得到 `SigninHub-iOS-unsigned.ipa`
- 注意：**不要**用“最近构建”的 Raw 链接，必须是 Artifacts

### 4. 巨魔安装

1. 把 ipa 传到手机（AirDrop / 文件 App / 微信传给自己都行，注意微信要“用其他应用打开”）
2. 用 **TrollStore（巨魔）** 打开这个 ipa → `Install TROLLED`
3. 桌面出现「签到中心」即可

> 巨魔版本要求：iOS 14.0–16.6.1 / 17.0（取决于设备型号），TrollStore 2 需要
> `com.apple.tcc` 漏洞对应的系统版本。安装包最低支持 **iOS 15.0**。

---

## 支持的平台与凭据

| 平台 | 要填什么 | 校验点 |
|---|---|---|
| WorkBuddy | `accessToken` + 可选 `uid` / `enterpriseId` / `domain` | token 是 JWT，国际版只能读余额 |
| 华为码道 | 整串 Cookie | 必须含 `devclouddevuibjJ_SESSION_ID` 与 `devclouddevuibjtcftk`；会话静置 30~60 分钟失效，失效后重新抓 |
| 百度搭子 | 整串 Cookie | 必须含 `BDUSS` 与 `bce-user-info`，缺一个是游客态 |

华为码道是三步协议（`delivery` → `claim` → `confirm`），confirm 之后还会回读活动状态，
状态没翻转就不算成功——所以偶发「已领取但回读没翻」时，隔一两分钟再点一次即可。
百度搭子先查 `loginBonusInfo` 再决定要不要发 `loginBonus`，已领过就不会重复写请求。

## 成长中心（Buddy 旅行 / 盲盒）

WorkBuddy 账号卡片上有「成长」按钮，进去是成长中心：

- **旅行状态**：`GET /v2/activity/growth/buddy/travel/status`，`state=idle` 表示猫在家
- **领取旅行礼物**：`POST /v2/activity/growth/buddy/travel/claim`（官方客户端里的 `claimTravelReward`）
- **盲盒**：`GET buddy/quota` 看能量与可开次数，`POST buddy/open` 开盒，最多一次 5 个
- **每日任务**：`GET /v2/activity/growth/tasks` 列表 + `POST www.workbuddy.cn/activity/growth/tasks/{code}/claim` 领取（这个接口在 web 域，要带 `x-client-platform: web` 与 Referer，少一个 403）
- **抽奖**：`GET lottery/summary` 看次数，`POST lottery/draw` 抽一次
- **连登**：`GET streak` 读天数

两个要点：

1. **没有“发起旅行”的接口**。我把官方客户端 `app.asar` 翻了一遍，与旅行相关的只有
   `travel/status` 和 `travel/claim` 两个端点，没有 start/begin 之类。派猫出门只能在
   官方客户端里点，本 App 只能等猫回来领礼物。
2. **旅行没结束（或无待领礼物）时不要开盒**，会把礼物覆盖掉——界面里已经按
   `state == idle` 把开盒按钮禁用了。

## 用法（两种方式，推荐网页登录）

**方式一：网页登录（自动拿凭据，推荐）**

1. 打开 App → 右上角 `+` → 选平台
2. 点「网页登录…」
3. WorkBuddy：在页面里用手机号 / 微信登录，成功后**自动保存**（uid、enterpriseId 一起带回来）
4. 华为码道 / 百度搭子：登录进到首页后，点右上角「完成」，自动读取 Cookie

**方式二：手动粘贴**

1. 打开 App → 右上角 `+`
2. 填 **accessToken**（必填）、UID（建议填）、备注名（随便写）
3. 保存后自动查一次余额；点「签到」或左上角「一键签到」
4. `记录` 页看每天结果，`关于` 页有差异说明

### accessToken 从哪来

- 电脑上装了 WorkDaddy：`%APPDATA%\WorkDaddy\accounts\<uid>.info` 里的 `auth.accessToken`（加密信封，
  需要它自己解出来）
- 或者安卓版签到中心 → 配置 → 复制 token
- 或者浏览器登录 workbuddy.cn 后从开发者工具里取 `Authorization: Bearer ...`

---

## 界面：直接复用安卓同款网页

App 的首页现在就是 `backend/web` 那套网页（原封不动打包进 `SigninHubIOS/Resources/web`），
用 WKWebView 加载，所以界面与安卓版一致。两个关键实现：

1. **静态资源**：用自定义 scheme `shb://local/` 提供，`index.html` 里 `/static/app.js`
   这类绝对路径才能解析到包内文件（等价安卓的 `WebViewAssetLoader`）。
2. **接口**：注入脚本把网页里的 `fetch('/api/...')` 改写成 `webkit.messageHandlers.shb`，
   由 Swift 的 `LocalAPI` 应答（等价安卓的 `LocalApi.kt`）。

已实现的端点（其余返回「该功能在 iOS 版尚未移植」，界面显示空态）：

```
/api/ping  /api/status  /api/config  /api/checkin/all  /api/checkin/{key}
/api/test/{key}  /api/logs  /api/stats  /api/heat  /api/auto_status
/api/wb_accounts  /api/wb_assets  /api/reset_creds
```

网页里的「登录主账号 / 多账号管理 / 一键签到」也接了原生桥（`window.SignHubApi` 垫片），
会唤起原生的添加账号页（含网页登录）。

## 工程结构

```
SigninHub-iOS/
├─ project.yml                  XcodeGen 工程定义（不手写 pbxproj）
├─ .github/workflows/build-ipa.yml   云端编译 + 打包 ipa
├─ SigninHubIOS/
│  ├─ Sources/
│  │  ├─ SigninHubApp.swift     入口
│  │  ├─ AppDelegate.swift      BGTaskScheduler 后台补签
│  │  ├─ AppStore.swift         状态 / 持久化 / 调度
│  │  ├─ WorkBuddyAPI.swift     签到 + 余额（移植 LocalCheckin/WbAssets 的口径）
│  │  ├─ KeychainStore.swift    token 存 Keychain
│  │  ├─ Models.swift
│  │  └─ Views.swift            SwiftUI 界面
│  └─ Resources/Assets.xcassets 图标
├─ Support/                     xcodegen 生成 Info.plist 的位置
├─ LICENSE-SigninHub.txt        上游 CC BY-NC-SA 4.0
└─ NOTICE-SigninHub.txt
```

编译命令（Mac 上本地也可以跑）：

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project SigninHubIOS.xcodeproj -scheme SigninHubIOS \
  -configuration Release -sdk iphoneos -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

---

## 已知限制（不是 bug，是 iOS 的规矩）

| 能力 | 安卓版 | 本 iOS 版 | 原因 |
|---|---|---|---|
| 精确定时自动签到 | 精确闹钟 + 前台服务 | 只能 BGAppRefresh，时间由系统决定 | iOS 不给后台精确闹钟 |
| 息屏后台保活 | 看门狗 + 保活 | 做不到 | iOS 会杀后台进程 |
| 应用内 OTA 更新 | 五道校验后直接装 | 无 | iOS 不允许 app 自己装 ipa |
| 平台数量 | 9 家 | 3 家（WorkBuddy / 华为码道 / 百度搭子） | 其余逐个移植 |

后台补签的实际表现：**打开 App 时自动补签今天没签的账号**（这条 100% 有效）；
系统偶尔给后台机会时会再补一次，但不要指望准点。

---

## 想加更多平台怎么办

上游对应关系（都在 `SigninHub/android/app/src/main/java/com/signhub/app/`）：

| 平台 | Kotlin 源 | 移植要点 |
|---|---|---|
| Trae Solo | `LocalCheckin.traeUsageSums` | 设备头 + JWT，余额口径 `Σmax(limit-used,0)` |
| Qoder | `LocalCheckin` + `LoginWebActivity` | 需要 device_token / 网页 Cookie，登录要走 WKWebView 抓 |
| 智谱清言 | `ZhipuCheckin.kt` | 本地算 `X-Sign` |
| MiniMax | `LocalCheckin` | `x-signature` / `yy` 签名 |
| 华为码道 / 百度搭子 / TeleAgent / 小浣熊 | 各自 Checkin 文件 | Cookie 抓取为主 |

做法：在 `WorkBuddyAPI.swift` 旁边加 `XxxAPI.swift`，`Models` 里加平台枚举，
`AppStore.checkin` 按平台分发。界面不用改（已经是账号列表驱动）。

---

## 许可

移植部分遵循上游 **CC BY-NC-SA 4.0**：署名 Ayanguser/SigninHub、禁止商用、衍生作品同协议开源。
仅限个人自用；请勿分发售卖。上游完整许可见 `LICENSE-SigninHub.txt`。

---

## 备选：Codemagic 出 ipa（GitHub Actions 排队时的替代）

GitHub Actions 的 macOS 运行器对新账号经常长时间排队（`queued` 不给机器），
仓库里已经放好 `codemagic.yaml`，走 Codemagic 的免费额度（500 macOS 分钟/月）即可：

1. https://codemagic.io/signup → **Sign up with GitHub**
2. `Add application` → 选 GitHub → 选中 `Wing106/signinhub-ios`
3. 配置来源选 **codemagic.yaml**（仓库里已有）
4. `Start new build` → workflow 选 **iOS unsigned IPA**
5. 构建完成后在 Artifacts 下载 `SigninHub-iOS.ipa` → 巨魔安装

Codemagic 的构建环境自带 Xcode，不需要任何证书；产物与 GitHub Actions 完全等价。
