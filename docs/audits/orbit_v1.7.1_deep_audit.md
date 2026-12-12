# Orbit v1.7.1 全栈深度审计

## Executive Summary 速览表

**最先修复同日多节课的批量编辑。** 同一门课上午、下午各一节，只想统一修改教室，当前实现会给两节生成同一主键。数据库事务可以完整提交这个错误结果。类似的风险还出现在旧弹层保存、冲突决策及快照恢复中，修复重点是写入前重新确认记录身份与修改版本。

| 等级 | 数量 | 判定与主要范围 |
|---|---:|---|
| P0 | **9** | 可导致进程终止、记录被错误删除或覆盖、备份或原生回执丢失。部分记录可从回收站抢救。没有将未经复现的网络攻击推测计入。 |
| P1 | **27** | 影响正确同步、提醒送达、恢复结果、持续可用性或常用操作，含有明确触发条件的资源压力。 |
| P2 | **6** | 可见性、诊断隐私、局部资源清理、主题与发布维护。 |
| 合计 | **42** | 数据 10、同步与状态 9、输入与隐私 8、原生平台 10、体验与维护 5。检查记录、测试建议和路线图不重复计数。 |

| 紧急顺序 | 发现 | 严重度 | 优先改动 | 首要证据 |
|---:|---|---|---|---|
| 1 | D01 同日多课次批量更新丢课 | P0 | 保留各自时间，写前拒绝重复主键 | `lib/data/repositories/schedule_repository.dart:680-719` |
| 2 | D05 旧冲突决定吞掉新修改 | P0 | 决策时比较最新待发操作 ID | `lib/data/database/app_database_sync.dart:729-778` |
| 3 | D06 快照恢复覆盖在途新修改 | P0 | 确认时冻结可替换范围，逐页复核 | `lib/data/database/app_database_sync.dart:682-697` |
| 4 | D04 DDL 完成动作覆盖延期或删除 | P0 | 在事务中只改用户操作的字段 | `lib/features/deadline/deadline_ui.dart:1580-1591` |
| 5 | D03 修改备注覆盖远端课表 | P0 | 重读活跃行，比较原备注 | `lib/features/session/session_note_sheet.dart:44-56` |
| 6 | D02 默认合并误删考试 | P0 | 合并冲突区分课程与考试 | `lib/data/database/app_database_backup.dart:23-34` |
| 7 | N01 Windows 试听重入终止进程 | P0 | 试听与停止按代次串行安装线程 | `windows/runner/reminder_audio.cpp:109-126` |
| 8 | N02 Windows 提醒状态被空文件覆盖 | P0 | 拒绝短写，读取失败保留原件 | `windows/runner/strong_reminders.cpp:38-40` |
| 9 | D07 同名导出失败破坏旧备份 | P0 | 同目录校验后再替换 | `lib/services/backup_file_export.dart:35-39` |
| 10 | S08 提醒整批失败被计作零失败 | P1 | 传播失败并在无差异同步时重试 | `lib/providers/reminder_providers.dart:519-525` |

**阅读索引**　数据完整性见第 1 节，状态管理与同步见第 2 节，安全和隐私见第 3 节。第 4 节包含跨平台对照与逐类资源清单。UI 与可维护性、测试盲区、v1.8.0 路线图分别见第 5、6、7 节。

### 审计口径

- **日期与快照**　2026-12-12，`pubspec.yaml:4` 为 1.7.1+55。审计期间工作区有其他并行提交与编辑，本文固定到 `996976204358581f0b038dd6390f050a7513df7d`。含发布说明后已合入的提醒、同步和界面优化，已移除旧 CloudBase 后端。所有仓库路径按此提交、从 1 开始计行，SDK 引用另标。可用 `git show 9969762:相对路径` 复查。结论不能直接外推到早先安装包。
- **覆盖方法**　从入口、模型、数据库事务、偏好、待发队列一路追踪到平台回调和测试。清点 lib 下 285 个 Dart 文件、test 下 162 个 Dart 文件（152 个测试入口）、6 个集成测试入口、Android 主源码 26 个 Kotlin 文件、Windows runner 18 个 C++ 源与头文件。数量是清单规模。对关键链路逐段核对，未逐行复审所有第三方源码、生成文件与二进制。
- **验证边界**　只读静态核查与时序推演。每条触发步骤供后续离线复现，未运行构建、分析器、自动化测试、真机、现场网络验证或破坏性实验。未读取受保护字体。风险按触发后的后果排序，不能从静态证据估计发生概率。仅新增本报告。
- **架构界线**　`lib/data/database/app_database_backup.dart:16-20`、`lib/data/database/app_database_backup.dart:183-185` 在数据库事务中调用偏好恢复，`lib/features/settings/export_backup_actions.dart:361-378` 对普通异常做补偿。`lib/data/database/app_database_reminders.dart:158-181` 让确认和撤销计划同事务，`lib/data/database/app_database_reminders.dart:357-389` 在物化时重查回执。`lib/services/cloud_sync_queue.dart:6-19` 让同步任务串行并隔离失败。SQLite 之外的偏好、文件、远端和系统通知各有独立提交时刻，D05、D06、S04、S09 正好跨越这些边界。
- **构建与可选组件**　`pubspec.yaml:50-56` 指向本地适配包，`third_party/ORBIT_ADAPTATIONS.md:6-8` 描述视频组件按需加载。`tool/build_components.py:25-27`、`tool/build_components.py:92-93` 生成并核对组件摘要，`.github/workflows/release.yml:60-76` 将目录纳入发布。客户端同步后端选择见 `lib/providers/account_sync_providers.dart:63-75`，更新元数据优先级见 `lib/services/app_update_service.dart:69-94`。报告没有假定外部服务的部署配置。

## 1　先保住用户的修改

### D01 · P0　整门课改教室会把同日两节课合成一节

- **路径**　`lib/features/session/session_edit_sheet.dart:388-424`、`lib/features/session/session_edit_sheet.dart:470-475`、`lib/models/course_operation.dart:24-29`、`lib/data/repositories/schedule_repository.dart:257-279`、`lib/data/repositories/schedule_repository.dart:680-719`、`lib/models/course_session.dart:88-108`、`lib/data/database/app_database.dart:110`、`lib/data/database/app_database.dart:417-460`。
- **触发与影响**　同日、同课号、同班号有 09:00 和 14:00 两个非周期课次，各有备注。打开上午课，只改教室，选择全部。普通系列的分组键没有时间，保存却把两节的起止都换成上午时刻。冲突扫描排除了所有目标，两条新记录计算出相同 ID，SQLite 的 `REPLACE` 只保留后写入者。课次、备注和排队上传的结果都可能少一份。周期课程走另一条分支。
- **最小改动**　预览和提交共用同一份字段差异。时间未变时沿用各课原时间，提交事务先断言 `newIds.toSet().length == targets.length` 并检测目标间重叠，冲突时不删原行。验证两个时间和两份备注均保留。

### D02 · P0　备份合并会把时间重叠的考试当成普通课程冲突删除

- **路径**　`lib/features/settings/export_backup_actions.dart:338-345`、`lib/features/settings/export_backup_actions.dart:472-477`、`lib/data/database/app_database_backup.dart:20-34`、`lib/data/database/app_database_backup.dart:48-70`。普通导入使用的判断见 `lib/data/repositories/schedule_repository.dart:126-130`。
- **触发与影响**　本地有考试，备份仅含同时段的另一门普通课。选择合并课程。不同 ID 的活跃记录只要区间相交就进入删除集，考试进回收站，已绑定同步时还可生成远端删除。交换考试与课程也成立。这里的风险针对合并，用户明确选择全量覆盖时应另按覆盖语义处理。
- **最小改动**　统一重叠谓词，首先要求 `incoming.kind == stored.kind`，再比较有效区间。保留跨午夜考试语义。正反各导入两次，断言两条活跃且没有跨类型删除操作。

### D03 · P0　保存备注会覆盖刚同步的教室，甚至恢复已删除的课

- **路径**　`lib/features/session/session_note_sheet.dart:44-56`、`lib/data/repositories/schedule_repository.dart:593-603`、`lib/data/database/app_database.dart:384-393`、`lib/data/database/app_database_sync.dart:589-601`、`lib/models/course_session.dart:88-108`、`lib/models/course_session.dart:158-173`。
- **触发与影响**　A 打开备注，B 换教室或删除同一课，A 已经拉到变化后再点保存。弹层仍对原 `widget.session` 做复制。教室不参与 ID，整行替换写回旧教室或空删除时间，并将旧状态再次入队。此时没有并发 SQL 语句也能发生。
- **最小改动**　`saveNote(id, expectedNote, nextNote)` 在事务内重读活跃行，只改备注并用最新整行生成上传。记录消失或双方都改了备注时保留输入并提示重新确认。

