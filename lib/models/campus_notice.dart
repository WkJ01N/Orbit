import 'package:html/dom.dart' show Text;
import 'package:html/parser.dart' as html;
import 'package:lpinyin/lpinyin.dart';

enum NoticeChannel {
  important('notice'),
  notices('notice'),
  defenses('defense.notice'),
  news('news'),
  activities('activity.article'),
  offCampus('off.campus.article');

  const NoticeChannel(this._suffix);
  final String _suffix;
  String get category => 'info.dict.category.$_suffix';
}

// Fold only the search index. Keep the publisher's spelling in the UI.
String noticeSearchKey(String value) =>
    ChineseHelper.convertToSimplifiedChinese(value.toLowerCase().trim());

String _string(Object? value) =>
    value is String || value is num ? value.toString().trim() : '';

String _plainText(String source) {
  if (source.isEmpty) return '';
  final fragment = html.parseFragment(source);
  for (final tag in fragment.querySelectorAll(
    'script, style, iframe, template',
  )) {
    tag.remove();
  }
  for (final tag in fragment.querySelectorAll(
    'br, p, div, li, tr, h1, h2, h3',
  )) {
    tag.append(Text('\n'));
  }
  return (fragment.text ?? '')
      .replaceAll(RegExp(r'[ \t]+\n'), '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

class CampusNotice {
  CampusNotice({
    required this.id,
    required this.channel,
    required this.title,
    this.department = '',
    this.date = '',
    this.time = '',
    this.content = '',
    this.expires = '',
    this.attachments = const [],
    this.read = false,
  });

  final String id, title, department, date, time, content, expires;
  final NoticeChannel channel;
  final List<String> attachments;
  final bool read;

  late final String departmentKey = noticeSearchKey(department);
  late final String textKey = noticeSearchKey('$title\n$content');

  bool matches(String key) =>
      key.isEmpty || departmentKey.contains(key) || textKey.contains(key);

  Uri original({required bool english}) =>
      Uri.https('infoportal-web.must.edu.mo', '/detail', {
        'id': id,
        'category': channel.category,
        'locale': english ? 'en_US' : 'zh_MO',
      });

  static CampusNotice? parse(
    NoticeChannel channel,
    Map data, {
    bool cached = false,
  }) {
    final id = _string(data['id']);
    final title = _string(data['title']);
    if (id.isEmpty || title.isEmpty) return null;
    final files = data['attachments'];
    final body = _string(data['content']);
    return CampusNotice(
      id: id,
      channel: channel,
      title: title,
      department: _string(data['sourceGroupName']),
      date: _string(data['postDate']),
      time: _string(data['postTime']),
      expires: data['showInvalidDateInd'] == 'Y'
          ? _string(data['invalidDate'])
          : '',
      content: cached ? body : _plainText(body),
      read: data['readInd'] == 'Y' || data['readInd'] == true,
      attachments: files is List
          ? [
              for (final file in files.whereType<Map>())
                if (_string(file['fileName']).isNotEmpty)
                  _string(file['fileName']),
            ]
          : const [],
    );
  }

  // No cookies, HTML, file URLs or signed links in the offline snapshot.
  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'sourceGroupName': department,
    'postDate': date,
    'postTime': time,
    'readInd': read,
    'content': content.length > 4096
        ? '${content.substring(0, 4096)}…'
        : content,
    if (expires.isNotEmpty) ...{
      'invalidDate': expires,
      'showInvalidDateInd': 'Y',
    },
    'attachments': [
      for (final name in attachments) {'fileName': name},
    ],
  };
}

class NoticePreferences {
  const NoticePreferences({
    this.asked = false,
    this.enabled = false,
    this.departments = '',
    this.keywords = '',
    this.channels = NoticeChannel.values,
  });

  final bool asked, enabled;
  final String departments, keywords;
  final List<NoticeChannel> channels;

  static Iterable<String> _terms(String input) => input
      .split(RegExp(r'[,，、;；\n]'))
      .map(noticeSearchKey)
      .where((s) => s.isNotEmpty);

  bool accepts(CampusNotice item) {
    if (!enabled || !channels.contains(item.channel)) return false;
    final sources = _terms(departments);
    final words = _terms(keywords);
    return (sources.isEmpty || sources.any(item.departmentKey.contains)) &&
        (words.isEmpty || words.any(item.textKey.contains));
  }

  NoticePreferences copyWith({
    bool? enabled,
    String? departments,
    String? keywords,
    List<NoticeChannel>? channels,
  }) => NoticePreferences(
    asked: asked || enabled != null,
    enabled: enabled ?? this.enabled,
    departments: departments ?? this.departments,
    keywords: keywords ?? this.keywords,
    channels: channels ?? this.channels,
  );

  factory NoticePreferences.fromJson(Map<String, dynamic> data) {
    final selected = data['channels'];
    return NoticePreferences(
      asked: data['asked'] == true,
      enabled: data['enabled'] == true && data['asked'] == true,
      departments: _string(data['departments']),
      keywords: _string(data['keywords']),
      channels: selected is List
          ? NoticeChannel.values
                .where((c) => selected.contains(c.name))
                .toList()
          : NoticeChannel.values,
    );
  }

  Map<String, dynamic> toJson() => {
    'asked': asked,
    'enabled': enabled,
    'departments': departments,
    'keywords': keywords,
    'channels': channels.map((c) => c.name).toList(),
  };
}
