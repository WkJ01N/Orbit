# WeMUST 课中点名提醒

在 WeMUST 同步卡片打开「课堂考勤监测」。其下的「课中后台点名提醒」默认开启，两项强提醒默认关闭。关闭后台提醒后，仍可在前台查看考勤和检查历史记录。

## 触发规则

后台以 25 秒为轮询间隔。仅处理进行中、状态为 `NOT` 且有有效 ID 的点名。剩余时间按服务端时钟计算，以下时机均指首次读到满足条件的结果。

| 情况 | 行为 |
| --- | --- |
| 一签剩余时间大于 5 分钟 | 记住 ID，暂不通知 |
| 一签剩余时间大于 0 且小于等于 5 分钟，或未提供有效截止时间 | 立即提醒 |
| 同课次已有完成记录、教师补签、Zoom 登录、至少两条历史记录，或更早观测到不同 ID | 按二签及以后立即提醒 |
| 已提醒过同一条点名 | 重新打开应用、重建服务或修改提醒级别都不重发 |
| 已签、补签、结束、下课或关闭监测 | 撤回当前点名通知并停止相应响铃 |

两个层级分别选择高优先级通知或强提醒。强提醒只响一轮，最多 30 秒，受签到截止和课程窗口结束时间限制。打开 Orbit 或点击「去 WeMUST 签到」即可停铃。停铃不更改签到状态，签到由本人在官方应用完成。

仅后台点名轮询受课程窗口限制。相邻或重叠课程合并，考试和已删除课次不参与。前台保留原有考勤查询，临近上课时可以静默续期。Android 使用独立进程、单个边界闹钟和静默前台服务。Windows 需要 Orbit 仍在托盘运行。

## 实机验证

使用允许测试的课次和账号，安排两节连堂及一段无课间隔。用另一节课验证新的一签。测试过程无需导出账号、令牌或请求头。

1. **设置与权限**。在 Android 14 或 15 上安装 Orbit 与官方 WeMUST，允许通知和精确闹钟，登录后同步课表。确认三个开关的默认值。分别切换两项强提醒，重启后检查设置。关闭总开关应收起所有子项。
2. **课中启停**。在上课前打开一次 Orbit 并退到后台，从最近任务划掉界面。课前没有点名监测通知，上课后应出现静默监测通知。锁屏后保持监测，连堂交界处不中断。最后一节下课后通知消失。可用 `adb shell dumpsys activity services com.must.orbit.orbit` 对照 `OrbitAttendanceMonitorService` 的存活时间。系统设置中的「强行停止」与划掉界面是两种操作。
3. **一签**。两项强提醒都关。由教师发起超过 6 分钟的一签，剩余 6 分钟时应无提示，首次读到剩余不超过 5 分钟时应有高优先级通知。等待两个轮询周期并重开 Orbit，确认同一 ID 只提醒一次。用另一课次的 3 分钟一签验证首次读到就提醒。
4. **撤回与后续点名**。保留未读通知，直接在官方应用签到，下一次读到完成状态后通知应撤回。教师再次发起 10 分钟的点名，应立即提示第 2 次。第三次应显示第 3 次。点击通知或按钮应优先打开官方课表，无法打开深链时回退到官方应用。
5. **独立强提醒**。用不同课次分别验证仅一签、仅二签及以后、全部开启。仅选中的层级响铃，打开 Orbit 或从通知、应用内横幅去签到均可停铃。确认没有答题页，已有课程答题与 DDL 确认状态保持独立。
6. **恢复与清理**。在下一节课前重启设备并解锁，或变更系统时区，检查后续课程按新的本地时间启动。课中关闭后台提醒、关闭监测或退出账号，应立即停止服务。换号后确认不沿用原账号的提醒记录。
7. **登录过期**。在测试环境让当前令牌过期。课中后台首次收到过期响应后应停止轮询，仅出现一条登录提示。点开 Orbit 完成刷新，确认新令牌可恢复监测。
8. **Windows**。允许 Orbit 发送系统通知，最小化到托盘，重复第 3 至 5 步。点击通知应打开 Orbit 课表并停铃。确认下课后没有后台考勤轮询，下一节课开始时恢复，完全退出后停止。

## 文件变更清单

下表中 Android 主代码与测试的包路径均为 `com/must/orbit/orbit/`，分别位于 `android/app/src/main/kotlin/` 和 `android/app/src/test/kotlin/`。

| 位置 | 文件 | 修改内容 |
| --- | --- | --- |
| `lib/models/` | `wemust_sync.dart`、`wemust_attendance.dart` | 开关默认值、旧配置兼容、点名开放状态 |
| `lib/services/` | `wemust_checkin_alert_policy.dart`、`wemust_checkin_alerts.dart` | 触发决策、连堂窗口、跨平台调用、Windows 持久化去重 |
| `lib/services/` | `wemust_attendance_cache.dart`、`wemust_attendance_service.dart`、`wemust_timetable_client.dart` | 匿名账号标识、令牌续期、按点名复用历史、响应解析 |
| `lib/providers/` | `wemust_attendance_providers.dart`、`wemust_sync_providers.dart` | 课中调度、托盘轮询、前后台衔接、换号与登出清理 |
| `lib/` | `app.dart`、`core/routing/notification_listener.dart`、`features/import/wemust_import_card.dart` | 启动初始化、点击通知、分层设置 |
| `lib/l10n/` | `app_en.arb`、`app_zh.arb`、`app_zh_Hans.arb`、`app_zh_Hant.arb`、`app_localizations.dart`、`app_localizations_en.dart`、`app_localizations_zh.dart` | 简中、繁中、英文文案和生成代码 |
| `android/app/` | `build.gradle.kts`、`src/main/AndroidManifest.xml` | JVM 测试依赖、服务、接收器及通知跳转入口 |
| Android 主代码 | `MainActivity.kt`、`OrbitAttendanceScheduler.kt` | 原生通道、Android Keystore 加密、闹钟、进程间状态与重启恢复 |
| Android 主代码 | `OrbitAttendanceAlertPolicy.kt`、`OrbitAttendanceMonitorService.kt`、`OrbitAttendanceNotifications.kt` | COES 签名、只读轮询、历史兜底、持久化去重、通知和过期提示 |
| Android 主代码 | `OrbitReminderManager.kt`、`OrbitDeadlineStrongSession.kt`、`OrbitStrongReminderService.kt`、`OrbitWemustLauncher.kt` | 独立通知通道、打开即停铃、官方应用跳转 |
| `windows/runner/` | `strong_reminders.cpp` | 高优先级通知、限时响铃、撤回和原生自测 |
| `test/` | `wemust_checkin_alert_policy_test.dart`、`wemust_attendance_test.dart`、`wemust_attendance_ui_test.dart`、`support/memory_attendance_cache.dart` | 判定边界、账本、续期、托盘、设置和通道测试 |
| Android 测试 | `OrbitAttendanceAlertPolicyTest.kt`、`OrbitAttendanceMonitorTest.kt` | JVM 签名与规则对照、Robolectric 通知及调度集成测试 |
| `docs/` | `wemust-roll-call-alerts.md` | 规则、实机步骤与本清单 |