### D04 · P0　旧 DDL 详情的完成按钮会撤销新截止日期

- **路径**　`lib/features/deadline/deadline_ui.dart:1375-1383`、`lib/features/deadline/deadline_ui.dart:1424`、`lib/features/deadline/deadline_ui.dart:1580-1591`、`lib/features/deadline/deadline_ui.dart:616-640`、`lib/services/moodle_deadline_sync_service.dart:114-129`、`lib/data/database/app_database_deadlines.dart:67-90`、`lib/data/database/app_database_sync.dart:642-648`。
- **触发与影响**　打开作业详情，等待 Moodle 延期并已落库，再切换完成状态。旧对象携带原日期整行覆盖，之后的同步也会收到旧值。另一条路径是编辑中收到云端删除，保存时用原 ID 新建未删除对象。提醒时间、归档和完成统计随之受影响。
- **最小改动**　完成动作只提交 `id + 期望完成状态 + 新状态`，事务内重读未删除行，沿用现有统计和出站写入。完整编辑对比打开时、当前库、草稿三份值，只合并实际修改字段。已删行需单独恢复。可参照 `lib/data/database/app_database_deadlines.dart:95-137` 的局部更新。

### D05 · P0　选用云端版本会删除冲突产生后新增的本地编辑

- **路径**　`lib/features/settings/webdav_conflicts.dart:124-128`、`lib/services/schedule_sync_coordinator.dart:574-581`、`lib/data/database/app_database_sync.dart:141-175`、`lib/data/database/app_database_sync.dart:388-413`、`lib/data/database/app_database_sync.dart:729-742`、`lib/data/database/app_database_sync.dart:773-800`。
- **触发与影响**　编辑 A 与远端 R 冲突，A 被移入冲突记录。离线再改同一实体生成新操作 B。对仍展示 A 与 R 的冲突选择云端。事务只比较冲突表中的旧操作 ID 和远端版本，随后按实体键清空出站表并应用 R。B 既未展示也未入冲突历史。保留本地分支已经会重设新编辑的基线版本。
- **最小改动**　决策事务内读取同键待发操作，若存在不同代次则拒绝旧选择，展示 B 与最新远端。删除只针对用户核对过的操作 ID。批量处理应返回失效项名单，其余决策仍可执行。

### D06 · P0　快照恢复会把恢复启动后的新修改一并清掉

- **路径**　`lib/providers/account_sync_providers.dart:464-487`、`lib/services/schedule_sync_coordinator.dart:479-505`、`lib/services/cloud_sync_queue.dart:13-19`、`lib/data/database/app_database_sync.dart:563-581`、`lib/data/database/app_database_sync.dart:682-697`。
- **触发与影响**　用户确认恢复后暂停某页 GET，在另一入口保存该页同一课的新备注或完成一次校方导入，再放行该页。网络等待在本地串行区外，恢复写入跳过常规的版本保护，按键删除全部待发与冲突记录。若第二页失败，游标还未提交，重放第一页也会覆盖两次尝试之间的新编辑。用户授权丢弃的旧修改和后来产生的修改无法区分。
- **最小改动**　持久化恢复开始时每个受影响键的操作 ID、冲突版本与本地写入代次。应用每页时在同一事务比较，只有未变化的键可替换并精确清理，其余保留为待确认冲突。恢复进度与该页 SQLite 写入一起提交，偏好另存幂等步骤。

### D07 · P0　导出同名备份时中途失败会破坏上一份可用备份

- **路径**　`lib/features/settings/export_backup_actions.dart:117-137`、`lib/features/settings/export_backup_actions.dart:164-176`、`lib/features/settings/export_backup_actions.dart:216-228`、`lib/services/backup_file_export.dart:11-39`。
- **触发与影响**　Windows 已有一份可用的同名 JSON 或 Orbit 包，选择覆盖，写入期间磁盘空间不足或应用退出。普通导出直接写目标，包导出也先打开目标截断，完成后才比长度和 SHA-256。错误提示无法还原旧文件。Excel 和 ICS 也有相同写入顺序。风险限于用户选择的目标文件，应用内数据库仍在。
- **最小改动**　在目标同目录新建唯一临时文件，写完刷新关闭、校验后再用平台支持的原子替换。失败只清理临时文件。无法保证原子替换的文件提供方用新文件名，保留旧份。用写到一半报错的输出流断言旧文件哈希不变。

### D08 · P1　调课后从回收站恢复旧时段，两节共用提醒与统计身份

- **路径**　`lib/data/database/app_database.dart:426-460`、`lib/data/database/app_database_reminders.dart:46-57`、`lib/features/settings/deleted_sessions_page.dart:162-165`、`lib/data/repositories/schedule_repository.dart:303-322`、`lib/services/custom_reminder_planner.dart:142-144`、`lib/services/custom_reminder_planner.dart:229-231`、`lib/data/database/app_database_reminders.dart:383-389`、`lib/data/database/app_database_statistics.dart:320-326`。
- **触发与影响**　把上午 A 移到下午 B，B 的稳定身份指向 A。随后恢复回收站的 A。时间不重叠，恢复通过。两条活跃课次最终使用同一个稳定键，一条的确认可压掉另一条提醒，课次统计也可能只计一份。
- **最小改动**　恢复事务同时检查活跃记录的稳定键。提供撤销调课或独立复制的明确选择，复制需有独立统计与投递身份，禁止直接复用原别名。

### D09 · P1　同批恢复的课次互相不做冲突检查

- **路径**　`lib/features/settings/deleted_sessions_page.dart:85-90`、`lib/data/repositories/schedule_repository.dart:303-322`、`lib/data/database/app_database.dart:698-720`。
- **触发与影响**　删除 A，另建同时间不同课号 B 后也删除。一次勾选 A、B 恢复。每个候选只对开始时的活跃列表检查，已选入的候选没有加入该列表。结果两条都恢复，跳过数为零，与单条依次恢复不同。
- **最小改动**　在恢复事务内固定排序，逐条对活跃集与本批已接受集检查，成功即加入。按实际写入回报恢复数和冲突项。将 D08 的稳定键约束放在同一入口。

### D10 · P1　合并设置会清空未被替换规则的确认状态

- **路径**　`lib/models/portable_settings.dart:73-103`、`lib/services/schedule_backup_service.dart:297-306`、`lib/features/settings/export_backup_actions.dart:319-321`、`lib/features/settings/export_backup_actions.dart:394-395`、`lib/features/settings/export_backup_actions.dart:420-426`、`lib/data/database/app_database_reminders.dart:145-148`、`lib/services/custom_reminder_planner.dart:142-150`。
- **触发与影响**　确认本地一条仍有未来发送时刻的“直到确认”提醒。仅合并一份不含该规则的设置。规则和原生效时间保留，投递历史与计划却全部清空。重排再也读不到确认，有机会再次响铃。
- **最小改动**　合并前后按规则 ID 和调度字段求差集。在还原事务里仅重置确实被替换或移除的规则，保留本机独有规则及无关 DDL 的回执。恢复后连续重排两次仍应静默。

## 2　同步协议、持久化与 Riverpod

### S01 · P1　仅同步导入配置时，已打开的页面可用旧缓存覆盖新配置

- **路径**　`lib/services/schedule_sync_coordinator.dart:349`、`lib/services/schedule_sync_coordinator.dart:388`、`lib/services/schedule_sync_coordinator.dart:456-459`、`lib/services/schedule_sync_coordinator.dart:673-706`、`lib/providers/account_sync_providers.dart:138-145`、`lib/providers/import_providers.dart:21-35`、`lib/services/settings_service.dart:119-129`。
- **触发与影响**　预先加载配置，另一设备新增学期。这一轮普通增量只有学期、导入模板或节次方案，没有图标回填。偏好已更新，但这三种实体使 `_applyRemote` 返回 false，游标前移而刷新回调未运行。旧页面随后改模板，基于旧 future 整包保存，刚拉到的学期从本机消失。远端原件可能仍能找回。
- **最小改动**　单独收集 `importChanged`，即使只变动配置也推进配置刷新版本。共用一条读改写队列，在队列内读取最新持久化值，检查版本再应用字段差异。仅排队写字符串不能解决过期读取。

