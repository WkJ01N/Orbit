import 'package:orbit/models/custom_reminder_rule.dart';

/// Platform-neutral payload used to schedule a local notification.
class ReminderAlarmSpec {
  const ReminderAlarmSpec({
    required this.alarmId,
    required this.notificationId,
    required this.title,
    required this.body,
    required this.payload,
    required this.fireAt,
    this.bigText,
    this.localeTag,
    this.courseName,
    this.courseStartAt,
    this.courseEndAt,
    this.ruleId,
    this.sessionId,
    this.deadlineId,
    this.leadMinutes,
    this.acknowledgementMode,
    this.sendIndex = 1,
    this.originalFireAt,
    this.catchUp = false,
    this.strong = const StrongReminderSettings(),
    this.acknowledgeLabel = 'Acknowledge',
    this.stopLabel = 'Stop',
  });

  /// Kept aligned with [notificationId] for stable persisted identifiers.
  final int alarmId;
  final int notificationId;
  final String title;
  final String body;
  final String payload;
  final DateTime fireAt;

  /// Optional expanded notification body for class-lead reminders.
  final String? bigText;
  final String? localeTag;
  final String? courseName;
  final DateTime? courseStartAt;
  final DateTime? courseEndAt;
  final String? ruleId;
  final String? sessionId;
  final String? deadlineId;
  final int? leadMinutes;
  final String? acknowledgementMode;
  final int sendIndex;
  final DateTime? originalFireAt;
  final bool catchUp;
  final StrongReminderSettings strong;
  final String acknowledgeLabel;
  final String stopLabel;

  /// Keep the occurrence identity, delivery receipts and tap target intact.
  ReminderAlarmSpec asOrdinary() => ReminderAlarmSpec(
    alarmId: alarmId,
    notificationId: notificationId,
    title: title,
    body: body,
    payload: payload,
    fireAt: fireAt,
    bigText: bigText,
    localeTag: localeTag,
    courseName: courseName,
    courseStartAt: courseStartAt,
    courseEndAt: courseEndAt,
    ruleId: ruleId,
    sessionId: sessionId,
    deadlineId: deadlineId,
    leadMinutes: leadMinutes,
    sendIndex: sendIndex,
    originalFireAt: originalFireAt,
    catchUp: catchUp,
    strong: strong.copyWith(enabled: false),
    acknowledgeLabel: acknowledgeLabel,
    stopLabel: stopLabel,
  );

  Map<String, dynamic> toJson() {
    return {
      'alarmId': alarmId,
      'notificationId': notificationId,
      'title': title,
      'body': body,
      'payload': payload,
      'fireAt': fireAt.toIso8601String(),
      if (bigText != null) 'bigText': bigText,
      if (localeTag != null) 'localeTag': localeTag,
      if (courseName != null) 'courseName': courseName,
      if (courseStartAt != null)
        'courseStartAt': courseStartAt!.toIso8601String(),
      if (courseEndAt != null) 'courseEndAt': courseEndAt!.toIso8601String(),
      'ruleId': ruleId,
      'sessionId': sessionId,
      'deadlineId': deadlineId,
      'leadMinutes': leadMinutes,
      'acknowledgementMode': acknowledgementMode,
      'sendIndex': sendIndex,
      'originalFireAt': originalFireAt?.toIso8601String(),
      'catchUp': catchUp,
      'strong': strong.toJson(),
      'acknowledgeLabel': acknowledgeLabel,
      'stopLabel': stopLabel,
    };
  }

  factory ReminderAlarmSpec.fromJson(Map<String, dynamic> json) {
    return ReminderAlarmSpec(
      alarmId: json['alarmId'] as int,
      notificationId: json['notificationId'] as int,
      title: json['title'] as String,
      body: json['body'] as String,
      payload: json['payload'] as String,
      fireAt: DateTime.parse(json['fireAt'] as String),
      bigText: json['bigText'] as String?,
      localeTag: json['localeTag'] as String?,
      courseName: json['courseName'] as String?,
      courseStartAt: DateTime.tryParse(json['courseStartAt'] as String? ?? ''),
      courseEndAt: DateTime.tryParse(json['courseEndAt'] as String? ?? ''),
      ruleId: json['ruleId'] as String?,
      sessionId: json['sessionId'] as String?,
      deadlineId: json['deadlineId'] as String?,
      leadMinutes: json['leadMinutes'] as int?,
      acknowledgementMode: json['acknowledgementMode'] as String?,
      sendIndex: json['sendIndex'] as int? ?? 1,
      originalFireAt: DateTime.tryParse(
        json['originalFireAt'] as String? ?? '',
      ),
      catchUp: json['catchUp'] == true,
      strong: StrongReminderSettings.fromJson(
        json['strong'] as Map<String, dynamic>? ?? {},
      ),
      acknowledgeLabel: json['acknowledgeLabel'] as String? ?? 'Acknowledge',
      stopLabel: json['stopLabel'] as String? ?? 'Stop',
    );
  }
}
