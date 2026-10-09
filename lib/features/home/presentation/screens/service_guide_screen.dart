import 'package:flutter/material.dart';
import 'package:grace_note/core/theme/app_theme.dart';

class ServiceGuideScreen extends StatefulWidget {
  const ServiceGuideScreen({super.key});

  @override
  State<ServiceGuideScreen> createState() => _ServiceGuideScreenState();
}

class _ServiceGuideScreenState extends State<ServiceGuideScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.secondaryBackground,
      appBar: AppBar(
        title: const Text('서비스 가이드'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          onPressed: () => Navigator.pop(context),
          tooltip: '뒤로',
        ),
        bottom: TabBar(
          controller: _tabController,
          labelColor: AppTheme.actionPrimary,
          unselectedLabelColor: AppTheme.textSub,
          indicatorColor: AppTheme.brandSolid,
          indicatorWeight: 3,
          labelStyle: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 14,
            fontFamily: 'Pretendard',
          ),
          unselectedLabelStyle: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            fontFamily: 'Pretendard',
          ),
          tabs: const [
            Tab(text: '사용 가이드'),
            Tab(text: '자주 묻는 질문'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildUsageGuideTab(),
          _buildFAQTab(),
        ],
      ),
    );
  }

  Widget _buildUsageGuideTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
      physics: const BouncingScrollPhysics(),
      children: [
        _buildIntroCard(),
        const SizedBox(height: 24),
        _buildSectionHeader('역할별 길찾기'),
        for (final role in _guideRoles) _buildRoleCard(role),
        const SizedBox(height: 8),
        const Text(
          '해결되지 않으면 더보기의 [1:1 문의하기]에서 알려주세요.',
          style: TextStyle(
            color: AppTheme.textSub,
            fontSize: 13,
            height: 1.5,
            fontFamily: 'Pretendard',
          ),
        ),
      ],
    );
  }

  Widget _buildIntroCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.brandWeak,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.explore_outlined,
              color: AppTheme.actionPrimary,
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '필요한 화면을 빠르게 찾아보세요',
                  style: TextStyle(
                    color: AppTheme.textMain,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    height: 1.35,
                    fontFamily: 'Pretendard',
                  ),
                ),
                SizedBox(height: 5),
                Text(
                  '성도 · 조장 · 관리자별로 자주 쓰는 메뉴를 모았어요.',
                  style: TextStyle(
                    color: AppTheme.textSub,
                    fontSize: 13,
                    height: 1.5,
                    fontFamily: 'Pretendard',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 12),
      child: Text(
        title,
        style: const TextStyle(
          color: AppTheme.textSub,
          fontSize: 13,
          fontWeight: FontWeight.w800,
          fontFamily: 'Pretendard',
        ),
      ),
    );
  }

  Widget _buildRoleCard(_GuideRole role) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: PageStorageKey<String>('guide-${role.title}'),
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: role.iconSurface,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(role.icon, color: role.iconColor, size: 21),
          ),
          title: Text(
            role.title,
            style: const TextStyle(
              color: AppTheme.textMain,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              fontFamily: 'Pretendard',
            ),
          ),
          subtitle: Text(
            role.summary,
            style: const TextStyle(
              color: AppTheme.textSub,
              fontSize: 12,
              height: 1.4,
              fontFamily: 'Pretendard',
            ),
          ),
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          // Keep expanded guide content aligned with the title text after the
          // leading icon and its gap.
          childrenPadding: const EdgeInsets.fromLTRB(72, 0, 16, 16),
          iconColor: AppTheme.actionPrimary,
          collapsedIconColor: AppTheme.textSub,
          shape: const RoundedRectangleBorder(side: BorderSide.none),
          children: [
            Divider(height: 1, color: AppTheme.border.withValues(alpha: 0.7)),
            const SizedBox(height: 12),
            for (var i = 0; i < role.steps.length; i++) ...[
              _buildGuideStep(role.steps[i]),
              if (i < role.steps.length - 1)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Divider(
                    height: 1,
                    color: AppTheme.border.withValues(alpha: 0.7),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGuideStep(_GuideStep step) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: AppTheme.brandWeak,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            step.location,
            style: const TextStyle(
              color: AppTheme.brandInk,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              height: 1.35,
              fontFamily: 'Pretendard',
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          step.title,
          style: const TextStyle(
            color: AppTheme.textMain,
            fontSize: 14,
            fontWeight: FontWeight.w800,
            fontFamily: 'Pretendard',
          ),
        ),
        const SizedBox(height: 4),
        Text(
          step.description,
          style: const TextStyle(
            color: AppTheme.textSub,
            fontSize: 13,
            height: 1.55,
            fontFamily: 'Pretendard',
          ),
        ),
      ],
    );
  }

  Widget _buildFAQTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
      physics: const BouncingScrollPhysics(),
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 16),
          child: Text(
            '질문을 누르면 답을 볼 수 있어요.',
            style: TextStyle(
              color: AppTheme.textSub,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              fontFamily: 'Pretendard',
            ),
          ),
        ),
        for (final item in _guideFAQs) _buildFAQItem(item),
      ],
    );
  }

  Widget _buildFAQItem(_GuideFAQ item) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          title: Text(
            item.question,
            style: const TextStyle(
              color: AppTheme.textMain,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              height: 1.4,
              fontFamily: 'Pretendard',
            ),
          ),
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          iconColor: AppTheme.actionPrimary,
          collapsedIconColor: AppTheme.textSub,
          shape: const RoundedRectangleBorder(side: BorderSide.none),
          children: [
            Divider(height: 1, color: AppTheme.border.withValues(alpha: 0.7)),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                item.answer,
                style: const TextStyle(
                  color: AppTheme.textSub,
                  fontSize: 13,
                  height: 1.6,
                  fontFamily: 'Pretendard',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GuideRole {
  const _GuideRole({
    required this.title,
    required this.summary,
    required this.icon,
    required this.iconColor,
    required this.iconSurface,
    required this.steps,
  });

  final String title;
  final String summary;
  final IconData icon;
  final Color iconColor;
  final Color iconSurface;
  final List<_GuideStep> steps;
}

class _GuideStep {
  const _GuideStep({
    required this.location,
    required this.title,
    required this.description,
  });

  final String location;
  final String title;
  final String description;
}

class _GuideFAQ {
  const _GuideFAQ({required this.question, required this.answer});

  final String question;
  final String answer;
}

const _guideRoles = <_GuideRole>[
  _GuideRole(
    title: '성도님',
    summary: '개인 기록 · 기도 히스토리 · 소속 조 기도소식',
    icon: Icons.person_outline_rounded,
    iconColor: AppTheme.chartAccent,
    iconSurface: AppTheme.completionSurface,
    steps: [
      _GuideStep(
        location: '나의 공간 → 개인 기록',
        title: '기도와 예배 작성',
        description: '나만 볼 수 있는 기도와 예배 기록을 작성하고 보관해요.',
      ),
      _GuideStep(
        location: '나의 공간 → 기도 히스토리',
        title: '내 기도 이력 돌아보기',
        description: '조장이 공동체에 등록한 내 기도제목을 주차별로 돌아봐요.',
      ),
      _GuideStep(
        location: '기도소식',
        title: '소속 조 기도 나눔 보기',
        description:
            '해당 주차에 내가 속한 조의 공개 기도소식을 확인해요. 소속 조가 없으면 나의 공간에서 개인 기록을 이어갈 수 있어요.',
      ),
    ],
  ),
  _GuideRole(
    title: '조장님',
    summary: '조 업무공간 · 주간 기록 · 합조 · 출석',
    icon: Icons.groups_outlined,
    iconColor: AppTheme.brandSolid,
    iconSurface: AppTheme.brandWeak,
    steps: [
      _GuideStep(
        location: '더보기 → 프로필 카드 → 공간 선택',
        title: '맡은 조 업무공간 열기',
        description: '공간 선택에서 맡은 조를 고르면 해당 조 업무 화면으로 이동해요.',
      ),
      _GuideStep(
        location: '기록',
        title: '선택한 주의 출석과 기도 기록',
        description: '화면에 표시된 주차를 확인하고 출석과 조원의 기도제목을 기록해요.',
      ),
      _GuideStep(
        location: '기록 → 다른 조 함께 기록',
        title: '같은 부서 조와 함께 기록',
        description:
            '조장이 없는 같은 부서 조를 골라 해당 주차의 출석과 기도제목을 함께 기록해요. 상대 조장도 내용을 확인하고 수정할 수 있어요. 시작 전에 주차와 조를 확인해 주세요.',
      ),
      _GuideStep(
        location: '기도소식 · 출석',
        title: '공개 기도와 출석 현황 확인',
        description: '기도소식은 권한이 있는 부서의 공개 기도, 출석은 맡은 조의 현황을 보여줘요.',
      ),
    ],
  ),
  _GuideRole(
    title: '관리자님',
    summary: '구성원 · 부서 편성 · 출석 현황',
    icon: Icons.admin_panel_settings_outlined,
    iconColor: AppTheme.brandInk,
    iconSurface: AppTheme.brandWeak,
    steps: [
      _GuideStep(
        location: '구성원',
        title: '담당 범위의 성도와 편성 관리',
        description: '관리 권한이 있는 교회 또는 부서의 구성원과 소속을 확인해요.',
      ),
      _GuideStep(
        location: '기도소식',
        title: '부서의 공개 기도 확인',
        description: '관리 권한이 있는 부서의 공개 기도소식을 확인해요.',
      ),
      _GuideStep(
        location: '출석',
        title: '부서 출석 현황 확인',
        description: '관리 대상 부서의 주간 출석 현황과 기록을 확인해요.',
      ),
    ],
  ),
];

const _guideFAQs = <_GuideFAQ>[
  _GuideFAQ(
    question: '개인 기록과 기도 히스토리는 무엇이 다른가요?',
    answer:
        '개인기록에는 내가 작성한 기도와 예배 기록을 남겨요. 기도 히스토리에는 조장이 공동체에서 기록한 내 기도 이력이 모여요.',
  ),
  _GuideFAQ(
    question: '조장이나 관리자가 내 개인 기록을 볼 수 있나요?',
    answer: '아니요. 나의 공간에 작성한 개인 기록은 본인 계정에서만 볼 수 있어요. 공동체 기도소식과는 별도로 보관돼요.',
  ),
  _GuideFAQ(
    question: '다른 조의 기도소식은 왜 보이지 않나요?',
    answer:
        '성도는 해당 주차에 소속된 조의 공개 기도소식만 볼 수 있어요. 조장과 관리자는 권한이 있는 부서의 공개 기도소식을 볼 수 있어요. 해당 주차에 소속이 없으면 다른 조의 글이 대신 표시되지 않아요.',
  ),
  _GuideFAQ(
    question: '합조할 조를 어떻게 고르나요?',
    answer:
        '더보기의 프로필 카드에서 조장 업무공간을 고른 뒤, [기록] 화면에서 [다른 조 함께 기록]을 누르세요. 선택한 주차에 같은 부서에 있는 조를 고르면 되고, 원래 조장도 기록을 확인하고 수정할 수 있어요.',
  ),
  _GuideFAQ(
    question: '시작한 합조의 상대 조를 바꾸거나 해제할 수 있나요?',
    answer:
        '현재는 이미 시작한 합조의 상대 조 변경이나 해제를 지원하지 않아요. 합조를 시작하기 전에 주차와 조를 확인해 주세요.',
  ),
  _GuideFAQ(
    question: '보관하거나 중보기도한 소식은 어디서 보나요?',
    answer:
        '더보기의 [즐겨찾기]에서 [저장된 기도제목]을 여세요. [내가 보관한 소식]과 [중보기도 소식] 탭에서 각각 볼 수 있어요.',
  ),
  _GuideFAQ(
    question: '가입이나 소속 정보가 맞지 않아요.',
    answer:
        '가입할 때 이름과 휴대폰 번호를 정확히 입력했는지 확인해 주세요. 그래도 다르면 교회 관리자에게 명단의 이름·연락처와 소속을 확인해 달라고 요청하세요.',
  ),
  _GuideFAQ(
    question: '개인 공간과 조장 업무공간은 어떻게 바꾸나요?',
    answer:
        '조장·관리자는 더보기 화면 위쪽의 프로필 카드를 눌러 [공간 선택]에서 업무공간을 바꿀 수 있어요. [나의 공간]에서는 개인 기도와 예배 기록을 이용하고, 과거 업무공간은 이전 주차를 확인하거나 고칠 때 선택하세요.',
  ),
  _GuideFAQ(
    question: '기도 기록을 다듬는 AI 말투는 어디서 바꾸나요?',
    answer:
        '조장 업무공간의 [더보기] → [설정] → [AI 스타일 설정]에서 바꿀 수 있어요. AI가 다듬은 내용은 저장하기 전에 직접 확인하고 수정할 수 있어요.',
  ),
];
