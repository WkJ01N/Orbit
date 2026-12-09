import 'package:flutter/material.dart';
import 'package:orbit/l10n/app_localizations.dart';

const defaultCourseIconId = 'school';

/// The stored IDs are independent of Flutter's icon code points.
enum CourseIconPreset {
  school(defaultCourseIconId, Icons.school_outlined),
  calculate('calculate', Icons.calculate),
  functions('functions', Icons.functions),
  code('code', Icons.code),
  terminal('terminal', Icons.terminal),
  memory('memory', Icons.memory),
  science('science', Icons.science),
  biotech('biotech', Icons.biotech),
  architecture('architecture', Icons.architecture),
  rocketLaunch('rocket_launch', Icons.rocket_launch),
  analytics('analytics', Icons.analytics),
  laptopMac('laptop_mac', Icons.laptop_mac),
  build('build', Icons.build),
  menuBook('menu_book', Icons.menu_book),
  autoStories('auto_stories', Icons.auto_stories),
  translate('translate', Icons.translate),
  historyEdu('history_edu', Icons.history_edu),
  editNote('edit_note', Icons.edit_note),
  psychology('psychology', Icons.psychology),
  public('public', Icons.public),
  gavel('gavel', Icons.gavel),
  accountBalance('account_balance', Icons.account_balance),
  lightbulb('lightbulb', Icons.lightbulb),
  palette('palette', Icons.palette),
  musicNote('music_note', Icons.music_note),
  cameraAlt('camera_alt', Icons.camera_alt),
  videocam('videocam', Icons.videocam),
  mic('mic', Icons.mic),
  sportsBasketball('sports_basketball', Icons.sports_basketball),
  fitnessCenter('fitness_center', Icons.fitness_center),
  medicalServices('medical_services', Icons.medical_services),
  eco('eco', Icons.eco),
  groups('groups', Icons.groups),
  campaign('campaign', Icons.campaign),
  quiz('quiz', Icons.quiz),
  star('star', Icons.star);

  const CourseIconPreset(this.id, this.icon);

  final String id;
  final IconData icon;

  String label(AppLocalizations l10n) => switch (this) {
    school => l10n.courseIconSchool,
    calculate => l10n.courseIconCalculate,
    functions => l10n.courseIconFunctions,
    code => l10n.courseIconCode,
    terminal => l10n.courseIconTerminal,
    memory => l10n.courseIconMemory,
    science => l10n.courseIconScience,
    biotech => l10n.courseIconBiotech,
    architecture => l10n.courseIconArchitecture,
    rocketLaunch => l10n.courseIconRocketLaunch,
    analytics => l10n.courseIconAnalytics,
    laptopMac => l10n.courseIconLaptopMac,
    build => l10n.courseIconBuild,
    menuBook => l10n.courseIconMenuBook,
    autoStories => l10n.courseIconAutoStories,
    translate => l10n.courseIconTranslate,
    historyEdu => l10n.courseIconHistoryEdu,
    editNote => l10n.courseIconEditNote,
    psychology => l10n.courseIconPsychology,
    public => l10n.courseIconPublic,
    gavel => l10n.courseIconGavel,
    accountBalance => l10n.courseIconAccountBalance,
    lightbulb => l10n.courseIconLightbulb,
    palette => l10n.courseIconPalette,
    musicNote => l10n.courseIconMusicNote,
    cameraAlt => l10n.courseIconCameraAlt,
    videocam => l10n.courseIconVideocam,
    mic => l10n.courseIconMic,
    sportsBasketball => l10n.courseIconSportsBasketball,
    fitnessCenter => l10n.courseIconFitnessCenter,
    medicalServices => l10n.courseIconMedicalServices,
    eco => l10n.courseIconEco,
    groups => l10n.courseIconGroups,
    campaign => l10n.courseIconCampaign,
    quiz => l10n.courseIconQuiz,
    star => l10n.courseIconStar,
  };
}

const courseIconCatalog = CourseIconPreset.values;

final _catalogById = {
  for (final preset in courseIconCatalog) preset.id: preset,
};
final _stableIconId = RegExp(r'[a-z][a-z0-9]*(?:_[a-z0-9]+)*');

/// Retains well-formed IDs from a newer catalog during sync and backup.
bool isValidCourseIconId(String? id) =>
    id != null &&
    id.length <= 64 &&
    _stableIconId.matchAsPrefix(id)?.end == id.length;

bool isKnownCourseIconId(String? id) => _catalogById.containsKey(id);

CourseIconPreset courseIconPresetForId(String? id) =>
    _catalogById[id] ?? CourseIconPreset.school;

IconData courseIconDataForId(String? id) => courseIconPresetForId(id).icon;
