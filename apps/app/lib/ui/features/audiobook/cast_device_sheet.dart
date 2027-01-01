import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../domain/cast.dart';
import '../../../state/cast_controller.dart';
import '../../design/primitives.dart';
import '../../design/tokens.dart';
import '../../design/typography.dart';

class CastDeviceSheet extends ConsumerStatefulWidget {
  const CastDeviceSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const CastDeviceSheet(),
    );
  }

  @override
  ConsumerState<CastDeviceSheet> createState() => _CastDeviceSheetState();
}

class _CastDeviceSheetState extends ConsumerState<CastDeviceSheet> {
  final TextEditingController _appIdController = TextEditingController();
  bool _savingAppId = false;
  bool _appIdInitialized = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final notifier = ref.read(castControllerProvider.notifier);
      unawaited(notifier.refreshDevices());
      unawaited(notifier.refreshCastConfig());
      unawaited(notifier.refreshSession());
    });
  }

  @override
  void dispose() {
    _appIdController.dispose();
    super.dispose();
  }

  Future<void> _saveAppId() async {
    setState(() => _savingAppId = true);
    try {
      await ref
          .read(castControllerProvider.notifier)
          .updateReceiverAppId(_appIdController.text.trim());
      if (mounted) {
        showShelfdToast(
          context,
          'Cast receiver App ID updated.',
          kind: ShelfdBannerKind.success,
        );
      }
    } catch (e) {
      if (mounted) {
        showShelfdToast(context, e.toString(), kind: ShelfdBannerKind.error);
      }
    } finally {
      if (mounted) setState(() => _savingAppId = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final cast = ref.watch(castControllerProvider);
    final notifier = ref.read(castControllerProvider.notifier);
    final config = cast.receiverConfig;

    if (!_appIdInitialized && config != null) {
      _appIdInitialized = true;
      _appIdController.text = config.receiverAppId;
    }

    final session = cast.session;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            AppTokens.space5,
            AppTokens.space4,
            AppTokens.space5,
            AppTokens.space5 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.cast_rounded, color: c.accentPrimary, size: 22),
                    const SizedBox(width: AppTokens.space2),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          'Cast Audio',
                          style: ShelfdTypography.serif(22, color: c.ink),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Refresh cast devices',
                      onPressed: cast.isDiscovering
                          ? null
                          : () => notifier.refreshDevices(refresh: true),
                      icon: cast.isDiscovering
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.accentPrimary,
                              ),
                            )
                          : Icon(Icons.refresh_rounded, color: c.secondaryInk),
                    ),
                    IconButton(
                      tooltip: 'Close cast sheet',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close_rounded, color: c.secondaryInk),
                    ),
                  ],
                ),
                if (cast.errorMessage != null &&
                    cast.errorMessage!.isNotEmpty) ...[
                  const SizedBox(height: AppTokens.space3),
                  ShelfdInlineBanner(
                    kind: ShelfdBannerKind.error,
                    message: cast.errorMessage!,
                  ),
                ],
                if (cast.isConnected && session != null) ...[
                  const SizedBox(height: AppTokens.space4),
                  _ActiveCastSessionCard(
                    session: session,
                    onStop: () async {
                      await notifier.disconnectToLocal();
                      if (context.mounted) {
                        showShelfdToast(context, 'Returned playback to device.');
                      }
                    },
                    onVolumeChanged: notifier.setCastVolume,
                    onToggleMute: () => notifier.setMuted(!session.muted),
                    onToggleCaptions: (v) => notifier.setCaptionsEnabled(v),
                  ),
                ],
                const SizedBox(height: AppTokens.space4),
                Text(
                  'AVAILABLE DEVICES',
                  style: ShelfdTypography.mono(
                    10,
                    color: c.mutedInk,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppTokens.space2),
                if (cast.devices.isEmpty && !cast.isDiscovering)
                  const ShelfdEmptyState(
                    icon: Icons.speaker_group_outlined,
                    title: 'No Cast Devices Found',
                    message:
                        'Make sure your Google Cast speaker or display is on the same network, then refresh.',
                  )
                else if (cast.devices.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppTokens.space6,
                    ),
                    child: Center(
                      child: CircularProgressIndicator(color: c.accentPrimary),
                    ),
                  )
                else
                  Column(
                    children: [
                      for (var i = 0; i < cast.devices.length; i++) ...[
                        if (i > 0) Divider(color: c.subtleBorder, height: 1),
                        _CastDeviceRow(
                          device: cast.devices[i],
                          isActive: session?.device.id == cast.devices[i].id &&
                              cast.isConnected,
                          isBusy: cast.isConnecting,
                          onConnect: () =>
                              notifier.connectToDevice(cast.devices[i]),
                        ),
                      ],
                    ],
                  ),
                const SizedBox(height: AppTokens.space4),
                Divider(color: c.subtleBorder, height: 1),
                Theme(
                  data: Theme.of(context).copyWith(
                    dividerColor: Colors.transparent,
                  ),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(
                      bottom: AppTokens.space3,
                    ),
                    title: Text(
                      'Receiver App ID',
                      style: ShelfdTypography.sans(
                        14,
                        color: c.ink,
                        weight: FontWeight.w500,
                      ),
                    ),
                    subtitle: Text(
                      'Active: ${config?.effectiveAppId ?? 'CC1AD845'}',
                      style: ShelfdTypography.mono(11, color: c.mutedInk),
                    ),
                    children: [
                      TextField(
                        controller: _appIdController,
                        decoration: const InputDecoration(
                          labelText: 'Custom Cast Receiver App ID',
                          hintText: 'Leave blank for default (CC1AD845)',
                        ),
                      ),
                      const SizedBox(height: AppTokens.space3),
                      Align(
                        alignment: Alignment.centerRight,
                        child: ShelfdPrimaryButton(
                          label: 'Save App ID',
                          loading: _savingAppId,
                          onPressed: _saveAppId,
                        ),
                      ),
                    ],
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

class _ActiveCastSessionCard extends StatelessWidget {
  final CastSessionSnapshot session;
  final VoidCallback onStop;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onToggleMute;
  final ValueChanged<bool> onToggleCaptions;

  const _ActiveCastSessionCard({
    required this.session,
    required this.onStop,
    required this.onVolumeChanged,
    required this.onToggleMute,
    required this.onToggleCaptions,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppTokens.space4),
      decoration: BoxDecoration(
        color: c.containerLow,
        borderRadius: BorderRadius.circular(AppTokens.radiusLg),
        border: Border.all(color: c.accentPrimary.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                session.device.hasVideo
                    ? Icons.tv_rounded
                    : Icons.speaker_rounded,
                color: c.accentPrimary,
                size: 20,
              ),
              const SizedBox(width: AppTokens.space2),
              Expanded(
                child: Text(
                  session.device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ShelfdTypography.sans(
                    15,
                    color: c.ink,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              StatusBadge(
                label: session.phase.name.toUpperCase(),
                kind: ShelfdBannerKind.success,
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space3),
          Row(
            children: [
              IconButton(
                tooltip: session.muted ? 'Unmute cast' : 'Mute cast',
                onPressed: onToggleMute,
                icon: Icon(
                  session.muted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: c.secondaryInk,
                ),
              ),
              Expanded(
                child: Slider(
                  value: session.muted ? 0.0 : session.volume.clamp(0.0, 1.0),
                  activeColor: c.accentPrimary,
                  inactiveColor: c.border,
                  onChanged: onVolumeChanged,
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  '${((session.muted ? 0.0 : session.volume) * 100).round()}%',
                  textAlign: TextAlign.right,
                  style: ShelfdTypography.mono(11, color: c.mutedInk),
                ),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Closed captions / Read-along text',
              style: ShelfdTypography.sans(13, color: c.ink),
            ),
            value: session.captionsEnabled,
            activeThumbColor: c.accentPrimary,
            onChanged: onToggleCaptions,
          ),
          const SizedBox(height: AppTokens.space2),
          ShelfdSecondaryButton(
            label: 'Stop Casting',
            icon: Icons.cast_connected_rounded,
            expand: true,
            onPressed: onStop,
          ),
        ],
      ),
    );
  }
}

class _CastDeviceRow extends StatelessWidget {
  final CastDevice device;
  final bool isActive;
  final bool isBusy;
  final VoidCallback onConnect;

  const _CastDeviceRow({
    required this.device,
    required this.isActive,
    required this.isBusy,
    required this.onConnect,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final subtitleParts = <String>[
      if (device.model.isNotEmpty) device.model,
      if (device.host.isNotEmpty) device.host,
      if (device.isLocal) 'LAN',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.space2),
      child: Row(
        children: [
          Icon(
            device.hasVideo ? Icons.tv_rounded : Icons.speaker_rounded,
            color: isActive ? c.accentPrimary : c.secondaryInk,
            size: 22,
          ),
          const SizedBox(width: AppTokens.space3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ShelfdTypography.sans(
                    14,
                    color: c.ink,
                    weight: FontWeight.w500,
                  ),
                ),
                if (subtitleParts.isNotEmpty)
                  Text(
                    subtitleParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ShelfdTypography.mono(11, color: c.mutedInk),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppTokens.space2),
          if (isActive)
            const StatusBadge(label: 'ACTIVE', kind: ShelfdBannerKind.success)
          else
            ShelfdSecondaryButton(
              label: 'Connect',
              onPressed: isBusy ? null : onConnect,
            ),
        ],
      ),
    );
  }
}
