import 'package:flutter/material.dart';
import 'package:orbit/core/background/background_scope.dart';
import 'package:orbit/core/motion/page_module.dart';
import 'package:orbit/core/widgets/adaptive_action_pair.dart';
import 'package:orbit/core/widgets/settings_group.dart';
import 'package:orbit/features/settings/webdav_jianguoyun_guide.dart';
import 'package:orbit/l10n/app_localizations.dart';
import 'package:orbit/models/webdav_sync.dart';
import 'package:orbit/services/account_sync_service.dart';
import 'package:orbit/services/webdav_client.dart';

class WebDavConnectionForm extends StatefulWidget {
  const WebDavConnectionForm({
    super.key,
    this.initialCredentials,
    this.editing = false,
    required this.onTest,
    required this.onConnect,
  });

  final WebDavCredentials? initialCredentials;
  final bool editing;
  final Future<void> Function(WebDavCredentials) onTest;
  final Future<void> Function(WebDavCredentials) onConnect;

  @override
  State<WebDavConnectionForm> createState() => _WebDavConnectionFormState();
}

enum _ConnectionAction { test, connect }

class _WebDavConnectionFormState extends State<WebDavConnectionForm> {
  late final TextEditingController _server;
  late final TextEditingController _remotePath;
  late final TextEditingController _username;
  final _password = TextEditingController();
  late WebDavPreset _preset;
  late bool _allowHttp;
  bool _showPassword = false;
  _ConnectionAction? _action;
  Object? _error;
  bool _tested = false;

  bool get _busy => _action != null;
  bool get _usesHttp =>
      _server.text.trimLeft().toLowerCase().startsWith('http://');

  @override
  void initState() {
    super.initState();
    final config = widget.initialCredentials?.config;
    _preset = config?.preset ?? WebDavPreset.custom;
    _server = TextEditingController(text: config?.serverUrl);
    _remotePath = TextEditingController(
      text: config?.remotePath ?? _preset.defaultRemotePath,
    );
    _username = TextEditingController(text: config?.username);
    _allowHttp = config?.allowInsecureHttp ?? false;
  }