### S02 · P1　另一设备打开共享同步分类后，旧数据可能永久漏拉

- **路径**　`lib/services/sync_scope_service.dart:36-64`、`lib/services/sync_scope_service.dart:77-88`、`lib/services/schedule_sync_coordinator.dart:63-71`、`lib/services/schedule_sync_coordinator.dart:384-391`、`lib/services/schedule_sync_coordinator.dart:446-456`、`lib/services/webdav_sync_backend.dart:121-144`、`lib/services/webdav_sync_backend.dart:175-191`。
- **触发与影响**　共享策略下 A 关闭某分类，该类旧实体版本为 10。A 拉到版本 20 时跳过它并推进全局游标。B 只把该类打开，不再编辑那条实体。策略修改沿用实体游标，A 重新同步只收大于 20 的实体，最后却把新分类标为已合并。漏掉的数据不会因再次普通刷新自行出现。
- **最小改动**　计算 `enabled − applied`，仅对新增分类拉取完整快照并比较本地。无冲突可自动补齐，有冲突保留待处理标记。补齐成功才更新 applied。不要重置其他分类的有效游标。

### S03 · P1　切换同步分类后立即退页会留下半完成的合并

- **路径**　`lib/features/settings/sync_content_page.dart:60-97`、`lib/services/sync_scope_service.dart:90-105`、`lib/services/schedule_sync_coordinator.dart:63-71`。
- **触发与影响**　选择启用分类并在预览确认冲突。共享策略保存尚在等待网络时返回上页。保存成功后仍用页面 `ref.read` 取数据库、服务和同步器，已卸载时后续调用可失败。异常只有页面仍挂载时才展示。新策略已有效，用户刚选的冲突决定可能未提交。
- **最小改动**　把账号、预览版本和选择交给长生命周期 notifier 执行。持久化待合并阶段，确认成功再切换生效范围。页面只等待结果并在 mounted 后更新展示。仅在 await 后提前 return 仍会遗留已保存的策略。

### S04 · P1　远端已恢复而本地尚无恢复标记时，重启走普通上传

- **路径**　`lib/services/webdav_sync_backend.dart:254-280`、`lib/services/webdav_sync_backend.dart:323-328`、`lib/services/webdav_sync_backend.dart:341-368`、`lib/providers/account_sync_providers.dart:471-479`、`lib/providers/account_sync_providers.dart:495-517`。
- **触发与影响**　远端主文件已接受恢复 PUT，随后的读回连续断网，或进程在写入本地 pending 前退出。重启找不到恢复标记，走常规双向同步，旧待发修改可能参与上传或形成冲突，用户无法判断哪端已恢复。不同于 D06，此处还未进入本地恢复拉取。
- **最小改动**　提交前写入包含账号、旧验证标识和预期目标摘要的恢复意图。重启时先只读核对目标，确认已生效才进入恢复拉取，确认未写入才取消，结果不确定时保留快照并要求核对。不能简单提前写一个允许破坏性重放的布尔值。

### S05 · P1　同一学期切换 WeMUST 账号时，前一个账号的课会参与删除差异

- **路径**　`lib/features/import/wemust_import_card.dart:117-157`、`lib/providers/wemust_sync_providers.dart:318-358`、`lib/providers/wemust_sync_providers.dart:567-593`、`lib/services/wemust_schedule_sync_service.dart:31-36`、`lib/services/wemust_schedule_sync_service.dart:64-88`、`lib/services/wemust_schedule_sync_service.dart:200-207`、`lib/services/wemust_schedule_sync_service.dart:304-315`。
- **触发与影响**　A 导入后退出，保留课表。B 在同一设备、同一学期登录，有至少一节可导入且与 A 不同的课。归属只按学期来源判定，A 的缺席条目参与移除。身份比较发生在课表提交之后，清空的是已知 Moodle 事件列表。此时安全存储写入失败也无法回滚已改的课表。影响共享设备和换号，常规同账号增量不受此条件影响。
- **最小改动**　先完成身份验证，在本机安全存储内比较上次导入归属，变更或旧数据无归属时先展示将移除的数量并要求选择保留或替换。用本地随机账号标识划分归属，不把学号写到课表来源、备份或日志。给凭据提交失败保留可恢复状态。

### S06 · P1　作业移出查询窗口后会被误判成已完成

- **路径**　`lib/services/moodle_deadline_client.dart:261-267`、`lib/services/moodle_deadline_client.dart:281-291`、`lib/services/moodle_deadline_sync_service.dart:56-62`、`lib/services/moodle_deadline_sync_service.dart:104-110`、`lib/services/moodle_deadline_sync_service.dart:135-156`。
- **触发与影响**　上一轮作业可操作，旧截止日在窗口内。教师将日期调整到未来 180 天之外，或该事件不再属于当前查询范围。下一轮完整且无警告的列表缺少该 ID。代码只能看到旧日期仍在窗口，直接写入完成时间。再次返回可操作状态时常规更新保留已有完成时间，可能长期漏提醒。现有测试确认“消失即完成”是既有产品规则，这是该规则的反例。
- **最小改动**　明确的不可操作状态与列表缺席分开。仅缺席时保留未完成并标记待核对，按事件详情或用户确认再完成。连续缺席只能提高置信度，不能证明已提交。保留已有手工完成和删除标记。

### S07 · P1　停用或删除自定义规则写盘失败，界面仍显示新状态

- **路径**　`lib/features/settings/custom_reminders_page.dart:29-44`、`lib/features/settings/custom_reminders_page.dart:129-170`、`lib/providers/reminder_providers.dart:283-312`、`lib/services/settings_service.dart:353-355`。
- **触发与影响**　把启用中的规则关掉，令偏好写入返回 false。notifier 已改 `_latestSelection` 与界面状态，await 抛错后没有回滚，也没有重排。用户看到关闭，旧系统闹钟仍可响，重启后规则又出现。
- **最小改动**　保留最后成功快照和请求代次。只有最新一次失败时才回退 UI 与内部选择，并给重试入口。串行写入时让后续操作对成功快照应用差异，防止失败的修改被下次无关编辑带回。

### S08 · P1　提醒重排抛错返回零，校方同步把失败当成成功

- **路径**　`lib/providers/reminder_providers.dart:464-481`、`lib/providers/reminder_providers.dart:514-526`、`lib/providers/wemust_sync_providers.dart:525-549`、`lib/features/settings/export_backup_actions.dart:424-437`。
- **触发与影响**　课表或 DDL 已提交，在重排读取数据库或调用调度器时抛异常。底层 catch 写错误状态又返回 0，外层按失败数处理，显示零失败。下一轮无差异且上次失败数为零，校方同步不会主动重试。诊断页可能有错误，外层仍给成功反馈。
- **最小改动**　保留现有整数接口时让整批异常返回至少 1，并独立记录是否可重试。长期可用结构化结果区分阻断、部分失败和校验失败。下次无数据变化也重排，确认系统计划成功后才清标记。

### S09 · P1　备份已经提交，后处理失败却提示整次恢复失败

- **路径**　`lib/data/database/app_database_backup.dart:16-20`、`lib/data/database/app_database_backup.dart:183-185`、`lib/features/settings/export_backup_actions.dart:336-380`、`lib/features/settings/export_backup_actions.dart:394-426`、`lib/features/settings/export_backup_actions.dart:437-444`。
- **触发与影响**　还原课程和设置成功后，让清理历史、初始化字体或启动项同步抛错。SQLite 已提交且 committed 为真，外层仍走统一的恢复失败提示，用户可能再次执行覆盖。若进程在偏好回调完成而 SQLite 尚未提交时终止，进程内 catch 补偿也不能跨重启执行。
- **最小改动**　按准备、数据库已提交、后处理完成保存操作阶段。需与课表一致的历史清理放入同一事务，偏好写入用可重放的本地恢复记录。提交后只提示未完成的具体步骤，重试不得再次覆盖课表。

**依赖图核查**　`lib/providers/schedule_providers.dart:27-42` 的课程列表观察课程版本，DDL 同时观察课程和 DDL 版本。`lib/providers/schedule_providers.dart:65-88` 仅在两端均成功时替换展示快照。`lib/providers/account_sync_providers.dart:138-148` 同时推进多个版本，`lib/providers/import_providers.dart:31-48` 再从编辑动作触发同步。这里读写交叉属于动作回调，没有足够证据判定构建期循环。课程版本也会唤起 DDL 查询，批量更新应量测实际查询次数后再拆分刷新，优先修 S01 的漏失效。

