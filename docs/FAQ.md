# 常见问题 / FAQ

[返回 README](../README_ZH.md) · [English](#english)

## 未连接服务器，或提示 TLS 证书错误

先确认网络可用、两端使用预期的服务器配置。自托管环境检查信令端口、证书有效期、主机名匹配和系统信任；详见 [自托管指南](SELF_HOSTING.md)。这一步解决后，再排查远程设备和 P2P 连接。

## 已连接服务器，但远程设备离线

确认被控端 CrossDesk 仍在运行，双方连接同一个信令服务，并重新复制被控端当前的本机 ID。切换服务器后，原来的 ID 和连接记录可能不再适用。

## 对等连接失败

默认连接策略已允许 TURN 中继回退。可在 **☰ → 设置** 中开启 **强制中继连接**，保存后重新连接以排查直连问题。自托管用户还需检查 Coturn 是否正常运行，以及中继端口 TCP/UDP、媒体端口范围 UDP 是否放通。

公共服务的兼容性变更也会影响旧客户端；请核对 [Release 说明](https://github.com/kunkundi/crossdesk/releases)，尽量让两端使用兼容的近期版本。

## Mac mini 没有接显示器，如何远程连接？

在已登录的 Mac 上为 CrossDesk 授予录屏权限。「设置」中的「未连接显示器时自动创建虚拟屏」默认开启。只剩 macOS 占位屏或没有显示器时，CrossDesk 会创建 **CrossDesk Virtual Display**，默认分辨率为 1920×1080。连接后，可在控制栏的「设置 → 分辨率」中切换到 2560×1440 或 3840×2160（4K）。已有实体显示器或 Snug 虚拟屏时，CrossDesk 使用现有屏幕。无屏时断开连接会保留虚拟屏供下次连接。接回显示器或关闭该设置后，CrossDesk 会在空闲时撤掉自己创建的屏幕。

## macOS 有连接但黑屏，或无法操作键鼠

**开机时设备离线，本机登录后正常**。本机登录后可以先运行下面的只读检查。它不会更改开机自启、系统权限或设备配置，也不会上传报告。旧版安装包可以使用[同一个脚本](../apps/desktop/scripts/macos/login_status.sh)，下载后用 `/bin/bash` 运行。

```sh
/bin/bash /Applications/CrossDesk.app/Contents/Resources/login_status.sh
```

- `agent=old-launcher` 表示仍在使用 1.7.10-5 的启动器。`job_written=after-boot` 表示启动项在本次开机后更新，之前的日志无法验证最新安装。
- `binding=other` 表示启动项绑定了另一个本地账户。请在原账户下检查开机自启和该账户的日志。
- `app_log=no-build-this-boot` 表示本次启动缺少应用版本记录。请结合 `last_early_event` 判断应用是否进入主程序。
- `last_stage=peer-ready` 表示网络组件已初始化。`online=1` 表示本次开机至少连接过一次信令服务器。`controller=1` 表示至少有一个获准的控制端连入。它们都不代表此刻仍然在线。

如果装过 1.7.10-5 测试包，请退出应用，用新版完整的 `.pkg` 覆盖安装。只替换 `.app` 会保留旧的系统启动项。安装时会保留原先绑定的账户。确认该账户启用了“开机自启”。可以在重启前检查启动项的第一项，预期为 `/usr/bin/sudo`。

```sh
/usr/bin/plutil -extract ProgramArguments.0 raw -o - /Library/LaunchAgents/cn.crossdesk.loginwindow.plist
```

如果重启后 `loginwindow/crossdesk.log` 仍没有新版本的启动记录，在本机登录后查看本次开机的早期启动信息。它只记录启动阶段和失败原因。没有记录时，不能确定系统是否调用了应用。

```sh
/usr/bin/log show --last boot --style compact --predicate 'process == "CrossDesk" AND eventMessage BEGINSWITH "CrossDesk LoginWindow:"' | tail -n 12
```

**登录窗口有画面但不能操作，进入桌面后一切正常**时，先保留现有授权。确认控制端没有开启“仅查看”。将指针明显移开一段距离，停一秒，再点击用户头像或按 Tab，观察 Mac 上的选中状态或焦点是否改变。仅看到 Android 端的指针移动不能确认 Mac 已响应。排查时无需远程输入或提供密码。本机登录后查看最近一次启动的记录。

```sh
grep -E 'Build identity:|LoginWindow:|Remote pointer input received|Remote input result:|Mouse command skipped' "$HOME/Library/Logs/CrossDesk/loginwindow/crossdesk.log" | tail -n 25
```

看最近一次 `LoginWindow: starting` 之后的记录。`post_events=false` 表示这个会话没有通过系统的事件发送权限检查。`input received, queued=true` 表示输入已到达并进入队列。`event submitted` 表示应用已向 macOS 提交事件，登录界面是否响应仍需看实际画面。诊断只记录各阶段的首次状态，不包含按键内容和指针坐标。

如果日志包含 `Quartz session`，可从 `on_console` 判断应用所在的图形会话是否在本机控制台。指针停下后，`pointer feedback` 中的 `moved` 表示 Mac 上的指针位置是否有明显变化，`at_target` 表示是否接近远端请求的位置。在原地点击或连续移动时可能没有这条记录。这个检查无法确认按钮点击和键盘输入是否生效。

**登录后也无法查看画面或操作键鼠**时，按以下步骤检查桌面权限。

在“系统设置 → 隐私与安全性”中检查 CrossDesk 的屏幕录制与辅助功能权限。更换应用位置或签名、更新开发构建后，可能需要重新授权并重启应用。

同一团队正式签名且应用标识与签名要求兼容的版本，正常升级通常可以沿用权限。从未签名或 ad-hoc 旧版升级到 Developer ID 版后，退出旧版并启动新版，新版会在后台处理当前用户的辅助功能和录屏权限迁移，再引导重新授权。每项权限的完成状态会单独保存。

[固定自签名版](BUILD.md#自用构建的固定自签名证书)首次切换签名时可能需要重新授权。它不会自动迁移或重置权限。后续更新请使用同一张证书，避免与临时签名包交替安装。

迁移失败或中断时，打开“设置 → 系统权限”，点击“重试权限迁移”。也可选择“稍后”继续使用客户端，受影响的被控功能在授权后启用。若系统设置仍显示已授权但功能异常，彻底退出 CrossDesk，在对应权限列表中移除旧条目后重新添加 `/Applications/CrossDesk.app`，再启动应用。

问题仍存在时，再次退出 CrossDesk，在当前登录用户的终端中仅执行与故障对应的一条命令，重置 CrossDesk 的该项授权。

```bash
# 录屏权限异常
tccutil reset ScreenCapture cn.crossdesk.app
# 辅助功能权限异常
tccutil reset Accessibility cn.crossdesk.app
```

执行后重新启动 CrossDesk，按提示在系统设置中授权。仍有旧路径或旧版本条目时，可在对应权限列表中移除旧条目后重新添加当前应用。

## 会话工具栏里没有麦克风，或被控电脑录不到声音

- **没有麦克风图标。** 在控制端打开会话工具栏或移动端悬浮菜单，确认已关闭仅观看，且被控电脑和控制端的 CrossDesk 都支持麦克风透传。
- **有图标，但录不到声音。** 在控制端开启麦克风共享，确认系统默认麦克风有输入，并允许 CrossDesk 访问它。然后在被控端的会议或录音应用中选对应的虚拟麦克风。[各系统的输入设备名称](USER_GUIDE.md#microphone-forwarding)
- **被控 Mac 提示虚拟麦克风不可用。** 先到 macOS **系统设置 → 声音 → 输入** 查找 `CrossDesk Microphone`。如果缺少设备，按安装状态处理。[检查被控 Mac 的虚拟麦克风](USER_GUIDE.md#macos-virtual-microphone)

## Linux Wayland 无法捕获画面

Wayland 画面捕获依赖启用了 Wayland 支持的构建、宿主系统 PipeWire 0.3 和桌面门户授权；无法捕获时也可在 X11 会话中对比验证。构建选项见 [Linux 构建说明](BUILD.md#linux)。

## Linux 电脑未连接显示器或没有图形会话

正常启动 CrossDesk 即可自动发现并选择当前用户的已有 X11 桌面，保留原来的 Dock 和应用，无需知道显示编号；多个会话会根据登录状态和活动状态自动选择。只看到 CrossDesk、背景一片黑，通常是创建了未运行桌面环境的裸 Xvfb；请改为复用原桌面。需要独立虚拟桌面时安装 `xvfb xfce4 dbus`，使用 `--headless-size 1920x1080 --headless-session startxfce4`。部署与限制见 [Linux 无头运行](HEADLESS.md)。

## Windows 锁屏后无法操作

在被控电脑检查 CrossDesk Service 是否安装、是否运行，并保持 CrossDesk 客户端运行。便携版可在“设置 → 锁屏控制服务”安装。服务状态检查命令见 [Windows 服务说明](../README_ZH.md#windows-service)。

“断开连接后自动锁屏”可用不代表锁屏控制服务可用：锁屏由客户端调用系统功能，输入登录密码则需要服务。若 Android 手机能看到登录界面但输入法无法输入，可在远程键盘中切换到 **电脑键盘**，对比数字、字母与回车是否有效；反馈时注明两端版本、安装版或便携版，以及两种键盘的表现。

若电脑键盘可用而手机系统输入法不可用，请用完整 Windows 安装包更新被控电脑，使客户端、服务和会话辅助程序来自同一版本。只更新手机端或替换 `CrossDesk.exe` 可能仍使用旧服务。

若日志出现 `Secure desktop text injection failed: error=unknown_command`，通常表示服务与主程序版本不匹配。安装版请用完整安装包修复；自行部署构建的用户按 [Windows 服务更新步骤](USER_GUIDE.md#windows-service-development-update) 更新服务后重连。

## Windows 被控端用百度输入法时，中文双引号打不出来

先看会话工具栏中的隐私屏是否开启。百度输入法 6.1.13.13 在中文标点模式下会自动补齐一对 `“”`，再把光标移到中间。隐私屏的本地输入屏蔽会拦下输入法生成的这些按键，因此可能出现中文逗号正常、双引号没有上屏的情况。

需要保持隐私屏时，可在被控端切换到微软拼音。桌面会话若已启用剪贴板同步，也可在控制端复制 `“”` 后粘贴到远端。如果隐私屏原本就没有开启，请在反馈中注明在哪一端切换了输入法、输入文字的应用和两端 CrossDesk 版本。

## 移动端连接后没有进入隐私屏

Android、iOS 和鸿蒙原生移动端可在悬浮菜单直接开关“隐私屏”，按钮显示电脑确认的状态。开启时会遮住电脑画面并屏蔽本地键鼠。自动开启还需电脑勾选“被连接时开启隐私屏”，并处于支持遮罩的桌面；锁屏、登录界面及尚未附加用户界面的无人值守模式不提供遮罩。

旧客户端可能不提供隐私屏控制，请确认两端已更新且移动端有该入口。若提示失败，查看电脑返回的原因；旧版或 Web 控制端同时在线时可能阻止开启。“断开连接后自动锁屏”是独立功能。Windows 被控端可通过 Ctrl+Alt+Shift+F12 应急恢复本地显示与输入。

## 被控 Windows 电脑没有接显示器

CrossDesk 会自动选择可用的采集方式，并尝试使用随 Windows 安装包或便携包提供的虚拟显示器。请确认 CrossDesk Service 已安装且可运行；未安装服务时，普通权限下可能无法准备虚拟显示器。

无人值守模式会优先恢复已记录的显示分辨率，没有记录时使用 1920×1080。驱动不可用时，仍可能进入系统提供的兼容画面，分辨率和帧率会降低。接入真实显示器后重新连接，也可以检查是否恢复正常画面。

安装包附带的驱动位于 `usbmmidd_v2`，许可文件随包提供。卸载安装版会移除由 CrossDesk 安装的驱动，原先为其他软件安装的驱动保持不动。便携版需要手动移除时，可在设备管理器中卸载“USB Mobile Monitor Virtual Display”。

## 修改密码后连接失败

密码使用 6 位数字或英文字母，区分大小写。ID 模式修改时需连接服务器，等待成功并重新连接后使用新密码；IP 直连使用独立密码，修改成功后立即生效。控制端保存的旧密码需要重新输入。

## 密码正确，仍提示不是可信设备

被控电脑可能开启了“仅允许可信设备控制”。先在控制端复制配对信息，再到被控端的可信名单添加并核对指纹；手机入口为 **设置 → 本机配对信息**。旧客户端、当前终端 CLI 和 MCP 都无法进行此配对。换设备或清除应用数据后可能需要重新配对，详见 [可信设备说明](CONNECTIONS.md#trusted-devices)。

## 收到的文件在哪里

桌面端见 **☰ → 设置 → 文件保存路径**。iOS 收到的文件位于应用的 `Documents/Received`，可从分享入口导出。Android 和鸿蒙通过会话中的保存 / 导出入口保留文件；Android 会在结束会话后清除临时接收文件，请在断开前导出。

## 关闭主窗口后为什么还能连接

关闭主窗口会隐藏窗口，客户端仍在后台运行。需要结束程序时，从系统托盘或 macOS 菜单栏中选择退出。

## Windows 没有安装 CUDA，如何编译

可以先使用 `--USE_CUDA=false` 构建。需要 CUDA 编解码支持时，按 [构建指南](BUILD.md) 安装对应依赖；PowerShell 中设置环境变量应使用 `$env:CUDA_PATH = "实际安装目录"`。

## iOS 构建产物为什么不能直接安装

从 [App Store](https://apps.apple.com/app/id6828859211) 可直接安装。GitHub 构建产物若标为未签名，需要自己的签名才能装到设备上，也可通过 Xcode 签名运行。见 [iOS 构建要求](../apps/ios/README.md)。

---

<a id="english"></a>

## English

[Back to README](../README.md)

| Symptom | What to check |
| --- | --- |
| Server disconnected / TLS error | Network access, signaling endpoint, certificate dates, hostname, and system trust. See [self-hosting](SELF_HOSTING_EN.md). |
| Remote device offline | Keep the host running, connect both sides to the same signaling server, and copy its current ID again. |
| P2P connection failed | The default connection policy already allows TURN relay fallback. Enable Force Relay in Settings, save, and reconnect to troubleshoot direct connections. For self-hosting, check Coturn and relay/media firewall ports. Review [release compatibility notes](https://github.com/kunkundi/crossdesk/releases). |
| Black screen / no input on macOS | Grant Screen Recording and Accessibility, then reopen the app. Release updates with compatible signing identities normally retain permissions. For migration or stale grants, see [macOS permission repair](#repair-macos-permissions). |
| Microphone icon missing | Open the session toolbar or the mobile floating menu and turn off view-only mode. Both the controller and the desktop host need a version that supports microphone forwarding. |
| Host app receives no microphone audio | Enable microphone sharing on the controller and check its default input and microphone permission. Select the virtual microphone in the host app. [Device names by platform](USER_GUIDE_EN.md#microphone-forwarding) |
| Virtual microphone unavailable on a Mac host | Look for `CrossDesk Microphone` in **System Settings → Sound → Input** on that Mac. [Check the Mac host’s virtual microphone](USER_GUIDE_EN.md#macos-virtual-microphone) |
| No capture on Linux Wayland | Check the Wayland build option, host PipeWire 0.3, and desktop portal permission. Compare with an X11 session. See [Linux build instructions](BUILD_EN.md#linux). |
| Linux host has no monitor or graphical session | Start CrossDesk normally to automatically discover and select your existing desktop, preserving its Dock and apps; no display number is needed. A bare Xvfb shows only CrossDesk on a black background; use an existing session or install Xfce and specify `--headless-session startxfce4`. See [Linux headless operation](HEADLESS_EN.md). |
| Cannot control a Windows lock screen | Install/start CrossDesk Service and keep the host client running. See [service commands](../README.md#windows-service). |
| Android can connect but cannot type a Windows login password | Locking on disconnect does not verify service availability. Check CrossDesk Service, then compare the phone IME with **Computer keyboard** in the remote keyboard panel. Include both client versions, installer/portable edition, and both keyboard results in the report. |
| Chinese double quotes disappear with Baidu Pinyin on a Windows host | Check whether the privacy screen is on. Its local input guard blocks the keystrokes Baidu Pinyin 6.1.13.13 generates to complete paired quotes. To keep the screen private, switch to Microsoft Pinyin on the host or paste the quotes if clipboard sync is already enabled. If the privacy screen was off, report which computer switched input methods, the affected app, and both CrossDesk versions. |
| Privacy screen does not activate for a mobile connection | Use **Privacy screen** in the native mobile floating menu. Update both clients if the entry is missing. Automatic activation also requires the host setting and a supported user desktop; older or Web controllers connected at the same time may prevent it. Locking on disconnect is separate. |
| Mac host has no monitor attached | In a signed-in session with Screen Recording permission, **Create a virtual display when no monitor is connected** is on by default. When only the macOS placeholder or no output is available, CrossDesk creates a virtual display at 1920×1080. During a connection, select **Settings → Resolution** in the control bar to switch to 2560×1440 or 3840×2160 (4K). CrossDesk reuses existing displays, including Snug. The managed display remains available between connections and is released when idle after a monitor is attached or the setting is disabled. |
| Windows host has no monitor attached | CrossDesk automatically selects a capture method and tries the bundled virtual display. Check that CrossDesk Service is installed and running. Unattended mode prefers a saved resolution, otherwise 1920×1080. If the driver is unavailable, resolution and frame rate may be limited. Reconnect after attaching a physical monitor to check recovery. |
| Removing the bundled virtual display driver | The installer removes a driver installed by CrossDesk. For a portable build, uninstall “USB Mobile Monitor Virtual Display” in Device Manager when it is no longer needed. |
| Saved password no longer works | Use six case-sensitive ASCII letters or digits. ID password changes require a server connection; wait for confirmation. Direct IP has a separate password that applies immediately after a successful change. Enter the new password on the controller. |
| Correct password but device is not trusted | Copy the controller’s pairing information, add it to the host’s trusted list, and compare fingerprints. Mobile: Settings → This device’s pairing info. Older clients, the current terminal CLI and MCP cannot complete this pairing. |
| Cannot find received files | Desktop: Settings → File Save Path. iOS: share from `Documents/Received`. Android / HarmonyOS: use the save/export action. Export Android files before disconnecting, as its temporary received files are cleared when the session ends. |
| Main window closed but app still running | Closing hides the window. Use the tray/menu-bar exit command to quit. |
| Windows build without CUDA | Build with `--USE_CUDA=false`, or follow the [CUDA build instructions](BUILD_EN.md). Use `$env:CUDA_PATH` in PowerShell. |
| iOS artifact cannot be installed directly | Install from the [App Store](https://apps.apple.com/app/id6828859211), or sign the unsigned build yourself. See [iOS installation](../apps/ios/README.md). |

### Repair macOS permissions

After local sign-in, run `/bin/bash /Applications/CrossDesk.app/Contents/Resources/login_status.sh` to check the installed job and recent startup. For older builds, download the [standalone script](../apps/desktop/scripts/macos/login_status.sh) and run it with `/bin/bash`. It reads local status and prints a short summary without uploading data. `binding=other` means the launch job belongs to another account. `online=1` and `controller=1` indicate events observed at least once since boot. They do not indicate current availability.

If the Mac appears offline until local sign-in after installing the 1.7.10-5 test build, quit CrossDesk and install the full updated `.pkg`. Replacing only the app leaves the old system launch job in place. The installer retains the bound account. Check that autostart is enabled for that account. The first command below should print `/usr/bin/sudo`. If there is no new login-window log after reboot, the second command checks early startup messages from the current boot.

```sh
/usr/bin/plutil -extract ProgramArguments.0 raw -o - /Library/LaunchAgents/cn.crossdesk.loginwindow.plist
/usr/bin/log show --last boot --style compact --predicate 'process == "CrossDesk" AND eventMessage BEGINSWITH "CrossDesk LoginWindow:"' | tail -n 12
```

If only the login window ignores input and the desktop works after sign-in, leave the desktop permissions in place. Turn off view-only mode, move the pointer a visible distance and pause for a second. Click the account icon or press Tab and check for a focus change on the Mac. Android may display a moving pointer even when the Mac cursor stays still. After signing in locally, check the latest session in `~/Library/Logs/CrossDesk/loginwindow/crossdesk.log`. You do not need to share a password or a full log.

`post_events=false` means the login session did not pass the event posting permission check. `input received, queued=true` confirms that the host queued an input event. `event submitted` indicates submission to macOS. Check the screen for an actual response. These diagnostics omit keystrokes and pointer coordinates.

When available, `on_console` reports whether the app's Quartz session is on the console. After a pause in pointer input, `pointer feedback` reports whether the Mac cursor moved and whether it ended near the requested target. A click in place or continuous motion may produce no sample. Cursor feedback cannot confirm a click or keystroke.

If the problem also affects the desktop, check its permissions below.

Release upgrades with compatible signing identities normally retain permissions. After upgrading an unsigned or ad-hoc build to Developer ID, quit the old app and launch the new version. It migrates Accessibility and Screen Recording in the background for the current user, then guides you through authorization. Completion is saved separately for each permission.

[Self-signed builds](BUILD_EN.md#persistent-self-signing-for-personal-builds) may need fresh grants when you first switch signing identities. They never migrate or reset permissions automatically. Use the same certificate for future updates and avoid switching back to ad-hoc packages.

For failed or interrupted migrations, open **Settings → System permissions** and choose **Retry migration**. Choose **Later** to continue using the client. Affected host features become available after authorization. If access appears enabled while capture or input still fails, quit CrossDesk, remove the old entry from the affected privacy list, add `/Applications/CrossDesk.app` again, and reopen the app.

If the issue persists, quit CrossDesk and run only the command for the affected permission in the logged-in user's terminal.

```bash
# Screen Recording permission issue
tccutil reset ScreenCapture cn.crossdesk.app
# Accessibility permission issue
tccutil reset Accessibility cn.crossdesk.app
```

Reopen CrossDesk and grant the requested permission in System Settings. If entries for older paths or builds remain, remove the old entry from the affected permission list and add the current app again.

If the issue persists, [open an issue](https://github.com/kunkundi/crossdesk/issues) with both OS versions, client versions, connection mode, and reproduction steps. Remove passwords and private device information from logs or screenshots before sharing them.
