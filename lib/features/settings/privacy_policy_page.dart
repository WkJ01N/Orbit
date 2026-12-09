import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';

class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final text = _PrivacyText.of(context);
    final style = Theme.of(context).textTheme;
    return BackgroundScaffold(
      appBar: AppBar(title: PageModule(child: Text(text.title))),
      body: ListView(
        padding: const EdgeInsets.only(top: 16, bottom: 32),
        children: [
          PageModule(child: Text(text.intro, style: style.bodyLarge)),
          const SizedBox(height: 20),
          for (final section in text.sections) ...[
            PageModule(child: Text(section.title, style: style.titleMedium)),
            const SizedBox(height: 6),
            PageModule(child: Text(section.body, style: style.bodyMedium)),
            const SizedBox(height: 18),
          ],
        ],
      ),
    );
  }
}

class _PrivacySection {
  const _PrivacySection(this.title, this.body);

  final String title;
  final String body;
}

class _PrivacyText {
  const _PrivacyText(this.zh, this.hant);

  final bool zh;
  final bool hant;

  factory _PrivacyText.of(BuildContext context) {
    final locale = Localizations.localeOf(context);
    final script = locale.scriptCode?.toLowerCase();
    return _PrivacyText(
      locale.languageCode == 'zh',
      script == 'hant' || locale.countryCode == 'TW',
    );
  }

  String pick(String en, String hans, String traditional) =>
      zh ? (hant ? traditional : hans) : en;

  String get title => pick('Privacy', '隐私政策', '隱私政策');

  String get intro => pick(
    'Orbit stores your timetable on this device. When you connect a WebDAV '
        'server, Orbit syncs the categories you choose to that server.',
    'Orbit 将课表保存在本机。连接 WebDAV 后，Orbit 会将你选中的同步分类同步到所配置的服务器。',
    'Orbit 將課表保存在本機。連接 WebDAV 後，Orbit 會將你選取的同步分類同步到所設定的伺服器。',
  );

  List<_PrivacySection> get sections => [
    _PrivacySection(
      pick('What is synced', '同步哪些数据', '同步哪些資料'),
      pick(
        'You can choose to sync classes and exams, deadlines, import templates, '
            'semester plans, period times, portable settings and statistics.',
        '你可以选择同步课程和考试、DDL、导入模板、学期方案、节次时间、便携设置和统计。',
        '你可以選擇同步課程和考試、DDL、匯入範本、學期方案、節次時間、可攜式設定和統計。',
      ),
    ),
    _PrivacySection(
      pick('Where it is stored', '数据存在哪', '資料存在哪'),
      pick(
        'Timetable data and deadlines are stored in the local SQLite database. '
            'Sync files and their snapshots are stored in the WebDAV folder '
            'you configure. Connections use HTTPS unless you explicitly allow HTTP.',
        '课表和 DDL 存在本机 SQLite 数据库中。同步文件和快照保存在你配置的 WebDAV 目录中。连接默认使用 HTTPS，只有在你明确允许时才使用 HTTP。',
        '課表和 DDL 存在本機 SQLite 資料庫中。同步檔案和快照保存在你設定的 WebDAV 資料夾中。連線預設使用 HTTPS，只有在你明確允許時才使用 HTTP。',
      ),
    ),
    _PrivacySection(
      pick('Credentials', '凭据', '憑證'),
      pick(
        'Orbit saves WebDAV and WeMUST/Moodle credentials in your device’s '
            'secure storage. They are used only to authenticate with the '
            'corresponding services and are excluded from sync files and snapshots.',
        'Orbit 将 WebDAV 和 WeMUST/Moodle 凭据保存在本机安全存储中，仅用于向各自的服务验证身份。同步文件和快照不包含这些凭据。',
        'Orbit 將 WebDAV 和 WeMUST/Moodle 憑證保存在本機安全儲存空間中，僅用於向各自的服務驗證身分。同步檔案和快照不包含這些憑證。',
      ),
    ),
    _PrivacySection(
      pick('Keeping and deleting', '保存与删除', '保存與刪除'),
      pick(
        'Disconnecting stops sync and removes the saved WebDAV credentials from '
            'this device. Your local data and remote files are kept. You can '
            'remove remote files through your WebDAV server.',
        '断开连接后，Orbit 会停止同步并清除本机保存的 WebDAV 凭据。本机数据和远程文件会保留，你可以在 WebDAV 服务器上删除远程文件。',
        '中斷連線後，Orbit 會停止同步並清除本機保存的 WebDAV 憑證。本機資料和遠端檔案會保留，你可以在 WebDAV 伺服器上刪除遠端檔案。',
      ),
    ),
    _PrivacySection(
      pick('Your controls', '你的选择', '你的選擇'),
      pick(
        'In settings, you can change the synced categories and choose when '
            'automatic sync runs.',
        '你可以在设置中选择同步分类和自动同步的触发时机。',
        '你可以在設定中選擇同步分類和自動同步的觸發時機。',
      ),
    ),
  ];
}