## 3　输入边界、网络资源与隐私

以下用本地文件、合成响应和受控失败描述边界。涉及内存的条目标为 P1，源码能证明分配量随输入增长，特定机型是否终止进程仍需测量。

### I01 · P1　CSV、XLSX 与模板在大小检查之前整批读入

- **路径**　`lib/features/import/import_page.dart:113-136`、`lib/features/import/import_templates_page.dart:99-110`、`lib/services/schedule_import_service.dart:162-202`、`lib/services/schedule_import_service.dart:210-233`、`lib/services/xlsx_parser.dart:40`。
- **触发与影响**　一次多选几个大课表，或选择压缩后较小、展开后表格很多的工作簿。选择器请求全部字节，后续还保留原字节、解码内容和行列表。XLSX 在检查工作表之前就整体解码。模板路径同样先拿完整字节。解析 isolate 的超时不能限制选择器峰值和展开字节数。
- **最小改动**　先取路径或有界流，限制个数、单文件和整批实际读入量。CSV 限行数、列数和最大单元格长度。XLSX 在解码前检查目录条数、累计展开量，解压过程再按实测字节熔断。模板使用独立的小额度。边界测试断言超限时解析器未启动、旧课表无写入。

### I02 · P1　恢复包逐项有限额，整包磁盘与清单解码没有合理的共同预算

- **路径**　`lib/features/settings/export_backup_actions.dart:250-275`、`lib/services/background_package_service.dart:63-90`、`lib/services/background_package_service.dart:106-125`、`lib/services/schedule_backup_service.dart:354-370`、`lib/services/schedule_backup_service.dart:451-499`。
- **触发与影响**　恢复较大的纯 JSON，或含多段视频的合法 Orbit 包。纯 JSON 直接读字符串。包内上限为 100 项、清单 512 MiB、单媒体 8 GiB，提取时只累加当前条目。选择恢复范围前已有可能占满临时盘，JSON 字符串、对象树和 Base64 解码结果也可共存。逐资源校验位于 JSON 解析之后。
- **最小改动**　按清单、实际展开总量、可用临时盘设置预算，提取每块前累加校验。先验清单，再按引用和恢复选项提取媒体。对历史大包提供流式迁移，明确区分空间不足和数据损坏。测试中用很小的可注入额度模拟边界。

### I03 · P1　背景预览会完整解码原图并再生成原尺寸 PNG

- **路径**　`lib/services/background_asset_service.dart:44-62`、`lib/services/background_asset_service.dart:109-128`、`lib/services/background_asset_service.dart:139-147`。
- **触发与影响**　导入大幅照片或高分辨率动图。临时文件完整复制后再读到内存，首帧按原尺寸解码并输出 PNG。以 12,000 × 9,000、每像素 4 字节估算，单帧约 412 MiB，尚未计压缩数据及预览缓冲。finally 释放资源也无法消除瞬时峰值。
- **最小改动**　复制时按媒体类型计量字节，先获取尺寸并设总像素预算。预览基于目标盒尺寸缩采样，过大动图限制帧数及总解码量。失败清除临时文件，保持旧背景可用。

### I04 · P1　替换或清除背景后，旧媒体与文件名可能长期滞留

- **路径**　`lib/features/settings/background_editor_page.dart:135-148`、`lib/features/settings/background_editor_page.dart:182`、`lib/features/settings/background_editor_page.dart:242-248`、`lib/features/settings/background_editor_page.dart:337-352`、`lib/providers/background_providers.dart:19-29`、`lib/services/background_asset_service.dart:176-187`、`lib/models/background_settings.dart:63-70`、`lib/models/background_settings.dart:324-329`、`lib/services/background_package_service.dart:16-34`。
- **触发与影响**　保存视频 A，离开后再进入换成 B，或重置全部。编辑器清理候选只含本次导入，原来的 A 和海报不在其中。只清除单页且没有其他引用时，完整资产表还可能把旧名称与哈希写入备份清单。打包媒体本体按引用筛选，不能推断旧视频一定被导出。
- **最小改动**　提交成功后从旧表与本次导入并集挑候选，按最新解析后的页面引用和其他编辑会话复核，裁剪清单并回收无引用原件与海报。相同哈希在其他页仍使用时必须保留。

### I05 · P1　校方响应持续小量到达时，手动同步与退出可能一直排队

- **路径**　`lib/services/must_cas_client.dart:72-107`、`lib/services/must_cas_client.dart:168-196`、`lib/providers/wemust_sync_providers.dart:138`、`lib/providers/wemust_sync_providers.dart:201-230`、`lib/providers/wemust_sync_providers.dart:567-578`、`lib/services/cloud_sync_queue.dart:4-10`。
- **触发与影响**　让测试传输持续返回间隔小于 30 秒的数据块，却一直不结束响应。连接、等待响应头和流空闲各有保护，正文仍可一直 join。串行队列遇到已抛出的错误会恢复，未完成的 Future 却会占住队首。后续导入以及退出清理凭据均受影响。
- **最小改动**　一个总截止时间覆盖打开连接、跳转和读取，HTML 与接口数据分别设累计字节预算。到期取消订阅并中止实际请求，用操作代次禁止迟到结果落库。不能只给队列外层加 timeout 后放任后台提交。

### I06 · P1　WebDAV 所有响应都先完整缓存，错误正文也不例外

- **路径**　`lib/services/webdav_client.dart:75-107`、`lib/services/webdav_client.dart:237-244`、`lib/services/webdav_sync_backend.dart:341-368`、`lib/services/webdav_sync_backend.dart:549-561`。
- **触发与影响**　远端目录返回很大的列表、大历史快照或错误页，即使在 30 秒内结束，客户端也先把所有块加入 BytesBuilder。主文档再做 UTF-8 与 JSON 解码，写后验证还会同时持有待写与读回字节。低内存设备可能长时间停顿或同步失败。
- **最小改动**　按方法及状态码划分上限。先查声明长度，再按实际解码后字节数计量，失败响应只需状态与白名单头。读回校验可流式比较长度与摘要，超限不得确认本地待发操作。

### I07 · P2　Android 锁屏通知主动请求公开展示课程和作业详情

- **路径**　`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:277-308`、`lib/services/reminder_alarm_planner.dart:131-154`、`lib/services/deadline_reminder_planner.dart:41-50`。
- **触发与影响**　创建考试或带自定义标题的 DDL，在系统允许展示通知的锁屏查看。通道与通知均指定 PUBLIC，正文可能含课程、作业标题、考场及时间。最终展示受系统和已有通道配置控制，未声称绕过设备策略。
- **最小改动**　默认 PRIVATE，提供只有“有一条提醒”的公开摘要，允许用户主动开启详情。迁移时保留用户既有通道选择，在锁定和解锁状态分别检查内容。

### I08 · P2　历史提醒迁移的解析错误可把通知片段写入调试日志

- **路径**　`lib/services/android_native_reminder_service.dart:393-408`、`lib/services/reminder_alarm_registry.dart:21-30`、`lib/services/reminder_alarm_registry.dart:40-49`、`lib/models/reminder_alarm_spec.dart:56-78`、`lib/providers/reminder_providers.dart:519-525`。
- **触发与影响**　旧安装升级时旧提醒 JSON 损坏，解析错误对象直接进入 debugPrint。格式错误可带出错位置附近的输入片段，原记录有标题、正文与载荷。重排失败也直接记录异常及堆栈。影响能取得诊断输出的人，未据此认定出现过真实密码或令牌泄露。
- **最小改动**　只记录固定阶段、错误分类、计数和安全偏移。避免打印原异常、任意 Map 键和用户路径。用含虚构姓名与随机标记的坏数据截获 debugPrint，并断言标记、正文及关键头名称均不出现。

### 边界检查与已有保护

