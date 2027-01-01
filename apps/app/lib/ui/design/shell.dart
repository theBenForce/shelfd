import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../state/activity_controller.dart';
import '../../state/session_controller.dart';
import 'primitives.dart';
import 'tokens.dart';
import 'typography.dart';

class ShelfdAppShell extends ConsumerWidget {
  final Widget child;
  final String location;
  final Widget? miniPlayer;

  const ShelfdAppShell({
    super.key,
    required this.child,
    required this.location,
    this.miniPlayer,
  });

  int _selectedMobileIndex() {
    if (location.startsWith('/search')) return 1;
    if (location.startsWith('/uploads')) return 2;
    if (location.startsWith('/utilities')) return 3;
    if (location.startsWith('/settings')) return 4;
    return 0;
  }

  void _goMobileTab(BuildContext context, int idx) {
    switch (idx) {
      case 0:
        context.go('/books');
      case 1:
        context.go('/search');
      case 2:
        context.go('/uploads');
      case 3:
        context.go('/utilities');
      case 4:
        context.go('/settings');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final desktop = Responsive.isDesktop(context);

    if (desktop) {
      return Scaffold(
        backgroundColor: c.background,
        body: Row(
          children: [
            _DesktopSidebar(location: location),
            VerticalDivider(color: c.subtleBorder, width: 1),
            Expanded(
              child: Column(
                children: [
                  Expanded(child: child),
                  ?miniPlayer,
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: Column(
        children: [
          Expanded(child: child),
          ?miniPlayer,
        ],
      ),
      bottomNavigationBar: NavigationBarTheme(
        data: NavigationBarThemeData(
          backgroundColor: c.surface,
          indicatorColor: c.accentContainer,
          iconTheme: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return IconThemeData(color: selected ? c.accentPrimary : c.mutedInk);
          }),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return ShelfdTypography.sans(
              11,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? c.accentPrimary : c.mutedInk,
            );
          }),
        ),
        child: Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.subtleBorder)),
          ),
          child: NavigationBar(
            selectedIndex: _selectedMobileIndex(),
            onDestinationSelected: (idx) => _goMobileTab(context, idx),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.menu_book_outlined),
                selectedIcon: Icon(Icons.menu_book_rounded),
                label: 'Library',
              ),
              NavigationDestination(
                icon: Icon(Icons.search_rounded),
                selectedIcon: Icon(Icons.manage_search_rounded),
                label: 'Search',
              ),
              NavigationDestination(
                icon: Icon(Icons.upload_file_outlined),
                selectedIcon: Icon(Icons.upload_file_rounded),
                label: 'Uploads',
              ),
              NavigationDestination(
                icon: Icon(Icons.cleaning_services_outlined),
                selectedIcon: Icon(Icons.cleaning_services_rounded),
                label: 'Utilities',
              ),
              NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings_rounded),
                label: 'Settings',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopSidebar extends ConsumerWidget {
  final String location;

  const _DesktopSidebar({required this.location});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final session = ref.watch(authSessionProvider);
    final activity = ref.watch(activityControllerProvider);
    final hostLabel = Uri.tryParse(session.serverUrl)?.host ?? '';

    return SizedBox(
      width: AppTokens.sidebarWidth,
      child: Material(
        color: c.containerLow,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppTokens.space5,
                  AppTokens.space5,
                  AppTokens.space4,
                  AppTokens.space4,
                ),
                child: Row(
                  children: [
                    Icon(Icons.auto_stories_rounded, size: 22, color: c.accentPrimary),
                    const SizedBox(width: AppTokens.space2),
                    Text(
                      'Shelfd',
                      style: ShelfdTypography.serif(22, color: c.ink),
                    ),
                    const Spacer(),
                    const BackgroundTasksButton(),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: AppTokens.space3),
                  children: [
                    _SectionLabel(label: 'Browse'),
                    _NavItem(
                      icon: Icons.menu_book_rounded,
                      label: 'Library',
                      selected: location.startsWith('/books') ||
                          location.startsWith('/series') ||
                          location.startsWith('/authors') ||
                          location.startsWith('/genres') ||
                          location.startsWith('/topics'),
                      onTap: () => context.go('/books'),
                    ),
                    _NavItem(
                      icon: Icons.search_rounded,
                      label: 'Semantic Search',
                      selected: location.startsWith('/search'),
                      onTap: () => context.go('/search'),
                    ),
                    _NavItem(
                      icon: Icons.explore_outlined,
                      label: 'Free Books',
                      selected: location.startsWith('/plugins/catalog'),
                      onTap: () => context.go('/plugins/catalog'),
                    ),
                    const SizedBox(height: AppTokens.space5),
                    _SectionLabel(label: 'Manage'),
                    _NavItem(
                      icon: Icons.upload_file_rounded,
                      label: 'Uploads',
                      selected: location.startsWith('/uploads'),
                      onTap: () => context.go('/uploads'),
                    ),
                    _NavItem(
                      icon: Icons.cleaning_services_outlined,
                      label: 'Utilities',
                      selected: location.startsWith('/utilities'),
                      onTap: () => context.go('/utilities'),
                    ),
                    _NavItem(
                      icon: Icons.settings_outlined,
                      label: 'Settings',
                      selected: location.startsWith('/settings'),
                      onTap: () => context.go('/settings'),
                    ),
                  ],
                ),
              ),
              Divider(color: c.subtleBorder, height: 1),
              Padding(
                padding: const EdgeInsets.all(AppTokens.space4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: session.offline
                                ? c.errorText
                                : (activity.sseConnected
                                    ? c.accentSecondary
                                    : c.mutedInk),
                          ),
                        ),
                        const SizedBox(width: AppTokens.space2),
                        Expanded(
                          child: Text(
                            hostLabel.isNotEmpty
                                ? hostLabel
                                : (session.offline ? 'Offline' : 'Connected'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ShelfdTypography.mono(11, color: c.secondaryInk),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppTokens.space3),
                    OutlinedButton.icon(
                      onPressed: activity.isScanning
                          ? null
                          : () async {
                              try {
                                await ref
                                    .read(activityControllerProvider.notifier)
                                    .triggerScan();
                                if (context.mounted) {
                                  showShelfdToast(
                                    context,
                                    'Library scan started.',
                                    kind: ShelfdBannerKind.success,
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  showShelfdToast(
                                    context,
                                    e.toString(),
                                    kind: ShelfdBannerKind.error,
                                  );
                                }
                              }
                            },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.secondaryInk,
                        backgroundColor: c.surface,
                        side: BorderSide(color: c.border),
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                        ),
                        textStyle: ShelfdTypography.sans(13, weight: FontWeight.w500),
                      ),
                      icon: activity.isScanning
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.accentPrimary,
                              ),
                            )
                          : const Icon(Icons.sync_rounded, size: 16),
                      label: Text(
                        activity.isScanning ? 'Scanning...' : 'Rescan Library',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String label;

  const _SectionLabel({required this.label});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTokens.space3,
        AppTokens.space2,
        AppTokens.space3,
        AppTokens.space2,
      ),
      child: Text(
        label.toUpperCase(),
        style: ShelfdTypography.mono(10, color: c.mutedInk, weight: FontWeight.w600),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? c.accentContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTokens.radiusMd),
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: AppTokens.minTouchTarget - 4),
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space3,
              vertical: AppTokens.space2,
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: selected ? c.accentPrimary : c.secondaryInk,
                ),
                const SizedBox(width: AppTokens.space3),
                Expanded(
                  child: Text(
                    label,
                    style: ShelfdTypography.sans(
                      14,
                      weight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? c.accentPrimary : c.ink,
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

class BackgroundTasksButton extends ConsumerWidget {
  const BackgroundTasksButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final activity = ref.watch(activityControllerProvider);
    final activeCount = activity.activeJobs.length + (activity.isScanning ? 1 : 0);

    return IconButton(
      tooltip: activeCount > 0
          ? 'Background tasks ($activeCount active)'
          : 'Background tasks',
      onPressed: () => _showTasksSheet(context),
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            activeCount > 0 ? Icons.sync_rounded : Icons.inbox_outlined,
            size: 20,
            color: activeCount > 0 ? c.accentPrimary : c.secondaryInk,
          ),
          if (activeCount > 0)
            Positioned(
              right: -4,
              top: -4,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: c.accentPrimary,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '$activeCount',
                  style: ShelfdTypography.mono(
                    9,
                    color: c.isDark ? const Color(0xFF161412) : Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _showTasksSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => const _TasksSheetContent(),
    );
  }
}

class _TasksSheetContent extends ConsumerWidget {
  const _TasksSheetContent();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final activity = ref.watch(activityControllerProvider);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.space5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  'Background Tasks',
                  style: ShelfdTypography.serif(20, color: c.ink),
                ),
                const Spacer(),
                if (activity.jobs.any((j) => !j.isActive))
                  TextButton(
                    onPressed: () => ref
                        .read(activityControllerProvider.notifier)
                        .clearFinishedJobs(),
                    child: const Text('Clear Finished'),
                  ),
              ],
            ),
            const SizedBox(height: AppTokens.space3),
            if (activity.jobs.isEmpty && !activity.isScanning)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppTokens.space6),
                child: Text(
                  'No background tasks running.',
                  textAlign: TextAlign.center,
                  style: ShelfdTypography.sans(14, color: c.mutedInk),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: activity.jobs.length,
                  separatorBuilder: (_, _) => Divider(color: c.subtleBorder),
                  itemBuilder: (_, i) {
                    final job = activity.jobs[i];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        job.title.isNotEmpty ? job.title : job.kind,
                        style: ShelfdTypography.sans(14, color: c.ink),
                      ),
                      subtitle: Text(
                        job.error ?? job.message ?? job.status,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ShelfdTypography.sans(12, color: c.mutedInk),
                      ),
                      trailing: job.isActive
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: c.accentPrimary,
                              ),
                            )
                          : IconButton(
                              tooltip: 'Dismiss task',
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () => ref
                                  .read(activityControllerProvider.notifier)
                                  .dismissJob(job.id),
                            ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
