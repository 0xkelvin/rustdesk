import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/neo_theme.dart';
import 'package:flutter_hbb/models/platform_model.dart';

enum NeoSettingsSection {
  display,
  session,
  hubAbout,
}

class NeoSettingsPage extends StatefulWidget {
  const NeoSettingsPage({Key? key}) : super(key: key);

  @override
  State<NeoSettingsPage> createState() => _NeoSettingsPageState();
}

class _NeoSettingsPageState extends State<NeoSettingsPage> {
  NeoSettingsSection _section = NeoSettingsSection.display;

  final _customPinController = TextEditingController();
  bool _serverBusy = false;
  bool _serverRunning = false;
  String _lanIp = '';
  String _pin = '';
  String _publicKey = '';

  bool _supportsH264 = false;
  bool _supportsH265 = false;

  @override
  void initState() {
    super.initState();
    _detectCodecs();
    _refreshServerInfo();
  }

  void _detectCodecs() {
    try {
      final decoded = jsonDecode(bind.mainSupportedHwdecodings());
      if (decoded is Map) {
        _supportsH264 = decoded['h264'] == true;
        _supportsH265 = decoded['h265'] == true;
      }
    } catch (_) {}
  }

  Future<void> _refreshServerInfo() async {
    try {
      final raw =
          await bind.mainLanControllerAction(action: 'status', arg: '');
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _serverRunning = data['running'] == true;
        _lanIp = (data['lan_ip'] as String?) ?? '';
        _pin = (data['pin'] as String?) ?? '';
        _publicKey = (data['public_key'] as String?) ?? '';
      });
    } catch (_) {}
  }

  Future<void> _applyCustomPin() async {
    final pin = _customPinController.text.replaceAll(RegExp(r'\s+'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      showToast('Enter exactly 6 digits for the PIN');
      return;
    }
    setState(() => _serverBusy = true);
    try {
      final raw =
          await bind.mainLanControllerAction(action: 'new_pin', arg: pin);
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (!mounted) return;
      final err = (data['error'] as String?) ?? '';
      setState(() {
        _serverBusy = false;
        _serverRunning = data['running'] == true;
        _lanIp = (data['lan_ip'] as String?) ?? '';
        _pin = (data['pin'] as String?) ?? '';
        _publicKey = (data['public_key'] as String?) ?? '';
      });
      if (err.isNotEmpty) {
        showToast(err);
      } else {
        _customPinController.clear();
        showToast('Custom PIN $pin applied & key auto-synced');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _serverBusy = false);
        showToast(e.toString());
      }
    }
  }

  Future<void> _restartServer() async {
    setState(() => _serverBusy = true);
    try {
      final raw = await bind.mainLanControllerAction(action: 'start', arg: '');
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _serverBusy = false;
        _serverRunning = data['running'] == true;
        _lanIp = (data['lan_ip'] as String?) ?? '';
        _pin = (data['pin'] as String?) ?? '';
        _publicKey = (data['public_key'] as String?) ?? '';
      });
      showToast('Local LAN Hub restarted');
    } catch (e) {
      if (mounted) {
        setState(() => _serverBusy = false);
        showToast(e.toString());
      }
    }
  }

  @override
  void dispose() {
    _customPinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [NeoPalette.bgTop, NeoPalette.bgBottom],
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSidebar(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: _buildSectionBody(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSidebar() {
    return Container(
      width: 224,
      decoration: const BoxDecoration(
        color: Color(0xFF0D1426),
        border: Border(
          right: BorderSide(color: NeoPalette.border, width: 1),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  'assets/neo_icon.png',
                  width: 28,
                  height: 28,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 10),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Settings',
                    style: TextStyle(
                      color: NeoPalette.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    'Neo Control',
                    style: TextStyle(
                      color: NeoPalette.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 24),
          _buildNavItem(
            section: NeoSettingsSection.display,
            icon: Icons.monitor_rounded,
            label: 'Display & Video',
          ),
          const SizedBox(height: 6),
          _buildNavItem(
            section: NeoSettingsSection.session,
            icon: Icons.keyboard_rounded,
            label: 'Session & Input',
          ),
          const SizedBox(height: 6),
          _buildNavItem(
            section: NeoSettingsSection.hubAbout,
            icon: Icons.hub_rounded,
            label: 'LAN Hub & About',
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: NeoPalette.tileBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: NeoPalette.border),
            ),
            child: const Text(
              'Local LAN-only mode.\nPublic cloud servers and accounts are disabled.',
              style: TextStyle(
                color: NeoPalette.textMuted,
                fontSize: 11,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavItem({
    required NeoSettingsSection section,
    required IconData icon,
    required String label,
  }) {
    final selected = _section == section;
    return InkWell(
      onTap: () => setState(() => _section = section),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? NeoPalette.accent.withOpacity(0.15)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? NeoPalette.accent.withOpacity(0.4)
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 18,
              color: selected ? NeoPalette.accent : NeoPalette.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color:
                      selected ? NeoPalette.textPrimary : NeoPalette.textSecondary,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionBody() {
    switch (_section) {
      case NeoSettingsSection.display:
        return _buildDisplaySection();
      case NeoSettingsSection.session:
        return _buildSessionSection();
      case NeoSettingsSection.hubAbout:
        return _buildHubAboutSection();
    }
  }

  Widget _buildSectionHeader(String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: NeoPalette.textPrimary,
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: const TextStyle(
            color: NeoPalette.textSecondary,
            fontSize: 13,
          ),
        ),
      ],
    );
  }

  Widget _buildCard({
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: NeoPalette.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: NeoPalette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: NeoPalette.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 3),
            Text(
              subtitle,
              style: const TextStyle(
                color: NeoPalette.textMuted,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _buildChoicePills({
    required List<MapEntry<String, String>> options,
    required String selected,
    required ValueChanged<String> onSelected,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options.map((entry) {
        final active = selected == entry.key ||
            (selected.isEmpty && entry == options.first);
        return InkWell(
          onTap: () => onSelected(entry.key),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: active ? NeoPalette.accentDeep : NeoPalette.tileBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: active ? NeoPalette.accent : NeoPalette.border,
              ),
            ),
            child: Text(
              entry.value,
              style: TextStyle(
                color: active ? Colors.white : NeoPalette.textSecondary,
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildSwitchRow({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: NeoPalette.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  color: NeoPalette.textMuted,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Switch(
          value: value,
          onChanged: onChanged,
          activeColor: Colors.white,
          activeTrackColor: NeoPalette.accent,
          inactiveThumbColor: NeoPalette.textSecondary,
          inactiveTrackColor: NeoPalette.tileBg,
        ),
      ],
    );
  }

  Widget _buildDisplaySection() {
    final viewStyle = bind.mainGetUserDefaultOption(key: kOptionViewStyle);
    final imageQuality =
        bind.mainGetUserDefaultOption(key: kOptionImageQuality);
    final codec = bind.mainGetUserDefaultOption(key: kOptionCodecPreference);
    final hwcodec = mainGetBoolOptionSync(kOptionEnableHwcodec);
    final abr = mainGetBoolOptionSync(kOptionEnableAbr);

    final codecOptions = <MapEntry<String, String>>[
      const MapEntry('auto', 'Auto'),
      const MapEntry('vp9', 'VP9'),
      const MapEntry('av1', 'AV1'),
      if (_supportsH264) const MapEntry('h264', 'H.264 (HW)'),
      if (_supportsH265) const MapEntry('h265', 'H.265 (HW)'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionHeader(
          'Display & Video',
          'Tune image clarity, scaling, and hardware decoding for remote sessions.',
        ),
        const SizedBox(height: 20),
        _buildCard(
          title: 'Default View Scaling',
          subtitle: 'How the remote desktop fits inside your Neo Control window.',
          child: _buildChoicePills(
            selected: viewStyle,
            options: const [
              MapEntry(kRemoteViewStyleAdaptive, 'Scale Adaptive (Fit Window)'),
              MapEntry(kRemoteViewStyleOriginal, 'Original 1:1 Resolution'),
            ],
            onSelected: (v) async {
              await bind.mainSetUserDefaultOption(
                  key: kOptionViewStyle, value: v);
              setState(() {});
            },
          ),
        ),
        const SizedBox(height: 14),
        _buildCard(
          title: 'Default Image Quality',
          subtitle: 'Higher quality looks sharper over fast Wi-Fi or Ethernet.',
          child: _buildChoicePills(
            selected: imageQuality,
            options: const [
              MapEntry(kRemoteImageQualityBest, 'Best Quality'),
              MapEntry(kRemoteImageQualityBalanced, 'Balanced'),
              MapEntry(kRemoteImageQualityLow, 'Fast / Low Latency'),
            ],
            onSelected: (v) async {
              await bind.mainSetUserDefaultOption(
                  key: kOptionImageQuality, value: v);
              setState(() {});
            },
          ),
        ),
        const SizedBox(height: 14),
        _buildCard(
          title: 'Video Codec & Performance',
          subtitle: 'Select preferred video codec and hardware acceleration.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildChoicePills(
                selected: codec.isEmpty ? 'auto' : codec,
                options: codecOptions,
                onSelected: (v) async {
                  await bind.mainSetUserDefaultOption(
                      key: kOptionCodecPreference, value: v);
                  setState(() {});
                },
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Divider(color: NeoPalette.border, height: 1),
              ),
              _buildSwitchRow(
                title: 'Hardware Codec Acceleration',
                subtitle: 'Use GPU decoding when available for smoother frames.',
                value: hwcodec,
                onChanged: (v) async {
                  await mainSetBoolOption(kOptionEnableHwcodec, v);
                  if (v) {
                    bind.mainCheckHwcodec();
                  }
                  setState(() {});
                },
              ),
              const SizedBox(height: 12),
              _buildSwitchRow(
                title: 'Adaptive Bitrate',
                subtitle: 'Automatically adjust stream bitrate on busy Wi-Fi.',
                value: abr,
                onChanged: (v) async {
                  await mainSetBoolOption(kOptionEnableAbr, v);
                  setState(() {});
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSessionSection() {
    final openInTabs = mainGetLocalBoolOptionSync(kOptionOpenNewConnInTabs);
    final confirmClose =
        mainGetLocalBoolOptionSync(kOptionEnableConfirmClosingTabs);
    final syncClip =
        mainGetLocalBoolOptionSync(kOptionAllowSyncClipboardBetweenSessions);
    final keepAwake =
        mainGetLocalBoolOptionSync(kOptionKeepAwakeDuringOutgoingSessions);
    final kbMode = bind.mainGetUserDefaultOption(key: kOptionKeyboardMode);
    final trackpadSpeed = (int.tryParse(
                bind.mainGetUserDefaultOption(key: kKeyTrackpadSpeed)) ??
            kDefaultTrackpadSpeed)
        .clamp(25, 300);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionHeader(
          'Session & Input',
          'Configure tabs, clipboard sync, keyboard mapping, and trackpad speed.',
        ),
        const SizedBox(height: 20),
        _buildCard(
          title: 'Session Behavior',
          child: Column(
            children: [
              _buildSwitchRow(
                title: 'Open New Connections in Tabs',
                subtitle:
                    'Keep multiple remote sessions grouped in a single window.',
                value: openInTabs,
                onChanged: (v) async {
                  await mainSetLocalBoolOption(kOptionOpenNewConnInTabs, v);
                  setState(() {});
                },
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(color: NeoPalette.border, height: 1),
              ),
              _buildSwitchRow(
                title: 'Confirm Before Closing Multiple Tabs',
                subtitle: 'Prevent accidentally disconnecting active sessions.',
                value: confirmClose,
                onChanged: (v) async {
                  await mainSetLocalBoolOption(
                      kOptionEnableConfirmClosingTabs, v);
                  setState(() {});
                },
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(color: NeoPalette.border, height: 1),
              ),
              _buildSwitchRow(
                title: 'Sync Clipboard Between Sessions',
                subtitle: 'Share copy/paste text seamlessly across sessions.',
                value: syncClip,
                onChanged: (v) async {
                  await mainSetLocalBoolOption(
                      kOptionAllowSyncClipboardBetweenSessions, v);
                  setState(() {});
                },
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Divider(color: NeoPalette.border, height: 1),
              ),
              _buildSwitchRow(
                title: 'Keep Computer Awake During Sessions',
                subtitle:
                    'Prevent this controller from sleeping while connected.',
                value: keepAwake,
                onChanged: (v) async {
                  await mainSetLocalBoolOption(
                      kOptionKeepAwakeDuringOutgoingSessions, v);
                  setState(() {});
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _buildCard(
          title: 'Keyboard & Trackpad',
          subtitle: 'Adjust keyboard translation and scroll sensitivity.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Keyboard Mode',
                style: TextStyle(
                  color: NeoPalette.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              _buildChoicePills(
                selected: kbMode.isEmpty ? kKeyLegacyMode : kbMode,
                options: const [
                  MapEntry(kKeyLegacyMode, 'Legacy (Default)'),
                  MapEntry(kKeyMapMode, 'Map Mode'),
                  MapEntry(kKeyTranslateMode, 'Translate Mode'),
                ],
                onSelected: (v) async {
                  await bind.mainSetUserDefaultOption(
                      key: kOptionKeyboardMode, value: v);
                  setState(() {});
                },
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  const Text(
                    'Trackpad Scroll Speed',
                    style: TextStyle(
                      color: NeoPalette.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '$trackpadSpeed%',
                    style: const TextStyle(
                      color: NeoPalette.accent,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ),
              Slider(
                value: trackpadSpeed.toDouble(),
                min: 25,
                max: 300,
                divisions: 11,
                activeColor: NeoPalette.accent,
                inactiveColor: NeoPalette.tileBg,
                onChanged: (val) async {
                  await bind.mainSetUserDefaultOption(
                    key: kKeyTrackpadSpeed,
                    value: val.round().toString(),
                  );
                  setState(() {});
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHubAboutSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionHeader(
          'LAN Hub & About',
          'Manage your embedded local server PIN and view Neo Control details.',
        ),
        const SizedBox(height: 20),
        _buildCard(
          title: 'Custom 6-Digit Pairing PIN',
          subtitle:
              'Optionally set a custom 6-digit PIN instead of a random one. Server and local client keys update automatically.',
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customPinController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: const TextStyle(
                    color: NeoPalette.textPrimary,
                    fontFamily: 'monospace',
                    fontSize: 15,
                    letterSpacing: 2,
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    filled: true,
                    fillColor: NeoPalette.tileBg,
                    hintText: 'e.g. 849201',
                    hintStyle: const TextStyle(
                      color: NeoPalette.textMuted,
                      letterSpacing: 0,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: NeoPalette.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide:
                          const BorderSide(color: NeoPalette.accent, width: 1.5),
                    ),
                  ),
                  onSubmitted: (_) => _applyCustomPin(),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                height: 44,
                child: ElevatedButton(
                  onPressed: _serverBusy ? null : _applyCustomPin,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: NeoPalette.accentDeep,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const Text('Apply PIN'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _buildCard(
          title: 'Embedded LAN Server',
          subtitle: 'Runs locally on ports 21115–21119 with Ed25519 key encryption.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: NeoPalette.tileBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NeoPalette.border),
                ),
                child: Column(
                  children: [
                    _buildInfoRow('Status', _serverRunning ? 'Running' : 'Stopped',
                        valueColor: _serverRunning
                            ? NeoPalette.emerald
                            : NeoPalette.amber),
                    const SizedBox(height: 8),
                    _buildInfoRow(
                        'LAN IP', _lanIp.isEmpty ? 'Detecting...' : _lanIp),
                    const SizedBox(height: 8),
                    _buildInfoRow('Active PIN', _pin.isEmpty ? '—' : _pin),
                    const SizedBox(height: 8),
                    _buildInfoRow('Public Key',
                        _publicKey.isEmpty ? '—' : _publicKey,
                        mono: true),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: _serverBusy ? null : _restartServer,
                  icon: const Icon(Icons.refresh_rounded,
                      size: 16, color: NeoPalette.textPrimary),
                  label: const Text(
                    'Restart LAN Server',
                    style: TextStyle(color: NeoPalette.textPrimary),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: NeoPalette.tileBg,
                    side: const BorderSide(color: NeoPalette.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: NeoPalette.cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: NeoPalette.border),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Image.asset(
                  'assets/neo_icon.png',
                  width: 56,
                  height: 56,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 16),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Neo Control',
                      style: TextStyle(
                        color: NeoPalette.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Version 1.5.5  •  Built by Neo',
                      style: TextStyle(
                        color: NeoPalette.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Private local-network remote desktop controller with embedded encrypted pairing.',
                      style: TextStyle(
                        color: NeoPalette.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildInfoRow(String label, String value,
      {Color? valueColor, bool mono = false}) {
    return Row(
      children: [
        SizedBox(
          width: 90,
          child: Text(
            label,
            style: const TextStyle(
              color: NeoPalette.textMuted,
              fontSize: 12,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: TextStyle(
              color: valueColor ?? NeoPalette.textPrimary,
              fontSize: 12,
              fontFamily: mono ? 'monospace' : null,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