| 边界 | 已核对的实现与限制 |
|---|---|
| 本地存储 | `lib/data/database/app_database.dart:46-48`、`lib/data/database/app_database.dart:110-118` 打开常规 SQLite，课名等是普通列。`lib/services/settings_service.dart:119-129` 将配置作为 JSON 写偏好。`windows/runner/strong_reminders.cpp:38-40` 以本地应用数据下的 JSON 保存原生状态。这几处没有应用层内容加密。设备磁盘加密、实际 ACL 和备份策略需要在目标安装环境核查。敏感备份共享前可增加可选加密导出，避免把数据库、包和凭据视为同一保护级别。 |
| 凭据与身份 | `lib/services/secure_key_value_store.dart:10-23` 使用 FlutterSecureStorage。`lib/services/wemust_credential_store.dart:82-87`、`lib/services/wemust_credential_store.dart:117-138`、`lib/services/wemust_credential_store.dart:175-193` 先撤销可读标识，检查令牌年龄，退出逐键尝试清理。`lib/services/webdav_credential_store.dart:72-95` 末尾写用户名。`lib/models/wemust_sync.dart:197-215` 不把展示身份写入普通同步设置。`test/account_sync_test.dart:1072-1114` 对凭据导出有专门断言。 |
| 校方协议与诊断 | `lib/services/moodle_deadline_sync_service.dart:175-219` 处理失效令牌、重新登录和降级，`lib/services/moodle_deadline_client.dart:158-200` 在失效时更换 Cookie 会话和 sesskey，`lib/services/moodle_deadline_client.dart:281-315` 检查告警与游标。`lib/features/settings/wemust_debug_page.dart:64-65`、`lib/features/settings/wemust_debug_page.dart:98-100` 复制的是应用版本、固定跳转目标、时间和状态。 |
| TLS 与 WebDAV | `lib/models/webdav_sync.dart:26`、`lib/models/webdav_sync.dart:101-105` 默认拒绝 HTTP，`lib/features/settings/webdav_connection_form.dart:298-310` 允许显式开启。`lib/services/webdav_client.dart:88-91`、`lib/services/webdav_client.dart:376-391` 禁止自动跳转、构造 Basic 并收敛传输异常。HTTP 例外下凭据没有 TLS 保护，应持续提示并优先 HTTPS。自有 Dart 源码检索未发现全局证书放行。`lib/services/webdav_sync_backend.dart:420-428`、`lib/services/webdav_sync_backend.dart:469-492` 可见覆盖写验证与快照保留逻辑。 |
| 文件名与压缩包 | `lib/services/background_package_service.dart:71-84`、`lib/services/background_package_service.dart:106-119` 限定相对路径、拒绝重复名和符号链接并核对实际长度与 CRC。`lib/services/component_service.dart:27-46`、`lib/services/component_service.dart:87-99` 对目录清单、单文件名、长度和 SHA-256 做校验。没有把已拦截的路径穿越重复列作漏洞。 |
| 音频、图标与字体 | `lib/services/reminder_audio_service.dart:14-29`、`lib/services/reminder_audio_service.dart:113-134` 单文件 5 MiB，验证格式后用新 ID 命名。`lib/services/schedule_backup_service.dart:465-471` 音频备份总量 50 MiB，`lib/services/schedule_backup_service.dart:493-500` 另限字体。`lib/features/settings/launch_settings_page.dart:91-110` 启动图标选择器限制 10 MiB，压缩长度和像素量应分别校验。 |
| CSV、ICS 与更新包 | `lib/services/schedule_import_service.dart:169-172` 课表入口只接收 CSV/XLSX。`lib/features/settings/export_backup_actions.dart:216-228`、`lib/services/calendar_export_service.dart:119-146` 的 ICS 为导出，做转义与 UTF-8 折行，未找到对应 ICS 导入入口。`lib/services/app_update_service.dart:351-378`、`lib/services/app_update_service.dart:382-389` 用临时文件、实际字节计数和摘要校验，D07 可借鉴其顺序。 |

## 4　Android 与 Windows 的提醒状态机

### N01 · P0　Windows 试听线程乱序返回可终止整个进程

- **路径**　`windows/runner/reminder_maintenance.cpp:104-114`、`windows/runner/reminder_audio.cpp:34-40`、`windows/runner/reminder_audio.cpp:109-126`、`lib/features/settings/strong_reminder_page.dart:153-155`、`lib/features/settings/strong_reminder_page.dart:170-181`、`lib/features/settings/strong_reminder_page.dart:224-244`。
- **触发与影响**　让试听 A 在音频校验处等待，退出页触发 stop，再进入并启动 B。B 先完成校验并安装播放线程，A 后返回。每条原生命令各起独立线程，A 在校验前停止旧线程，校验后直接向可能仍可 join 的 `std::thread` 赋值。这种赋值会调用 `std::terminate`，普通 catch 无法拦住。仅有 A 和 stop 也可能出现退页后才响。该结论依赖上述交错，未声称实机已经崩溃。
- **最小改动**　接收命令时按顺序分配代次，stop 也推进代次。串行管理播放器，校验返回后在锁内复核代次，过期就取消，安装前确保旧线程已回收。用两个可控校验屏障验证迟到 A 不会启动或覆盖 B。

### N02 · P0　Windows 强提醒文件短写或读取失败可能清空队列和确认回执

- **路径**　`windows/runner/strong_reminders.cpp:38-40`、`windows/runner/strong_reminders.cpp:335-341`、`windows/runner/strong_reminders.cpp:406-410`、`windows/runner/strong_reminders.cpp:439`。
- **触发与影响**　磁盘不足使临时文件写入不全但重命名成功，或旧文件暂时无法读取。写入没有检查流的 write、close 状态，读取空内容或解析失败会初始化空 pending。窗口注册又把空对象写回。丢失范围包括原生待发、强提醒会话与 Flutter 未消费的 DDL 确认事件，课表 SQLite 不在这个文件中。
- **最小改动**　仅文件确实不存在时初始化。读取或解析失败保护原件并报错，优先从已校验的上一版恢复。开启流错误异常，校验写入、刷新和关闭后才替换，失败保留旧版。用短写、只读、损坏 JSON 分别验证旧文件与回执。

### N03 · P1　Android 恢复权限后仍可能补发已下课的课前提醒

