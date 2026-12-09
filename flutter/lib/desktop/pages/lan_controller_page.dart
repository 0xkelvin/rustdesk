import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

class LanControllerPage extends StatefulWidget {
  const LanControllerPage({Key? key}) : super(key: key);

  @override
  State<LanControllerPage> createState() => _LanControllerPageState();
}

class _LanControllerPageState extends State<LanControllerPage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver, WindowListener {
  @override
  bool get wantKeepAlive => true;

  // Modern Obsidian / Indigo-Emerald Palette
  static const _bgTop = Color(0xFF0A0F1E);
  static const _bgBottom = Color(0xFF111827);
  static const _cardBg = Color(0xFF161F33);
  static const _tileBg = Color(0xFF0F172A);
  static const _border = Color(0xFF26334D);
  static const _accent = Color(0xFF4F8BFF);
  static const _accentDeep = Color(0xFF3B6FE8);
  static const _emerald = Color(0xFF10B981);
  static const _amber = Color(0xFFF59E0B);
  static const _danger = Color(0xFFEF4444);
  static const _textPrimary = Color(0xFFF8FAFC);
  static const _textSecondary = Color(0xFF94A3B8);
  static const _textMuted = Color(0xFF64748B);

  final _idController = IDTextEditingController();
  final _idFocusNode = FocusNode();
  final _svcStopped = false.obs;

  late final Peers _recentPeers;
  StreamSubscription? _uniLinksSubscription;
  Timer? _serverPollTimer;
  Timer? _connectStatusTimer;
  Timer? _onlinePollTimer;

  bool _busy = true;
  bool _running = false;
  bool _hbbsAlive = false;
  bool _hbbrAlive = false;
  bool _clientSynced = false;
  bool _clientReady = false;
  String _lanIp = '...';
  String _shortOctet = '';
  String _pin = '';
  String _publicKey = '';
  String _error = '';

  @override
  void initState() {
    super.initState();
    Get.put<RxBool>(_svcStopped, tag: 'stop-service');
    Get.put<IDTextEditingController>(_idController);
    windowManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
    _registerMultiWindowHandlers();
    _uniLinksSubscription = listenUniLinks();

    _recentPeers = Peers(
      name: 'lan_controller_recent',
      getInitPeers: null,
      loadEvent: LoadEvent.recent,
    );
    _recentPeers.addListener(_onRecentPeersChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final lastRemoteId = await bind.mainGetLastRemoteId();
      if (mounted && lastRemoteId.isNotEmpty && _idController.text.isEmpty) {
        setState(() {
          _idController.id = lastRemoteId;
        });
      }
      await _runServerAction('start');
      await bind.mainLoadRecentPeers();
      await _pollClientConnectStatus();
    });

