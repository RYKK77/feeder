# feeder · 涂鸦宠物喂食器的轻量控制工具

不想为了一台自动喂食器常驻「智能生活」App？这个项目通过**涂鸦云开放平台（Tuya OpenAPI）**直接控制喂食器，提供三种用法：

| 形态 | 位置 | 能做什么 |
|---|---|---|
| **Mac 菜单栏 App** | `FeederBar/` | 一键喂食、看今日餐次、编辑定时计划、日历与趋势图 |
| **安卓 App（约 45 KB）** | `FeederAndroid/` | 同上，另有**全局悬浮喂食按钮**（边看监控边点）和桌面长按快捷方式 |
| **命令行** | `feeder.py` | 喂食、读状态、读写定时计划、同步投喂记录（纯 Python 标准库） |

界面是温暖的橘猫风格，支持浅色和深色模式。

> 只在一台品类为 `cwwsq`（宠物喂食器）的涂鸦设备上实测过。其他型号的功能点（DP）可能不同，请先用 `feeder.py spec` 查看你的设备支持什么。

## 工作原理

- 所有操作都走涂鸦云 OpenAPI（HMAC-SHA256 签名），不需要局域网直连，在哪都能用。
- 签名实现已对照涂鸦官方文档的测试向量验证（`python3 feeder.py selftest`）。
- **云端只保留约 7 天的上报记录**，所以 Mac 和手机都会把记录合并进本地档案，并在后台定期同步：Mac 每 3 小时，安卓每 12 小时。日历和趋势图从本地档案读数据，开始记录之前的日子留空，不算作 0。

## 第一步：在涂鸦开发者平台建项目（两端都需要）

1. 登录 <https://iot.tuya.com>，进入「云开发」→「创建云项目」：
   - 开发方法选「智能家居」。
   - 数据中心要和你 App 账号所在区域一致（国内版「智能生活」选中国数据中心）。
2. 确认项目已开通 **IoT Core** 服务。它是试用制，到期需要在平台上续期。
3. 「设备」→「关联 App 账号」→ 用「智能生活」App 扫码授权。
4. 在项目概览里拿到 **Access ID** 和 **Access Secret**。

把它们写进 `~/.config/tuya-feeder/config.json`（格式见 [`config.example.json`](config.example.json)），并收紧权限：

```bash
mkdir -p ~/.config/tuya-feeder && cp config.example.json ~/.config/tuya-feeder/config.json && chmod 600 ~/.config/tuya-feeder/config.json
```

`endpoint` 按数据中心选择：中国 `https://openapi.tuyacn.com`、美西 `https://openapi.tuyaus.com`、中欧 `https://openapi.tuyaeu.com`、印度 `https://openapi.tuyain.com`。

然后查出设备 ID，填进配置的 `device_id`：

```bash
python3 feeder.py devices
```

## 命令行

```bash
python3 feeder.py status          # 在线状态、出粮状态、定时计划
python3 feeder.py feed 1          # 立即喂 1 份（会真的出粮）
python3 feeder.py history         # 同步云端记录到本地档案并输出
python3 feeder.py spec            # 设备支持的功能点
```

每条命令都输出一行 JSON：`{"ok": true, ...}` 或 `{"ok": false, "error": "..."}`。

### 定时计划格式（`meal_plan`）

`meal_plan` 是 Base64 编码的原始字节，每餐 5 字节：

| 字节 | 含义 |
|---|---|
| 0 | 星期掩码：周一 = bit 6，周二 = bit 5，……，周日 = bit 0（`0x7F` = 每天） |
| 1 / 2 | 时 / 分 |
| 3 | 份数（1–12） |
| 4 | 1 = 开启，0 = 关闭 |

这个格式对照「智能生活」App 的界面逐位核实过。不同型号可能不一样，所以**定时编辑默认关闭**：确认你的设备读出来的计划和 App 里显示的一致后，再把配置里的 `plan_editing` 改成 `true`。每次写入前，旧计划会自动备份到 `~/.config/tuya-feeder/meal_plan_backups/`，写入后会读回校验。

## Mac 菜单栏 App

需要 macOS 15+ 和 Xcode 命令行工具。

```bash
FeederBar/build.sh
```

```bash
open FeederBar/FeederBar.app
```

App 运行时读取 `~/.config/tuya-feeder/config.json`，App 本身不含任何密钥。想开机自启，可以把它拷进 `/Applications`，再加一个 LaunchAgent：`~/Library/LaunchAgents/` 下放一个 plist，内容是 `RunAtLoad` 加上执行 `open -a /Applications/FeederBar.app`。

## 安卓 App

不用 Gradle，直接用 SDK 命令行工具构建。需要：

- JDK 17（例如 `brew install openjdk@17`）
- Android SDK 的 `build-tools/35.0.0` 和 `platforms/android-36`（脚本默认路径是 Homebrew 的 `android-commandlinetools`，可用 `ANDROID_HOME` 覆盖）

```bash
FeederAndroid/build.sh
```

第一次构建会在 `~/.config/tuya-feeder/` 生成签名密钥（`feeder-apk.keystore` 和 `.pass`）。以后的更新必须用同一把密钥签名，才能覆盖安装，**不要删也不要提交它**。

安装时加 `--user 0`，否则三星等手机会给「双开应用」空间也装一份：

```bash
adb install -r --user 0 FeederAndroid/feeder.apk
```

**配置不会打包进 APK，也不需要电脑。** 第一次打开 App 会进入「连接你的喂食器」页面：填入 Access ID、Access Secret，选好数据中心，点「连接并查找设备」，再从列表里选中你的喂食器保存即可。凭据只保存在 App 的私有存储里，页面拿不回 Secret；之后可以在首页右上角的齿轮里查看、更换或清除配置。数据中心只能从涂鸦官方的几个地址里选。

所以 APK 可以直接发给别人用：对方需要有自己的涂鸦喂食器，并完成上面的「第一步」拿到自己的 Access ID/Secret。**别把你自己的 Access ID/Secret 发给别人**，它能控制你的喂食器。

App 里的功能：

- **喂食页**：今日份数和各餐次状态，大按钮喂 1–4 份。
- **计划页**：编辑定时计划。
- **记录页**：日历、当天明细、按日/按月趋势图。
- **悬浮喂食按钮**：需要授予「显示在其他应用上层」权限。点一下喂 1 份；成功后 5 秒内重复点击无效；按住可以拖动位置。
- **桌面快捷方式**：长按图标，有「喂 1 份 / 喂 2 份」。

## 安全

- 仓库里没有任何密钥。Access ID/Secret、访问令牌、投喂记录、签名密钥都只存在本机 `~/.config/tuya-feeder/` 和手机 App 的私有存储里，`.gitignore` 也把这些文件名都排除了。
- 安卓 App 关闭了系统备份，也不可调试，adb 读不到它的私有存储；清除配置会同时删除凭据、设备和本地记录。
- 万一 Access Secret 泄露，到涂鸦平台的项目概览里重置，再更新两端的配置即可。

## 许可证

[MIT](LICENSE)