- **路径**　`lib/services/reminder_alarm_planner.dart:127-140`、`lib/services/android_native_reminder_service.dart:309-319`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:44-46`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:410-431`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:458-481`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:502-504`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderReceivers.kt:20-38`。
- **触发与影响**　课前通知被拒而进入 deliveryPending。下课后、重试保留的 24 小时内恢复权限，再由维护或重启触发恢复。待重试分支排在当前时刻加一秒并提前继续，绕过普通分支的 15 分钟宽限和课程结束检查。接收时检查的已是新时间。
- **最小改动**　为普通课前提醒统一使用原定触发时间和课程结束时刻，在推迟、恢复、接收三个入口复核有效性。允许课后发送的自定义规则保持独立。过期项只清理状态，不响铃。

### N04 · P1　Android 同一 DDL 的多个错过时段可同时补发

- **路径**　`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:418-429`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:458-481`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderManager.kt:493-511`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderLedger.kt:92-104`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderLedger.kt:127-165`。
- **触发与影响**　作业设提前 60 和 30 分钟，系统禁用期间两档都进入待投递，距截止 20 分钟时恢复权限并执行原生恢复。两条按不同 alarmId 单独进入下一秒，跳过普通分支按 deadlineId 取最近一次的逻辑。两档回执也不同，可能重复通知。
- **最小改动**　将待重试与普通错过记录放进同一候选集合，按作业 ID 与原截止时间去重，保留最新有效档，避开马上将响的正常档。已展示仅缺回执的任务单独补记。测试需检查系统实际提交次数。

### N05 · P1　Windows 新进程会重新提交过去几天的未确认通知

- **路径**　`windows/runner/strong_reminders.cpp:282-284`、`windows/runner/strong_reminders.cpp:341`、`windows/runner/strong_reminders.cpp:447-454`、`windows/runner/strong_reminders.cpp:462-463`、`windows/runner/strong_reminders.cpp:497`。
- **触发与影响**　DDL A 超时，用户清除最终通知。次日 B 启动新的 worker。历史会话可留 7 天，`finalReported` 是进程内集合，每次新进程从空集开始扫描，A 再次进入最终通知列表。相同系统通知标识可能表现为更新或重现。
- **最小改动**　按会话 ID 持久化终态通知提交结果，只在首次转入终态或明确失败后的有界重试提交。两个独立进程共用同一状态文件时，A 的成功提交总数应为一次。

### N06 · P1　Windows 窗口激活在消息线程同步等待跨进程锁

- **路径**　`windows/runner/flutter_window.cpp:63-69`、`windows/runner/strong_reminders.cpp:41`、`windows/runner/strong_reminders.cpp:384-396`、`windows/runner/strong_reminders.cpp:439-440`、`windows/runner/strong_reminders.cpp:453-465`。
- **触发与影响**　worker 持锁调任务计划服务，若系统服务响应慢，用户此时切回窗口，WM_ACTIVATE 内同步注册窗口并打开提醒。单次锁等待上限为 10 秒，失败又可能被空 catch 吞掉。界面、输入和开窗确认一起被延迟。
- **最小改动**　激活事件只投递一次可合并的后台操作，执行前复核 HWND、进程及前台状态。锁内只读写状态，系统任务注册放在锁外并按代次核对。记录等待超时分类。用持锁屏障断言激活消息立即返回。

### N07 · P1　Windows 通知 isolate 存活但不回包时，后续请求都在等待

- **路径**　`lib/services/windows_notification_worker.dart:29-71`、`lib/services/windows_notification_worker.dart:75-95`、`lib/services/windows_notification_worker.dart:263-295`、`lib/services/reminder_scheduler.dart:75-88`、`lib/services/reminder_scheduler.dart:294-302`、`lib/services/notification_permission_service.dart:24-28`。
- **触发与影响**　让测试后端的 initialize 或一次 schedule 返回永不完成的 Future。isolate 没有退出也没抛异常，ready 或 pending 无截止时间，worker 串行消费被阻断。Windows 权限查询的 5 秒限制位于插件初始化之后，不能覆盖此等待。
- **最小改动**　分别给启动握手和命令设截止时间。超时标记旧代失效，终止其 isolate，关闭端口并完成全部等待者，允许下一次重建。已可能执行的调度先查询实际计划再重试，避免重复投递。

### N08 · P1　Windows 深目录安装可能注册截断的维护命令

- **路径**　`lib/main.dart:165-167`、`lib/services/windows_reminder_maintenance.dart:25-39`、`windows/runner/reminder_maintenance.cpp:20-29`、`windows/runner/reminder_maintenance.cpp:68-86`、`windows/runner/strong_reminders.cpp:342`。
- **触发与影响**　可执行文件位于足以填满 MAX_PATH 缓冲的目录且系统允许启动。注册逻辑只检查返回值是否为零，截断的命令仍会写入通知激活注册项和计划任务。正常手动启动并不代表登录或定时维护能正确唤起。
- **最小改动**　共享已有的长路径获取逻辑，返回长度达到缓冲容量时扩容重读或明确失败。在拿到完整可执行路径前不写注册表。用带空格、中文且跨越缓冲边界的路径核对实际参数。

### N09 · P2　Android 试听结束后按钮和 MediaPlayer 没有同步复位

- **路径**　`android/app/src/main/kotlin/com/must/orbit/orbit/MainActivity.kt:157-169`、`android/app/src/main/kotlin/com/must/orbit/orbit/MainActivity.kt:252`、`android/app/src/main/kotlin/com/must/orbit/orbit/MainActivity.kt:457-461`、`lib/features/settings/strong_reminder_page.dart:170-181`、`lib/features/settings/strong_reminder_page.dart:224-244`。
- **触发与影响**　试听短音频并停留到自然结束。Android 缺少完成和异步错误监听，原生实例仍被持有，Flutter 的自动复位计时器只在 Windows 设置。第一次再按会执行停止。退页通常能停止，Activity 销毁本身缺少兜底。
- **最小改动**　使用异步准备和实例代次保护，在完成、错误、停止、销毁四条路径幂等释放。通知 Flutter 只重置当前试听状态，迟到回调不得停止新音频。

### N10 · P2　Windows worker 创建后诊断失败会泄漏两个句柄

- **路径**　`windows/runner/strong_reminders.cpp:377`、`windows/runner/strong_reminders.cpp:40-41`、`windows/runner/reminder_maintenance.cpp:147-153`。
- **触发与影响**　CreateProcessW 成功后，记录 worker PID 所需的锁超时或状态写入抛错。进程与主线程句柄在该段之后才 CloseHandle，宿主捕获异常继续运行，重复失败会积累句柄。
- **最小改动**　创建成功立即交给 RAII 句柄，或复制 PID 后先关闭两者再写诊断。连续注入诊断写入失败并等待任务结束，宿主句柄数应回到基线。

### 平台对照与资源所有权

| 核查项 | Android | Windows |
|---|---|---|
| 权限与恢复 | `lib/services/notification_permission_service.dart:13-23`、`android/app/src/main/AndroidManifest.xml:6-17` 区分通知授权、精确闹钟与后台能力。`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderKeepAliveService.kt:19-39`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderKeepAliveService.kt:134-159` 的增强守护依赖设置、权限与未来记录。 | `lib/services/notification_permission_service.dart:24-46` 先初始化插件再查授权，可打开系统通知设置。`windows/runner/reminder_maintenance.cpp:68-86` 依赖登录、定时任务和有效路径。两端都应区分授权通过、计划存在、实际送达。 |
| 操作与键盘 | `lib/core/widgets/adaptive_bottom_sheet.dart:85-106` 窄屏使用可拖动弹层，键盘内边距在外层处理。`lib/features/settings/settings_category_viewport.dart:25-45` 切换分类会取消旧指针。 | `lib/core/desktop/desktop_right_click_back.dart:55-114` 识别鼠标及菜单保留区域。`lib/features/grid/grid_session_chip.dart:114` 支持次键菜单，`lib/features/grid/grid_week_view.dart:621-654` 处理方向、回车及退出，`lib/features/reminder/strong_confirmation_page.dart:419-423` 覆盖数字与小键盘。应同时测右键菜单、输入框和返回只触发一种行为。 |
| 存储位置 | `android/app/src/main/kotlin/com/must/orbit/orbit/MainActivity.kt:72-86` 用规范化路径约束包来源，并调系统创建文档。`android/app/src/main/kotlin/com/must/orbit/orbit/MainActivity.kt:502-523` 通过内容提供方写入并复核摘要。 | `lib/services/backup_file_export.dart:22-39` 选择桌面路径，拒绝写入应用支持目录，仍需解决 D07。同一文件名在两个平台的覆盖保证不同。 |
| 字体渲染 | `lib/models/typography_settings.dart:40-54` 支持显式回退和不可用字体替代。Android 设备实际字族和系统回退应在目标设备核验。 | `lib/core/theme/app_theme.dart:167-171` 提供微软雅黑与 Segoe UI 路径。字体选择及测量不可假定两平台字宽、行高一致，见 U02、U03。 |

