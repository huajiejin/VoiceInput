# VoiceInput

一个很小的原生 macOS 菜单栏语音输入工具：按住**右 Option** 说话，松开后转写，文字直接出现在光标位置。

它只做这一件事，没有第三方依赖，没有账号和遥测，也不内置模型或云服务。文字只会发给你自己配置的转写地址；日志不记录转写内容、API Key 和接口地址；录音与历史只保存在本机。

适合这样的人：

- 已经在本机运行本地模型，想要一个轻量、好控制的语音输入入口。
- 喜欢原生小工具，不想要 Electron、订阅或云端输入法。
- 在意隐私和依赖，希望代码自己能看明白、能改、能审计。

> **目前的状态**：已在 macOS 27.3.1 上安装使用。普通程序可以自动插入；Screen Sharing 远程控制时不模拟粘贴，而是把文字复制到远程剪贴板，再按 ⌘V 粘贴；菜单「复制上一条」也已实测可用。

## 配合本地模型使用

这是目前推荐的方式：本地运行一个兼容 OpenAI `/audio/transcriptions` 的转写服务，VoiceInput 只负责录音、转写和插入文字。

一个已经实际使用、效果不错的组合是 **Llama + Qwen3-ASR**。实测中英文混合识别效果和速度都不错：

1. 安装 [Llama](https://llama.app)：

   ```bash
   brew install --cask llama-app
   ```

   也可以从 [llama.app](https://llama.app) 或 [Releases](https://github.com/ggml-org/Llama-macOS/releases) 下载。

2. 在 Llama 里添加模型 `ggml-org/Qwen3-ASR-1.7B-GGUF:Q8_0`。如果使用 llama.cpp 命令行，等价命令是：

   ```bash
   llama serve -hf ggml-org/Qwen3-ASR-1.7B-GGUF:Q8_0
   ```

   Llama 会在本机启动服务，默认地址是 `http://localhost:9931/v1`。

3. 打开 VoiceInput 的引导或设置，填写：

   | 项目 | 填写内容 |
   |---|---|
   | Base URL | `http://127.0.0.1:9931/v1` |
   | 模型名 | `ggml-org/Qwen3-ASR-1.7B-GGUF:Q8_0` |
   | API Key | 留空 |

   点「测试连接」，通过后就能用了。

只要是兼容 OpenAI `/audio/transcriptions`、返回 `json` 的服务都可以用同样的方式配置。

## 需要什么

- macOS 14 或更新
- Xcode 16 以上，或者只装命令行工具：`xcode-select --install`（不用安装完整 Xcode）
- 一个转写服务，例如上面的本地 Llama 服务 `http://127.0.0.1:9931/v1`

## 编译和安装

在「终端」里进入这个文件夹，然后：

```bash
bash scripts/create-cert.sh      # 只需要一次：创建本机签名证书
bash build.sh --install          # 编译、签名、装到「应用程序」并打开
```

第一次签名时，系统会问 codesign 能不能使用这个密钥：输入登录密码，点「始终允许」。

以后改了代码，再运行一次 `bash build.sh --install` 就行。只想编译不安装，用 `bash build.sh`，结果在 `build/VoiceInput.app`。

### 运行测试

```bash
swift test
```

测试使用 Swift Testing，只装命令行工具就能运行，不需要完整 Xcode。想把真实 HTTP 请求也跑上，先运行 `python3 scripts/mock_server.py`，再：

```bash
VOICEINPUT_MOCK=http://127.0.0.1:9932 swift test
```

### 关于签名

系统按签名来识别程序。**每次都用同一个证书**，重新编译后，已授予的权限才会保留。`build.sh` 会把用过的证书记在 `.signing-identity` 里，下次继续用它；没有证书时会直接报错，不会改用 ad-hoc 签名。

证书有两种，任选其一：

- **自签名证书**（默认）：运行 `scripts/create-cert.sh`，不需要 Apple ID，有效期 10 年。如果脚本失败，可以手动建：打开「钥匙串访问」→ 菜单「钥匙串访问 → 证书助理 → 创建证书」，名称填 `VoiceInput Local Signing`，身份类型选「自签名根证书」，证书类型选「代码签名」。
- **免费 Apple ID 的开发证书**：在 Xcode 的 Settings → Accounts 里登录 Apple ID，点 Manage Certificates 添加 Apple Development。然后指定它来编译：

  ```bash
  security find-identity -p codesigning                      # 查看证书名称
  SIGN_IDENTITY="Apple Development: 你的名字" bash build.sh --install
  ```

证书只用于本机。编译好的程序拷到别的 Mac 上会被系统拦截。

## 第一次使用

打开后会出现引导窗口，照着做就行：

1. **接口配置**：填 Base URL 和模型名，点「测试连接」。误填了完整的 `/audio/transcriptions` 地址也能识别。
2. **麦克风**：点「允许使用麦克风」。
3. **控制其他程序**：用于插入文字，见下一节。
4. **监听右 Option**：授权「输入监控」，然后重启程序。第 3 步如果允许了控制所有程序，这一步会自动完成。
5. **试一次**：在引导窗口的输入框里说一句。

可以随时关掉，之后从菜单栏图标的「继续完成设置…」回来。

### 「控制其他程序」怎么选

这就是以前的「辅助功能」权限，对应系统设置里的「隐私与安全性」：

| 系统版本 | 名称 | 授权方式 |
|---|---|---|
| macOS 14 到 26 | 辅助功能 | 打开开关 |
| macOS 27.0 到 27.2 | Device Control and Data Access | 打开开关 |
| macOS 27.3 起 | System & App Protection Override | 点「+」加入，再选范围 |

从 27.3 起，系统会用很严厉的话提醒你这类权限**最多**能做什么，任何要自动粘贴的程序都会遇到。VoiceInput 只用它找到光标所在的输入框并粘贴文字。两种范围都可以用：

- **Choose Apps**：只能控制你选的程序，权限小。每个程序默认是 Ask First，会反复询问；点 VoiceInput 旁的「i」，改成 At Any Time 就不再问。在没选过的程序里，文字会复制好，悬浮窗上有「打开设置」按钮，添加后就能自动插入。
- **Override System Protections**：在所有程序里都能直接插入，但权限大得多。

也可以完全不给：照样能转写，文字会复制好，自己按 ⌘V 就行。

## 用法

| 操作 | 结果 |
|---|---|
| 按住右 Option 超过 0.3 秒 | 开始录音，屏幕底部出现波形 |
| 松开 | 保存录音 → 转写 → 插入文字 |
| 录音中按 Esc 或其他键 | 取消，不保存 |
| 录满 10 分钟 | 自动结束并转写 |

程序会尽量确认文字真的进了输入框：

- **已插入**：确认成功，原来的剪贴板内容已恢复。
- **已尝试插入**：发送了粘贴，但对方程序不提供足够的信息来确认（VS Code、微信等常见）。文字留在剪贴板，没看到的话按 ⌘V。
- **已复制到远程，按 ⌘V 粘贴**：当前是 Screen Sharing 远程控制。文字已写入本地剪贴板，并尝试通过「发送剪贴板」送到远程，不会模拟按键。
- **已复制，按 ⌘V 粘贴**：没有输入框、处于密码框或缺少权限，没有自动粘贴；远程控制时也可能是未能自动发送到远程剪贴板。

任何时候都能从菜单「复制上一条」或「历史记录」复制文字，再粘贴到需要的位置。

## 数据在哪里

`~/Library/Application Support/VoiceInput/`

- `Recordings/2026-12/…wav`：录音，约 1.9 MB/分钟，永久保留。
- `history.jsonl`：历史记录，每行一条，只追加不改写。
- `InProgress/`：正在录的文件。程序崩溃后，下次启动会把里面的录音找回到历史记录。

API Key 存在登录钥匙串里；其他设置在 `defaults read local.voiceinput`。

## 已知限制

- 按键监听是只读的，所以 Esc 和其他按键仍会传给当前程序。
- 按下右 Option 的瞬间就开始收音，免得漏掉第一个字。因此短按或 Option 组合键时，系统的麦克风指示灯会闪一下；这段声音只在内存里，马上丢弃。
- 粘贴模拟的是标准键盘上 V 键的位置。使用 Dvorak 等布局时，自动粘贴可能变成别的快捷键。
- 「终端」开启「安全键盘输入」，或正在输入 sudo 密码时，只复制不粘贴。
- Screen Sharing 远程控制时不模拟粘贴（模拟按键会被当成单独的 `v`）；会自动尝试通过「发送剪贴板」把文字送到远程，再在远程窗口按一次 ⌘V。保持 Screen Sharing 会话窗口在前台，并开启「使用共享的剪贴板」。

## 常见问题

**系统设置里开关是开的，程序却说没权限。** 多半是换过签名证书。在列表里选中 VoiceInput，点「−」删掉，再从引导里重新授权。还不行就重置后重来：

```bash
tccutil reset Accessibility local.voiceinput
tccutil reset ListenEvent local.voiceinput
tccutil reset Microphone local.voiceinput
```

**重新编译后，系统问能不能访问钥匙串。** 只在保存过 API Key 时出现，输入登录密码后点「始终允许」。

**连不上局域网里的服务。** 到「系统设置 → 隐私与安全性 → 本地网络」允许 VoiceInput。

**想排查是程序还是服务的问题。** 运行 `python3 scripts/mock_server.py`，把 Base URL 改成 `http://127.0.0.1:9932/v1`，模型名填 `good`。模型名填 `missing`、`loading`、`slow` 可以看到各种失败提示。

**看日志。** `log stream --predicate 'subsystem == "local.voiceinput"'`。日志里没有转写内容、API Key 和接口地址。

## 改名字

改 `build.sh` 开头的 `APP_NAME` 和 `BUNDLE_ID`。改名后数据文件夹会换成新名字，权限也要重新授予。

## 卸载

退出程序，删除 `/Applications/VoiceInput.app`。录音和历史在上面的数据文件夹里，不会自动删除。