  @override
  void dispose() {
    _server.dispose();
    _remotePath.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _clearResult() {
    _error = null;
    _tested = false;
  }

  void _selectPreset(WebDavPreset preset) {
    if (_preset == preset) return;
    setState(() {
      _preset = preset;
      _server.text = preset == WebDavPreset.jianguoyun
          ? preset.defaultServerUrl!
          : '';
      _remotePath.text = preset.defaultRemotePath;
      _password.clear();
      _showPassword = false;
      _allowHttp = false;
      _clearResult();
    });
  }

  Future<void> _showJianguoyunGuide() {
    FocusScope.of(context).unfocus();
    return showWebDavJianguoyunGuide(context);
  }

  String? _savedPassword(WebDavConfig config) {
    final previous = widget.initialCredentials;
    if (previous == null ||
        config.username != previous.config.username.trim()) {
      return null;
    }
    try {
      if (config.normalizedServerUrl == previous.config.normalizedServerUrl) {
        return previous.password;
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  WebDavConfig get _config => WebDavConfig(
    serverUrl: _server.text.trim(),
    remotePath: _remotePath.text.trim(),
    username: _username.text.trim(),
    preset: _preset,
    allowInsecureHttp: _usesHttp && _allowHttp,
  );

  Future<void> _submit(_ConnectionAction action) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    if (_usesHttp && !_allowHttp) {
      setState(() {
        _tested = false;
        _error = 'httpRequired';
      });
      return;
    }
    setState(() {
      _action = action;
      _showPassword = false;
      _clearResult();
    });
    try {
      final config = _config;
      config.validate();
      final typedPassword = _password.text;
      final credentials = WebDavCredentials(
        config: config,
        password: typedPassword.isEmpty
            ? _savedPassword(config) ?? ''
            : typedPassword,
      );
      if (action == _ConnectionAction.test) {
        await widget.onTest(credentials);
        if (mounted) setState(() => _tested = true);
      } else {
        await widget.onConnect(credentials);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final error = _error;
    return SettingsGroup(
      horizontalMargin: 0,
      title: widget.editing ? l10n.webdavEdit : l10n.webdavConnection,
      children: [
        PageModule(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final preset in WebDavPreset.values) ...[
                      ChoiceChip(
                        key: ValueKey('webdav-preset-${preset.name}'),
                        label: Text(_presetName(l10n, preset)),
                        selected: _preset == preset,
                        onSelected: _busy ? null : (_) => _selectPreset(preset),
                      ),
                      if (preset == WebDavPreset.jianguoyun)
                        IconButton(
                          key: const Key('webdav-jianguoyun-guide-shortcut'),
                          tooltip: l10n.webdavJianguoyunGuideAction,
                          onPressed: _showJianguoyunGuide,
                          icon: const Icon(Icons.help_outline_rounded),
                        ),
                    ],
                  ],
                ),
                TextField(
                  key: const Key('webdav-server-url'),
                  controller: _server,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  enableSuggestions: false,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: l10n.webdavServerUrl,
                    hintText:
                        _preset.defaultServerUrl ??
                        'https://cloud.example/dav/',
                    hintMaxLines: 2,
                  ),
                  onChanged: (_) => setState(() {
                    _allowHttp = false;
                    _clearResult();
                  }),
                ),
                TextField(
                  key: const Key('webdav-remote-path'),
                  controller: _remotePath,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  enableSuggestions: false,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: l10n.webdavRemotePath,
                    hintText: _preset.defaultRemotePath,
                  ),
                  onChanged: (_) => setState(_clearResult),
                ),
                TextField(
                  key: const Key('webdav-username'),
                  controller: _username,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: null,
                  enableIMEPersonalizedLearning: false,
                  enabled: !_busy,
                  decoration: InputDecoration(labelText: l10n.webdavUsername),
                  onChanged: (_) => setState(_clearResult),
                ),
                TextField(
                  key: const Key('webdav-password'),
                  controller: _password,
                  keyboardType: TextInputType.visiblePassword,
                  textInputAction: TextInputAction.done,
                  obscureText: !_showPassword,
                  autocorrect: false,
                  enableSuggestions: false,
                  autofillHints: null,
                  enableIMEPersonalizedLearning: false,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: l10n.webdavPassword,
                    helperText: _savedPassword(_config)?.isNotEmpty == true
                        ? l10n.webdavKeepSavedPassword
                        : null,
                    helperMaxLines: 3,
                    suffixIcon: IconButton(
                      tooltip: _showPassword
                          ? l10n.webdavHidePassword
                          : l10n.webdavShowPassword,
                      icon: Icon(
                        _showPassword
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: _busy
                          ? null
                          : () =>
                                setState(() => _showPassword = !_showPassword),
                    ),
                  ),
                  onChanged: (_) => setState(_clearResult),
                ),
                if (_preset == WebDavPreset.jianguoyun) ...[
                  _FormBanner(message: l10n.webdavJianguoyunHint),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const Key('webdav-jianguoyun-guide'),
                      onPressed: _showJianguoyunGuide,
                      child: Text(l10n.webdavJianguoyunGuideAction),
                    ),
                  ),
                ],
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AnimatedSize(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_usesHttp)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: SwitchListTile(
                                key: const Key('webdav-allow-http'),
                                contentPadding: EdgeInsets.zero,
                                title: Text(l10n.webdavAllowHttp),
                                subtitle: Text(l10n.webdavHttpHint),
                                value: _allowHttp,
                                onChanged: _busy
                                    ? null
                                    : (value) => setState(() {
                                        _allowHttp = value;
                                        _clearResult();
                                      }),
                              ),
                            ),
                          if (error != null || _tested)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _FormBanner(
                                message: error == null
                                    ? l10n.webdavConnectionSucceeded
                                    : webDavErrorMessage(l10n, error),
                                outcome: error == null,
                              ),
                            ),
                        ],
                      ),
                    ),
                    AdaptiveActionPair(
                      first: OutlinedButton(
                        key: const Key('webdav-test'),
                        onPressed: _busy
                            ? null
                            : () => _submit(_ConnectionAction.test),
                        child: _actionLabel(
                          l10n.webdavTestConnection,
                          _ConnectionAction.test,
                        ),
                      ),
                      second: FilledButton(
                        key: const Key('webdav-connect'),
                        onPressed: _busy
                            ? null
                            : () => _submit(_ConnectionAction.connect),
                        child: _actionLabel(
                          widget.editing
                              ? l10n.webdavSaveConfiguration
                              : l10n.webdavConnect,
                          _ConnectionAction.connect,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionLabel(String label, _ConnectionAction action) => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 8,
    runSpacing: 4,
    children: [
      if (_action == action)
        const SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      Text(label, textAlign: TextAlign.center),
    ],
  );
}

class _FormBanner extends StatelessWidget {
  const _FormBanner({required this.message, this.outcome});

  final String message;
  final bool? outcome;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (icon, surface, foreground) = switch (outcome) {
      true => (
        Icons.check_circle_outline,
        Color.alphaBlend(
          Colors.green.withValues(alpha: .14),
          colors.surfaceContainer,
        ),
        theme.brightness == Brightness.light
            ? const Color(0xff205b37)
            : const Color(0xffa5dcb4),
      ),
      false => (
        Icons.error_outline,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      null => (
        Icons.info_outline,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
    };
    return Semantics(
      liveRegion: outcome != null,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: BackgroundPageScope.surface(context, surface),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Icon(icon, size: 18, color: foreground),
              Expanded(
                child: Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _presetName(AppLocalizations l10n, WebDavPreset preset) =>
    switch (preset) {
      WebDavPreset.jianguoyun => l10n.webdavPresetJianguoyun,
      WebDavPreset.nextcloud => l10n.webdavPresetNextcloud,
      WebDavPreset.alist => l10n.webdavPresetAlist,
      WebDavPreset.custom => l10n.webdavPresetCustom,
    };

/// Maps WebDAV errors and persisted status codes without exposing request data.
String webDavErrorMessage(AppLocalizations l10n, Object error) {
  final code = switch (error) {
    WebDavException(statusCode: 401) => 'unauthorized',
    WebDavException(statusCode: 403) => 'forbidden',
    WebDavException(statusCode: 429) => 'rateLimited',
    WebDavException(:final code) => code.name,
    AccountSyncException(:final code) => code,
    FormatException() => 'invalidConfig',
    String() => error,
    _ => null,
  };
  return switch (code) {
    'httpRequired' => l10n.webdavHttpRequired,
    'invalidConfig' || 'webdav_not_configured' => l10n.webdavInvalidConfig,
    'unauthorized' || '401' => l10n.webdavUnauthorized,
    'forbidden' || '403' => l10n.webdavForbidden,
    'notFound' || '404' => l10n.webdavNotFound,
    'conflict' || '409' || '412' => l10n.webdavConflictError,
    'rateLimited' || '429' => l10n.webdavRateLimited,
    'serverError' => l10n.webdavServerError,
    'networkError' => l10n.webdavNetworkError,
    'invalidData' => l10n.webdavInvalidData,
    _ when isAccountNetworkError(error) => l10n.webdavNetworkError,
    _ => l10n.webdavOperationFailed,
  };
}
