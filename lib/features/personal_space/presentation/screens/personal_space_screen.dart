import 'package:flutter/material.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/features/home/presentation/screens/member_my_prayer_screen.dart';
import 'package:grace_note/features/personal_devotion/presentation/screens/personal_devotion_screen.dart';

/// Personal tools are available independently of church workspaces.
class PersonalSpaceScreen extends StatelessWidget {
  const PersonalSpaceScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: AppTheme.background,
        appBar: AppBar(
          title: const Text('나의 공간'),
          bottom: const TabBar(
            labelColor: AppTheme.brandInk,
            unselectedLabelColor: AppTheme.textSub,
            indicatorColor: AppTheme.actionPrimary,
            indicatorSize: TabBarIndicatorSize.label,
            tabs: [Tab(text: '기도 히스토리'), Tab(text: '개인 기록')],
          ),
        ),
        body: const TabBarView(children: [
          MemberMyPrayerScreen(embedded: true),
          PersonalDevotionScreen(embedded: true),
        ]),
      ),
    );
  }
}