| 资源 | 创建、归属、退出路径与剩余风险 |
|---|---|
| Timer | `lib/app.dart:204-214`、`lib/app.dart:234-237` 启动计时器随宿主取消。`lib/features/session/course_history_list.dart:37-59` 管理分钟刷新。`lib/services/schedule_import_service.dart:43-90` 解析收到结果、取消、超时和启动失败均走端口关闭与 isolate 清理。 |
| StreamSubscription | `lib/app.dart:257-282`、`lib/app.dart:314-317` 撤销连接监听。`lib/providers/account_sync_providers.dart:257-260`、`lib/providers/widget_providers.dart:72-91` 取消数据库订阅和防抖。取消调用不等同于所有在途回调结束，页面退出仍要保护状态写入。 |
| AnimationController | `lib/core/background/background_host.dart:119`、`lib/core/background/background_host.dart:152-154` 释放背景动画。`lib/core/motion/page_entrance.dart:212-218`、`lib/core/motion/page_entrance.dart:329-336` 延后回收旧层，用代次排除过期帧回调。`lib/core/motion/retained_page_switcher.dart:168-180` 处理换代与最终释放。 |
| TextEditingController 与 FocusNode | `lib/features/import/wemust_import_card.dart:898-912` 两个输入及焦点成对销毁。`lib/features/settings/webdav_connection_form.dart:62-67` 清理连接表单。`lib/features/grid/grid_week_view.dart:110`、`lib/features/grid/grid_week_view.dart:139-146` 释放焦点与三个滚动器。U01 是关闭路径问题。 |
| VideoPlayerController 与实际播放对象 | 自有 lib 内未见 VideoPlayerController 构造。`lib/core/background/background_media.dart:92-105`、`lib/core/background/background_media.dart:202-218` 使用 media_kit 的 Player、VideoController，取消错误流并串行释放 Player。`lib/services/background_asset_service.dart:123-128`、`lib/services/background_asset_service.dart:145-147` 释放帧、编解码器和临时播放器。I03 关注峰值。 |
| HttpClient | `lib/providers/wemust_sync_providers.dart:28-47` 为两个校方客户端注册销毁回调。`lib/services/must_cas_client.dart:107-132` 关闭自建传输。`lib/services/webdav_client.dart:75-81` 请求结束强制关闭，`lib/services/app_update_service.dart:12-33`、`lib/services/app_update_service.dart:377-378` 可取消并释放。仍需 I05、I06 的读取预算。 |
| WakeLock 与 MediaPlayer | `android/app/src/main/kotlin/com/must/orbit/orbit/OrbitReminderReceivers.kt:128-146` 对接收任务设短时唤醒并在 finally 收尾。`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitStrongReminderService.kt:290-295`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitStrongReminderService.kt:352-366`、`android/app/src/main/kotlin/com/must/orbit/orbit/OrbitStrongReminderService.kt:458-472` 管理正式提醒播放、焦点与唤醒。试听走不同入口，见 N09。 |
| Win32 HANDLE 与工作线程 | `windows/runner/strong_reminders.cpp:41` 通过锁对象析构关闭互斥量。`windows/runner/strong_reminders.cpp:443-444`、`windows/runner/strong_reminders.cpp:501-502` 覆盖工作进程互斥量获取失败和正常退出。另有 N01 线程与 N10 创建进程后异常路径。 |

## 5　UI、动效、主题与工程维护

### U01 · P1　窄屏下拉关闭课程编辑时可跳过放弃草稿确认

- **路径**　`lib/features/session/session_edit_sheet.dart:28-39`、`lib/features/session/session_edit_sheet.dart:119-142`、`lib/features/session/session_edit_sheet.dart:569-585`、`lib/features/session/session_edit_sheet.dart:627-642`、`lib/core/widgets/adaptive_bottom_sheet.dart:160-166`、`lib/core/widgets/adaptive_bottom_sheet.dart:215-222`。另核对本机 Flutter SDK 中 `packages/flutter/lib/src/material/bottom_sheet.dart:769-771`、`packages/flutter/lib/src/widgets/navigator.dart:5569-5578`、`packages/flutter/lib/src/widgets/navigator.dart:5605-5623`。
- **触发与影响**　窄屏编辑课程名称或教室，将表单滚到顶部，再快速下拉或拉过一半。手势转交直接调用 sheet.onClosing，SDK 路由执行 Navigator.pop，绕过 maybePop 查询 popDisposition 的流程。普通返回也依赖 build 时计算的 dirty，两个文本框没有随输入更新这个值。风险限于未提交草稿。
- **最小改动**　给编辑表单增加内容变化监听。编辑态关闭直接拖拽和滚动转交，或统一交给可拒绝的退出回调，拒绝后将动画复位。输入后分别通过返回、遮罩、拖拽退出，确认取消时草稿和焦点都保留。

### U02 · P1　大字长课名累积误差使提醒选课跳错日期

- **路径**　`lib/features/settings/reminder_course_picker.dart:123-164`、`lib/features/settings/reminder_course_picker.dart:179`、`lib/features/settings/reminder_course_picker.dart:233-248`、`lib/features/session/course_history_list.dart:73-93`。
- **触发与影响**　320 dp 下把文字放大至 1.8 倍，前几天排满长课程名与长教室，再选择靠后的日期。位移按每行 112 乘文字倍率及固定 56 的历史头累加，布局却只限定最小高度，实际换行会增加高度。偏差超过一屏后视口仍显示前几天，用户可能勾错课。
- **最小改动**　先定位目标索引，再基于实际布局用 ensureVisible 校正，历史标题单独测量。宽度、字体或缩放变化后清空旧尺寸。断言目标行与视口相交，不能只检查日期选中状态。

### U03 · P1　应用和启动字体同时缺失时，单独切回系统字体仍会失败

- **路径**　`lib/services/font_service.dart:142-184`、`lib/providers/typography_providers.dart:27-39`、`lib/features/settings/typography_settings_page.dart:488-525`。
- **触发与影响**　两个范围指向同一已丢失的导入字体，或各自的下载组件均不可用。启动时 recover 模式保留两个原 ID 并临时回退。单独在应用字体页选择系统字体，预览和保存又严格加载未修改的启动字体，因此失败。反向操作也一样。影响逐项恢复，重新安装或移除资源仍可能解决。
- **最小改动**　为 prepare 传入本次修改范围，只对新选的主字体严格校验，其他缺失项保留警告与回退。预览和保存共用此逻辑，增加一次恢复两项默认值的操作。

### U04 · P2　部分主题色的选中勾与色块对比度偏低

- **路径**　`lib/core/theme/app_theme.dart:35-44`、`lib/features/settings/settings_appearance_section.dart:359-376`。
- **触发与影响**　深浅主题下选择默认青色、橙色或绿色。亮度阈值 0.5 让三者都使用白勾。以代码中的不透明 sRGB 色计算，白勾对比度依次约 2.13、2.16、2.78 比 1。默认青色换为纯黑约 9.88 比 1。小尺寸勾选状态较难分辨，外圈仍提供次级提示。
- **最小改动**　计算实际前景合成后与色块的两种对比度，取较高者。遍历全部预设及自定义颜色，分别断言深浅主题选择结果。这里没有把计算值当成屏幕实测。

### U05 · P2　安装说明与构建版本不一致

- **路径**　`README.md:5`、`README.md:25-26`、`README.md:51`、`pubspec.yaml:4`、`.github/workflows/release.yml:28`。
- **触发与影响**　按 README 确认当前版本、包名或查发布说明时，看到 1.7.0、build 36。当前源码声明 1.7.1+55。用户和维护者可能据此核对错误的发布说明或安装包，尤其影响故障报告。
- **最小改动**　发布前从同一个版本字段生成说明链接和文件名示例，或将最新正式版本和开发版本分列。CI 在检查发布说明存在之外比对文档引用与发布标签。

**界面基线**　`lib/core/background/background_scope.dart:372-389` 默认委托 `lib/core/widgets/orbit_page_body.dart:6-24` 限制正文宽度 720、水平留白 16。`lib/core/widgets/adaptive_bottom_sheet.dart:39-49`、`lib/core/widgets/adaptive_bottom_sheet.dart:75-106` 宽屏对话框默认最大宽度 480，窄屏高度上限为 88%，并响应减少动效设置。二级页和临时弹层的宽度有不同用途。重点回归键盘、文字缩放与弹层手势交叉场景。

**Torus 兼容边界**　`pubspec.yaml:96-99` 内置品牌字体为 Nunito。`lib/services/font_service.dart:121-131` 在注册前归一化导入字体。`test/font_metrics_normalizer_test.dart:11-32` 断言指标、校验和与原件保留，样本不在场会跳过。`test/font_metrics_normalizer_test.dart:36-47` 的构造样本能覆盖表级变换。未读取、运行或改动用户指定字体，无法据此判断中文、数字、重音符号与混排的真实裁切。建议用可分发的合成度量样本在两平台覆盖系统回退、行高和基线，再用获准的真字体单独验收。

## 6　测试盲区地图 · 按损失与漏检概率排序的 10 条路径

这里的盲区指缺少特定交错、故障阶段或组合断言，不代表整个模块缺少测试。推荐使用可控时钟、请求屏障和真实临时 SQLite。原生部分需要可替换的 I/O 或系统服务，所有网络样本都可离线构造。

| 排名 | 风险路径 | 已有证据与漏检原因 | 最小回归设计 |
|---|---|---|---|
| 1 | 同日多节批量编辑及调课恢复 D01、D08、D09 | `test/course_operations_test.dart:115-175` 是跨日期样本，`test/course_operations_test.dart:180-191` 是单条对活跃课的恢复，`test/course_operations_test.dart:317` 走周期分支。 | 建同日两节不同备注，只改教室并重放。查活跃行、别名、出站操作、两个统计键。再测同批互撞和恢复被调走的旧 ID。 |
| 2 | 编辑器持有旧对象 D03、D04 | `test/account_sync_test.dart:321-343` 检查写入及合并队列，`test/deadline_test.dart:179-198` 测远端应用和完成，`test/deadline_strong_widgets_test.dart:172-218` 单测详情操作，缺少弹层停留期间的第二写者。 | 保持备注和 DDL 弹层挂载，分别应用改教室、延期和删除，最后保存。重开库并查待发载荷，只有用户改过的字段能改变，墓碑不复活。 |
| 3 | 冲突产生后的新编辑 D05 | `test/account_sync_test.dart:654-730` 用更新的冲突记录淘汰旧选择，`test/account_sync_test.dart:981-1017` 检查替换历史。两者未覆盖冲突表未动、出站表新增另一操作的情况。 | 先存冲突 A，再写 B，单条及批量都选择远端，断言 B 仍可核对、无错误清空，重复旧决策不产生新写入。 |
| 4 | 快照写入与本地恢复之间断线 D06、S04 | `test/account_sync_test.dart:1350-1370` 在恢复前准备待发项。`test/account_sync_lifecycle_test.dart:219-248` 在恢复标记已写后模拟拉取失败。`test/webdav_sync_backend_test.dart:245-266` 覆盖应答丢失与读回，缺少跨层重启。 | 分别停在主文件写入后、标记前、第一页后，插入匹配键编辑并重建容器。断言先核对远端，再恢复或产生冲突，旧页重放不吞新操作。 |
| 5 | 默认合并中的考试与规则状态 D02、D10、S09 | `test/v162_data_test.dart:132-144` 只走普通导入和单课保存。`test/custom_reminder_test.dart:302-315` 侧重导入规则。`test/statistics_test.dart:857-879` 是提交前回调抛错。 | 双向合并考试与同时间课程，加入已确认的本地独有规则。提交后让后处理报错，两次恢复均无跨类删除，已确认规则不再发，重试仅做后处理。 |
| 6 | 同名备份覆盖与导入资源上限 D07、I01–I03 | `test/background_package_test.dart:22-35`、`test/background_package_test.dart:88-101` 测往返、路径和哈希，`test/schedule_import_service_test.dart:61-88`、`integration_test/import_encoding_test.dart:10` 测解码，未覆盖目标旧文件和全程资源预算。 | 限流写入同名目标并中断，断言旧摘要可恢复。用微型额度覆盖单项合规但累计超额、像素超额及无长度流。失败前不触发正式解码或落库。 |
| 7 | Windows 进程和线程异常顺序 N01、N02、N05、N10 | `test/windows_reminder_fixes_test.dart:210-220` 的方法通道立即返回，`test/windows_native_reminder_smoke_test.dart:52-69` 检查排队、查询、取消。未经过慢校验与真正短写。 | 原生测试用屏障排列 A、stop、B、A 返回。再让文件短写、诊断失败，重启两次，断言无进程退出、回执不丢、最终通知只有一次、句柄无净增长。 |
| 8 | 权限恢复和假成功 N03、N04、N07、S07、S08 | `android/app/src/test/kotlin/com/must/orbit/orbit/OrbitReminderWindowTest.kt:137-151` 覆盖普通错过，`android/app/src/test/kotlin/com/must/orbit/orbit/OrbitReminderReceiverTest.kt:83-111` 是单条恢复。`test/windows_notification_worker_test.dart:266-273` 是明确抛错。`test/wemust_schedule_sync_test.dart:961-980` 注入的提醒替身直接抛错，绕开真实 catch。 | 关闭权限跨过下课和多档 DDL 后恢复，已下课零条、同一 DDL 一条。另用永不回包的插件与失败偏好接入真实 notifier，验证有界失败、状态回滚与无差异重试。 |
| 9 | 分类历史回填与配置缓存 S01–S03 | `test/selective_settings_sync_test.dart:445-496` 主要检查新分类本地上送，`test/import_configuration_test.dart:208-244` 是本地并发编辑。未把旧版本远端数据、预热缓存、退页放在一条路径。 | 远端先写版本 10，另一端跳至 20 后再启用分类。保存策略时 pop，重启并只改一项本地模板，断言原配置完整、合并只执行一次。 |
| 10 | 校方换号、窗口迁移与慢响应 S05、S06、I05 | `test/wemust_schedule_sync_test.dart:913-960` 关注连接等待与请求排队，`test/moodle_deadline_sync_test.dart:781-831` 以本地旧日期判断缺席完成，未模拟远端改期出窗。 | 两个虚构账号同学期各有不同课，第二次安全存储写失败。另模拟作业从窗口内移出再返回、连续小块不结束。核对原账号数据、未完成状态、请求取消及退出可完成。 |

**集成测试分布**　其余五个入口分别是 `integration_test/orbit_android_test.dart:24` 的 Android 权限与界面、`integration_test/background_transition_test.dart:62` 的原生背景切换、`integration_test/component_runtime_test.dart:16` 的组件运行、`integration_test/launch_motion_test.dart:42` 的启动动效、`integration_test/tab_switch_performance_test.dart:29` 的长列表切换。`.github/workflows/ci.yml:19-25`、`.github/workflows/ci.yml:48-62` 可见常规 Flutter 测试、Android 单测与 Windows 构建，未见显式执行上述六个集成入口。建议优先把第 1–5 条放进每次提交的离线测试，再为第 7、8 条增加原生故障注入任务。

**界面验收补充**　`test/adaptive_bottom_sheet_test.dart:166-204` 与 `test/adaptive_bottom_sheet_test.dart:287-340` 应组合成带草稿的拖拽测试。`test/reminder_course_picker_test.dart:25-88`、`test/reminder_course_picker_test.dart:102-139` 应把跳日与多行大字合并。`test/typography_service_test.dart:197-215` 已有缺失字体重启样本，再从真实选择器切回系统。`test/app_theme_test.dart:25-52` 的主题断言需要扩到预设勾选标记。

## 7　v1.8.0 路线图 · 按预期投入产出排序的 5 项

优先级依据课前、交作业、考试周和换设备时的操作频率、已有代码复用程度及外部依赖估算。没有使用用户行为遥测。投入为相对工程量，P0 修复与回归是独立的发布前工作。

| 排名 | 学生场景与建议 | 现有基础及最小切片 | 投入与验收 |
|---|---|---|---|
| 1 | **调课、延期与冲突清单**。课前刷新时直接看哪门换教室、哪份作业提前、是否撞考。 | `lib/services/wemust_schedule_sync_service.dart:73-88` 已匹配唯一移动，`lib/services/moodle_deadline_sync_service.dart:99-129` 已比较字段。提交前保留旧新时间和地点，按日期做区间相交检查，提交后只展示有变化的项目。 | 小。重复拉取不重复提醒，相邻时段不误报，跨午夜考试可被识别。 |
| 2 | **提醒可靠性检查与一键重试**。上课前能区分未授权、未入系统队列、已提交但尚无回执。 | 复用 `lib/providers/reminder_providers.dart:483-517` 的调度报告和 `lib/data/database/app_database_reminders.dart:357-389` 的回执复核。按平台展示最后可验证阶段，仅补齐缺口。 | 小至中。离线可查，不把“已排队”写成“已送达”，重复点击不产生第二条通知。 |
| 3 | **下一节课与最近 DDL 的同一份摘要**。手机桌面和 Windows 托盘快速查看下一地点与待交任务。 | `lib/services/android_widget_service.dart:11-31` 已有下一节和今日课程，`lib/providers/widget_providers.dart:136-150` 已监听课表、DDL 和外观。提取共享只读摘要，先扩 Android，再接桌面入口。 | 中。完成作业、午夜切日和换教室后两端一致，隐私模式只显示数量与时间。 |
| 4 | **MUST 考试候选确认**。考试周把可信校方记录转成独立考试，并预警冲突。 | `lib/services/wemust_timetable_client.dart:149-174`、`lib/services/wemust_lesson_mapper.dart:62-86` 当前按课次映射，`lib/services/wemust_schedule_sync_service.dart:31-36` 排除考试，`test/exam_sync_capability_test.dart:73-111` 已验证考试云同步。先验证授权数据源是否提供稳定考试 ID、时间与考场，再做候选预览。字段不全时保留手动确认。 | 中至大，取决于校方数据。改期复用同一考试身份，缺页不删除，不将所有 Moodle 测验自动当成正式考试。 |
| 5 | **课时进度与自愿出勤记录**。区分已排、已结束、本人确认出席或请假。 | `lib/data/database/app_database_statistics.dart:320-326`、`lib/data/database/app_database_statistics.dart:365` 依据稳定来源和结束时间计数，`lib/models/statistics.dart:21-28` 聚合课时。新增可选本地出勤标记，按稳定课次关联，先不采集位置。 | 中。调课不重复计数，未打卡保持未知，旧统计不推断本人出席，可撤销误触。 |

**建议发布顺序**　先让批量编辑和回滚具备“能证明不会静默丢掉另一份修改”的回归断言，再修提醒持久化与线程安全。随后落地前两项学生功能。考试同步先用获授权、脱敏的样本验证数据源，避免把校方接口可用性当作已知条件。