    _serverPollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_busy) {
        _runServerAction('status', silent: true);
      }
    });

    _connectStatusTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _pollClientConnectStatus();
    });

    _onlinePollTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _queryRecentPeersOnline();
    });
  }

  void _onRecentPeersChanged() {
    if (mounted) {
      setState(() {});
    }
    _queryRecentPeersOnline();
  }

  void _queryRecentPeersOnline() {
    final ids = _recentPeers.peers.map((p) => p.id).where((id) => id.isNotEmpty).toList();
    if (ids.isNotEmpty) {
      bind.queryOnlines(ids: ids);
    }
  }

  void _registerMultiWindowHandlers() {
    rustDeskWinManager.registerActiveWindowListener(onActiveWindowChanged);

    screenToMap(window_size.Screen screen) => {
          'frame': {
            'l': screen.frame.left,
            't': screen.frame.top,
            'r': screen.frame.right,
            'b': screen.frame.bottom,
          },
          'visibleFrame': {
            'l': screen.visibleFrame.left,
            't': screen.visibleFrame.top,
            'r': screen.visibleFrame.right,
            'b': screen.visibleFrame.bottom,
          },
          'scaleFactor': screen.scaleFactor,
        };

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      if (call.method == kWindowMainWindowOnTop) {
        windowOnTop(null);
      } else if (call.method == kWindowRefreshCurrentUser) {
        gFFI.userModel.refreshCurrentUser();
      } else if (call.method == kWindowGetScreenList) {
        return jsonEncode(
            (await window_size.getScreenList()).map(screenToMap).toList());
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      } else if (call.method == kWindowEventShow) {
        await rustDeskWinManager.registerActiveWindow(call.arguments["id"]);
      } else if (call.method == kWindowEventHide) {
        await rustDeskWinManager.unregisterActiveWindow(call.arguments['id']);
      } else if (call.method == kWindowConnect) {
        await connectMainDesktop(
          call.arguments['id'],
          isFileTransfer: call.arguments['isFileTransfer'],
          isViewCamera: call.arguments['isViewCamera'],
          isTerminal: call.arguments['isTerminal'],
          isTcpTunneling: call.arguments['isTcpTunneling'],
          isRDP: call.arguments['isRDP'],
          password: call.arguments['password'],
          forceRelay: call.arguments['forceRelay'],
          connToken: call.arguments['connToken'],
          loginMethod: call.arguments['loginMethod'] ?? '',
        );
      } else if (call.method == kWindowBumpMouse) {
        return RdPlatformChannel.instance.bumpMouse(
            dx: call.arguments['dx'], dy: call.arguments['dy']);
      } else if (call.method == kWindowEventMoveTabToNewWindow) {
        final args = call.arguments.split(',');
        int? windowId;
        try {
          windowId = int.parse(args[0]);
        } catch (_) {}
        WindowType? windowType;
        try {
          windowType = WindowType.values.byName(args[3]);
        } catch (_) {}
        if (windowId != null && windowType != null) {
          await rustDeskWinManager.moveTabToNewWindow(
              windowId, args[1], args[2], windowType);
        }
      } else if (call.method == kWindowEventOpenMonitorSession) {
        final args = jsonDecode(call.arguments);
        await rustDeskWinManager.openMonitorSession(
          args['window_id'] as int,
          args['peer_id'] as String,
          args['display'] as int,
          args['display_count'] as int,
          parseParamScreenRect(args),
          args['window_type'] as int,
        );
      } else if (call.method == kWindowEventRemoteWindowCoords) {
        final windowId = int.tryParse(call.arguments);
        if (windowId != null) {
          return jsonEncode(
              await rustDeskWinManager.getOtherRemoteWindowCoords(windowId));
        }
      }
    });
  }

  Future<void> _pollClientConnectStatus() async {
    try {
      final raw = await bind.mainGetConnectStatus();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final statusNum = decoded['status_num'] as int? ?? -1;
      if (statusNum == 1) {
        stateGlobal.svcStatus.value = SvcStatus.ready;
      } else if (statusNum == 0) {
        stateGlobal.svcStatus.value = SvcStatus.connecting;
      } else {
        stateGlobal.svcStatus.value = SvcStatus.notReady;
      }
      final ready = statusNum == 1;
      if (mounted && ready != _clientReady) {
        setState(() {
          _clientReady = ready;
        });
      }
    } catch (_) {}
  }

  Future<void> _runServerAction(String action,
      {String arg = '', bool silent = false}) async {
    if (!silent && mounted) {
      setState(() {
        _busy = true;
      });
    }
    try {
      final raw =
          await bind.mainLanControllerAction(action: action, arg: arg);
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _running = data['running'] == true;
        _hbbsAlive = data['hbbs_alive'] == true;
        _hbbrAlive = data['hbbr_alive'] == true;
        _clientSynced = data['client_synced'] == true;
        _lanIp = (data['lan_ip'] as String?) ?? '';
        _shortOctet = (data['short_octet'] as String?) ?? '';
        _pin = (data['pin'] as String?) ?? '';
        _publicKey = (data['public_key'] as String?) ?? '';
        _error = (data['error'] as String?) ?? '';
        _busy = false;
      });
      if (!silent) {
        if (_error.isNotEmpty) {
          showToast(_error);
        } else if (action == 'new_pin') {
          showToast('New PIN generated & local client synced');
        } else if (action == 'stop') {
          showToast('LAN server stopped');
        } else if (action == 'refresh_ip') {
          showToast('LAN IP: $_lanIp');
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (!silent) {
          _error = e.toString();
        }
      });
    }
  }

  void _copyText(String value, String label) {
    if (value.trim().isEmpty) return;
    Clipboard.setData(ClipboardData(text: value.trim()));
    showToast('$label copied');
  }

  void _connectToId(String rawId, {bool isFileTransfer = false}) {
    final id = trimID(rawId);
    if (id.isEmpty) {
      showToast('Enter a Remote Device ID first');
      return;
    }
    connect(context, id, isFileTransfer: isFileTransfer);
  }

  String _formatPin(String pin) {
    final clean = pin.trim();
    if (clean.length == 6) {
      return '${clean.substring(0, 3)} ${clean.substring(3)}';
    }
    return clean.isEmpty ? '--- ---' : clean;
  }

  String _shortKey(String key) {
    final clean = key.trim();
    if (clean.length <= 16) return clean;
    return '${clean.substring(0, 8)}...${clean.substring(clean.length - 6)}';
  }

  IconData _platformIcon(String platform) {
    final lower = platform.toLowerCase();
    if (lower.contains('mac')) return Icons.laptop_mac_rounded;
    if (lower.contains('linux')) return Icons.terminal_rounded;
    if (lower.contains('android')) return Icons.phone_android_rounded;
    return Icons.laptop_windows_rounded;
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  @override
  void onWindowEnterFullScreen() {
    stateGlobal.resizeEdgeSize.value = 0;
  }

  @override
  void onWindowLeaveFullScreen() {
    stateGlobal.resizeEdgeSize.value = stateGlobal.isMaximized.isTrue
        ? kMaximizeEdgeSize
        : windowResizeEdgeSize;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.detached) {
      bind.mainLanControllerAction(action: 'stop', arg: '');
    }
  }

  @override
  void dispose() {
    _serverPollTimer?.cancel();
    _connectStatusTimer?.cancel();
    _onlinePollTimer?.cancel();
    _uniLinksSubscription?.cancel();
    _recentPeers.removeListener(_onRecentPeersChanged);
    _recentPeers.dispose();
    _idController.dispose();
    _idFocusNode.dispose();
    windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
    if (Get.isRegistered<RxBool>(tag: 'stop-service')) {
      Get.delete<RxBool>(tag: 'stop-service');
    }
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_bgTop, _bgBottom],
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(),
                const SizedBox(height: 22),
                _buildPairingHeroCard(),
                const SizedBox(height: 20),
                _buildConnectCard(),
                const SizedBox(height: 24),
                _buildRecentDevicesSection(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final statusColor = _busy
        ? _accent
        : (_running ? _emerald : _amber);
    final statusLabel = _busy
        ? 'Syncing...'
        : (_running ? 'Server Running' : 'Server Stopped');

    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [_accent, Color(0xFF6366F1)],
            ),
            boxShadow: [
              BoxShadow(
                color: _accent.withOpacity(0.28),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: const Icon(Icons.hub_rounded, color: Colors.white, size: 24),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: const [
              Text(
                'LAN Controller',
                style: TextStyle(
                  color: _textPrimary,
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'Private Local Remote Desktop Hub',
                style: TextStyle(
                  color: _textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: statusColor.withOpacity(0.12),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: statusColor.withOpacity(0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_busy)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: statusColor,
                  ),
                )
              else
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: statusColor,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: statusColor.withOpacity(0.6),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                ),
              const SizedBox(width: 8),
              Text(
                statusLabel,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          height: 36,
          child: OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => _runServerAction(_running ? 'stop' : 'start'),
            icon: Icon(
              _running ? Icons.stop_rounded : Icons.play_arrow_rounded,
              size: 17,
              color: _running ? _danger : _emerald,
            ),
            label: Text(
              _running ? 'Stop' : 'Start',
              style: TextStyle(
                color: _running ? _textPrimary : _emerald,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: _cardBg,
              side: BorderSide(
                color: _running ? _border : _emerald.withOpacity(0.45),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: 'Advanced RustDesk Settings',
          child: InkWell(
            onTap: () => DesktopTabPage.onAddSetting(),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: _cardBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _border),
              ),
              child: const Icon(
                Icons.tune_rounded,
                color: _textSecondary,
                size: 18,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPairingHeroCard() {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.28),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                'PAIR REMOTE DEVICE',
                style: TextStyle(
                  color: _textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Enter this IP and 6-digit PIN on the remote Windows client',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _textMuted,
                    fontSize: 12,
                  ),
                ),
              ),
              if (_clientSynced && _running)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: _emerald.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: const [
                      Icon(Icons.check_circle_rounded,
                          size: 13, color: _emerald),
                      SizedBox(width: 5),
                      Text(
                        'Auto-synced',
                        style: TextStyle(
                          color: _emerald,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 600;
              final ipTile = _buildIpTile();
              final pinTile = _buildPinTile();
              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ipTile,
                    const SizedBox(height: 14),
                    pinTile,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: ipTile),
                  const SizedBox(width: 16),
                  Expanded(child: pinTile),
                ],
              );
            },
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _danger.withOpacity(0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _danger.withOpacity(0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline_rounded,
                      color: _danger, size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _error,
                      style: const TextStyle(color: _textPrimary, fontSize: 12.5),
                    ),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => _runServerAction('start'),
                    child: const Text('Retry',
                        style: TextStyle(color: _textPrimary)),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _tileBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: _border.withOpacity(0.7)),
            ),
            child: Wrap(
              spacing: 18,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildHealthDot('ID Server (hbbs)', _hbbsAlive),
                _buildHealthDot('Relay (hbbr)', _hbbrAlive),
                _buildHealthDot('Local Client Ready', _clientReady),
                if (_publicKey.isNotEmpty)
                  InkWell(
                    onTap: () => _copyText(_publicKey, 'Public Key'),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.vpn_key_rounded,
                              size: 13, color: _textMuted),
                          const SizedBox(width: 6),
                          Text(
                            'Key: ${_shortKey(_publicKey)}',
                            style: const TextStyle(
                              color: _textSecondary,
                              fontSize: 11.5,
                              fontFamily: 'monospace',
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.copy_rounded,
                              size: 12, color: _textMuted),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIpTile() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _tileBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.wifi_rounded, size: 15, color: _accent),
              const SizedBox(width: 7),
              const Text(
                'CONTROLLER IP',
                style: TextStyle(
                  color: _textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.9,
                ),
              ),
              const Spacer(),
              Tooltip(
                message: 'Refresh LAN IP',
                child: InkWell(
                  onTap: _busy ? null : () => _runServerAction('refresh_ip'),
                  borderRadius: BorderRadius.circular(6),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.sync_rounded,
                        size: 16, color: _textSecondary),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SelectableText(
            _lanIp.isEmpty ? 'Detecting...' : _lanIp,
            style: const TextStyle(
              color: _textPrimary,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              if (_shortOctet.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: _accent.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _accent.withOpacity(0.3)),
                  ),
                  child: Text(
                    'Short IP: $_shortOctet',
                    style: const TextStyle(
                      color: _accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              const Spacer(),
              _buildSmallActionButton(
                icon: Icons.copy_rounded,
                label: 'Copy IP',
                onPressed: () => _copyText(_lanIp, 'Controller IP'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPinTile() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _tileBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: const [
              Icon(Icons.lock_rounded, size: 15, color: _emerald),
              SizedBox(width: 7),
              Text(
                '6-DIGIT PAIRING PIN',
                style: TextStyle(
                  color: _textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.9,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SelectableText(
            _formatPin(_pin),
            style: const TextStyle(
              color: _textPrimary,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
              letterSpacing: 3.0,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _buildSmallActionButton(
                icon: Icons.copy_rounded,
                label: 'Copy PIN',
                onPressed: () => _copyText(_pin, 'Pairing PIN'),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 30,
                child: ElevatedButton.icon(
                  onPressed: _busy ? null : () => _runServerAction('new_pin'),
                  icon: const Icon(Icons.autorenew_rounded, size: 15),
                  label: const Text('New PIN'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSmallActionButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      height: 30,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 14, color: _textSecondary),
        label: Text(
          label,
          style: const TextStyle(
            color: _textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        style: OutlinedButton.styleFrom(
          backgroundColor: _cardBg,
          side: const BorderSide(color: _border),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
    );
  }

  Widget _buildHealthDot(String label, bool ok) {
    final color = ok ? _emerald : _textMuted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: ok ? _textSecondary : _textMuted,
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _buildConnectCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'CONNECT TO REMOTE DEVICE',
            style: TextStyle(
              color: _textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _idController,
                  focusNode: _idFocusNode,
                  inputFormatters: [IDTextInputFormatter()],
                  style: const TextStyle(
                    color: _textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    fontFamily: 'monospace',
                    letterSpacing: 1.0,
                  ),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: _tileBg,
                    hintText: 'Enter Remote ID (e.g. 437 195 158)',
                    hintStyle: const TextStyle(
                      color: _textMuted,
                      fontSize: 14.5,
                      fontFamily: 'sans-serif',
                      fontWeight: FontWeight.w400,
                      letterSpacing: 0,
                    ),
                    prefixIcon: const Icon(
                      Icons.desktop_windows_rounded,
                      color: _textSecondary,
                      size: 20,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 15),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: _border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: _accent, width: 1.5),
                    ),
                  ),
                  onSubmitted: (val) => _connectToId(val),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: () => _connectToId(_idController.text),
                  icon: const Icon(Icons.arrow_forward_rounded, size: 19),
                  label: const Text('Connect'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentDeep,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    textStyle: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: 'File Transfer',
                child: SizedBox(
                  height: 50,
                  width: 50,
                  child: OutlinedButton(
                    onPressed: () =>
                        _connectToId(_idController.text, isFileTransfer: true),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: _tileBg,
                      side: const BorderSide(color: _border),
                      padding: EdgeInsets.zero,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Icon(
                      Icons.folder_open_rounded,
                      color: _textSecondary,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRecentDevicesSection() {
    final peers = _recentPeers.peers;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Text(
              'RECENT DEVICES',
              style: TextStyle(
                color: _textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.1,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: _cardBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: _border),
              ),
              child: Text(
                '${peers.length}',
                style: const TextStyle(
                  color: _textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: () async {
                await bind.mainLoadRecentPeers();
                _queryRecentPeersOnline();
              },
              icon: const Icon(Icons.refresh_rounded,
                  size: 15, color: _textSecondary),
              label: const Text(
                'Refresh',
                style: TextStyle(color: _textSecondary, fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (peers.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            decoration: BoxDecoration(
              color: _cardBg.withOpacity(0.65),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _border),
            ),
            child: Column(
              children: const [
                Icon(Icons.devices_rounded, size: 32, color: _textMuted),
                SizedBox(height: 10),
                Text(
                  'No recent devices yet',
                  style: TextStyle(
                    color: _textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Enter the Controller IP and 6-digit PIN on your remote laptop, then enter its ID above to connect.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 14,
            runSpacing: 14,
            children: peers.map(_buildPeerCard).toList(),
          ),
      ],
    );
  }

  Widget _buildPeerCard(Peer peer) {
    final title = peer.alias.isNotEmpty
        ? peer.alias
        : (peer.hostname.isNotEmpty ? peer.hostname : formatID(peer.id));
    final subtitle = peer.username.isNotEmpty
        ? '${peer.username}  •  ${formatID(peer.id)}'
        : formatID(peer.id);

    return SizedBox(
      width: 286,
      child: Material(
        color: _cardBg,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: () => _connectToId(peer.id),
          borderRadius: BorderRadius.circular(14),
          hoverColor: _accent.withOpacity(0.08),
          child: Container(
            padding: const EdgeInsets.all(15),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: peer.online ? _emerald.withOpacity(0.4) : _border,
              ),
            ),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: _tileBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: _border),
                      ),
                      child: Icon(
                        _platformIcon(peer.platform),
                        color: _accent,
                        size: 20,
                      ),
                    ),
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          color: peer.online ? _emerald : _textMuted,
                          shape: BoxShape.circle,
                          border: Border.all(color: _cardBg, width: 2),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _textSecondary,
                          fontSize: 11.5,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: 'Remove from recent',
                  child: InkWell(
                    onTap: () async {
                      await bind.mainRemovePeer(id: peer.id);
                      await bind.mainLoadRecentPeers();
                    },
                    borderRadius: BorderRadius.circular(6),
                    child: const Padding(
                      padding: EdgeInsets.all(6),
                      child: Icon(Icons.close_rounded,
                          size: 16, color: _textMuted),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
