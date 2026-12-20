import 'dart:async';

import 'package:flutter/material.dart';

import '../models/app_notification.dart';
import '../services/supabase_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_ui.dart';
import 'delivery_details_screen.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  static const String routeName = '/notifications';

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final _supabaseService = SupabaseService();

  List<AppNotification> _notifications = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final notifications = await _supabaseService.getNotifications();
      if (!mounted) return;
      setState(() {
        _notifications = notifications;
        _error = null;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _isLoading = false;
      });
    }
  }

  Future<void> _markAllRead() async {
    try {
      await _supabaseService.markAllNotificationsRead();
      if (!mounted) return;
      await _load();
    } catch (e) {
      if (!mounted) return;
      showAppSnack(context, 'Could not mark all as read: $e', error: true);
    }
  }

  Future<void> _open(AppNotification notification) async {
    if (notification.isUnread) {
      setState(() {
        _notifications = [
          for (final item in _notifications)
            if (item.id == notification.id)
              AppNotification(
                id: item.id,
                title: item.title,
                body: item.body,
                type: item.type,
                deliveryId: item.deliveryId,
                tripId: item.tripId,
                createdAt: item.createdAt,
                readAt: DateTime.now(),
              )
            else
              item,
        ];
      });
      unawaited(_supabaseService.markNotificationRead(notification.id));
    }

    final deliveryId = notification.deliveryId;
    if (deliveryId == null || !mounted) return;

    await Navigator.pushNamed(
      context,
      DeliveryDetailsScreen.routeName,
      arguments: {'id': deliveryId},
    );
  }

  int get _unreadCount => _notifications.where((n) => n.isUnread).length;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          if (_unreadCount > 0)
            TextButton.icon(
              onPressed: _markAllRead,
              icon: const Icon(Icons.done_all_rounded, size: 18),
              label: const Text('Read all'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        color: AppColors.brand,
        backgroundColor: AppColors.surfaceHigh,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return _Scrollable(
        child: EmptyState(
          icon: Icons.cloud_off_rounded,
          title: 'Couldn\'t load notifications',
          message: 'Check your connection and try again.',
          action: OutlinedButton.icon(
            onPressed: () {
              setState(() => _isLoading = true);
              _load();
            },
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Try again'),
          ),
        ),
      );
    }

    if (_notifications.isEmpty) {
      return const _Scrollable(
        child: EmptyState(
          icon: Icons.notifications_none_rounded,
          title: 'You\'re all caught up',
        ),
      );
    }

    final unread = _notifications.where((n) => n.isUnread).toList();
    final read = _notifications.where((n) => !n.isUnread).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        if (unread.isNotEmpty) ...[
          SectionLabel('New · ${unread.length}'),
          for (final n in unread) _NotificationTile(n, onTap: () => _open(n)),
          const SizedBox(height: 12),
        ],
        if (read.isNotEmpty) ...[
          const SectionLabel('Earlier'),
          for (final n in read) _NotificationTile(n, onTap: () => _open(n)),
        ],
      ],
    );
  }
}

class _Scrollable extends StatelessWidget {
  final Widget child;

  const _Scrollable({required this.child});

  @override
  Widget build(BuildContext context) {
    // Pull-to-refresh needs a scrollable even when there is nothing to list.
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: child),
        ),
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  final AppNotification notification;
  final VoidCallback onTap;

  const _NotificationTile(this.notification, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final unread = notification.isUnread;
    final accent = notification.color;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        onTap: onTap,
        padding: const EdgeInsets.all(14),
        color: unread ? AppColors.surfaceHigh : AppColors.surface,
        borderColor: unread ? accent.withValues(alpha: 0.35) : null,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconBubble(icon: notification.icon, color: accent, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          notification.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.text,
                            fontSize: 15,
                            fontWeight: unread
                                ? FontWeight.w800
                                : FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        notification.relativeTime,
                        style: const TextStyle(
                          color: AppColors.textFaint,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  if (notification.body.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      notification.body,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 13.5,
                        height: 1.4,
                      ),
                    ),
                  ],
                  if (notification.deliveryId != null) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'View delivery',
                      style: TextStyle(
                        color: AppColors.brandLight,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (unread) ...[
              const SizedBox(width: 8),
              Container(
                margin: const EdgeInsets.only(top: 6),
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
