import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:image_picker/image_picker.dart';
import '../../../../core/utils/snack_bar_util.dart';
import 'package:grace_note/core/widgets/shadcn_spinner.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/core/widgets/groo_avatar.dart';
import 'package:intl/intl.dart';
import 'package:grace_note/core/services/inquiry_image_upload.dart';

class ProfileScreen extends ConsumerStatefulWidget {
  const ProfileScreen({super.key});

  @override
  ConsumerState<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends ConsumerState<ProfileScreen> {
  bool _isLoading = false;
  final _picker = ImagePicker();

  Future<void> _pickAndUploadImage() async {
    final profile = ref.read(userProfileProvider).value;
    if (profile == null ||
        _isLoading ||
        Supabase.instance.client.auth.currentUser?.id != profile.id) return;
    bool canContinue() =>
        mounted && Supabase.instance.client.auth.currentUser?.id == profile.id;

    setState(() => _isLoading = true);
    try {
      final image = await _picker.pickImage(
        source: ImageSource.gallery,
        requestFullMetadata: false,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 75,
      );

      if (image == null || !mounted) return;

      ensureMediaOperationCurrent(canContinue);
      final bytes = await image.readAsBytes();
      ensureMediaOperationCurrent(canContinue);

      // Handle file extension and MIME type correctly for Web/Mobile
      String? mimeType = image.mimeType;
      String fileExt = 'jpg'; // Default extension

      if (mimeType != null && mimeType.contains('/')) {
        fileExt = mimeType.split('/').last;
      } else {
        // Fallback for cases where mimeType is null (e.g. some web platforms)
        final path = image.path.toLowerCase();
        if (path.contains('.png')) {
          fileExt = 'png';
          mimeType = 'image/png';
        } else if (path.contains('.gif')) {
          fileExt = 'gif';
          mimeType = 'image/gif';
        } else if (path.contains('.heic')) {
          fileExt = 'heic';
          mimeType = 'image/heic';
        } else {
          fileExt = 'jpg';
          mimeType = 'image/jpeg';
        }
      }

      final fileName =
          '${profile.id}_${DateTime.now().millisecondsSinceEpoch}.$fileExt';
      const bucketName = 'avatars';

      // 1. Upload to Storage using bytes
      await Supabase.instance.client.storage
          .from(bucketName)
          .uploadBinary(fileName, bytes,
              fileOptions: FileOptions(
                contentType: mimeType,
                cacheControl: '0',
                upsert: false,
              ));

      ensureMediaOperationCurrent(canContinue);
      // 2. Get Public URL
      final imageUrl = Supabase.instance.client.storage
          .from(bucketName)
          .getPublicUrl(fileName);

      // 3. Update Profile Table
      await Supabase.instance.client
          .from('profiles')
          .update({'avatar_url': imageUrl}).eq('id', profile.id);

      if (canContinue()) {
        ref.invalidate(userProfileProvider);
        SnackBarUtil.showSnackBar(context, message: '프로필 사진이 업데이트되었습니다.');
      }
    } catch (e) {
      if (mounted) {
        SnackBarUtil.showSnackBar(
          context,
          message: '업로드에 실패했습니다.',
          isError: true,
          technicalDetails: e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _changePassword() async {
    final email = Supabase.instance.client.auth.currentUser?.email;
    if (email == null) return;

    setState(() => _isLoading = true);
    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(email);
      if (mounted) {
        showAppDialog(
          context: context,
          builder: (context) => AppAlertDialog(
            title: const Text('비밀번호 재설정'),
            content: Text('$email 주소로 비밀번호 재설정 링크를 보냈습니다. 이메일을 확인해 주세요.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('확인')),
            ],
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        SnackBarUtil.showSnackBar(
          context,
          message: '요청에 실패했습니다.',
          isError: true,
          technicalDetails: e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(userProfileProvider);

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('개인정보 관리',
            style: TextStyle(
                fontWeight: FontWeight.w800,
                color: AppTheme.textMain,
                fontSize: 17,
                fontFamily: 'Pretendard',
                letterSpacing: -0.5)),
        centerTitle: true,
        backgroundColor: Colors.white,
        elevation: 0,
        shape:
            const Border(bottom: BorderSide(color: AppTheme.border, width: 1)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new,
              color: AppTheme.textMain, size: 20),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: profileAsync.when(
        data: (profile) {
          if (profile == null)
            return const Center(child: Text('프로필 정보를 불러올 수 없습니다.'));

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                _buildAvatarSection(profile),
                const SizedBox(height: 40),
                _buildInfoSection(profile),
                const SizedBox(height: 32),
                _buildAccountSection(),
              ],
            ),
          );
        },
        loading: () => Center(child: ShadcnSpinner()),
        error: (e, _) => Center(child: Text('오류 발생: $e')),
      ),
    );
  }

  Widget _buildAvatarSection(dynamic profile) {
    return Column(
      children: [
        Center(
          child: Stack(
            alignment: Alignment.bottomRight,
            children: [
              Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.brandInk.withOpacity(0.15),
                      blurRadius: 30,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.all(6.0),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(60),
                    child: _isLoading
                        ? Center(child: ShadcnSpinner())
                        : GrooAvatar(
                            imageUrl: profile.avatarUrl,
                            radius: 54,
                          ),
                  ),
                ),
              ),
              InkWell(
                onTap: _pickAndUploadImage,
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.brandInk,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.brandInk.withOpacity(0.3),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Icon(Icons.camera_alt_rounded,
                      color: Colors.white, size: 16),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 20),
          child: Text(
            '프로필 사진은 교회 구성원 화면에 표시되며 사진 URL을 아는 사람은 로그인 없이 볼 수 있어요. 공개해도 되는 사진만 올려 주세요.',
            textAlign: TextAlign.center,
            style:
                TextStyle(color: AppTheme.textSub, fontSize: 12, height: 1.5),
          ),
        ),
      ],
    );
  }

  Widget _buildInfoSection(dynamic profile) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 8, bottom: 12),
          child: Text('기본 정보',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: AppTheme.textSub)),
        ),
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: AppTheme.border, width: 1.0),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 24,
                  offset: const Offset(0, 8)),
            ],
          ),
          child: Column(
            children: [
              _buildInfoRow('이름', profile.fullName),
              Divider(height: 32, color: AppTheme.border.withOpacity(0.5)),
              _buildInfoRow('연락처', profile.phone ?? '등록된 번호 없음'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAccountSection() {
    final user = Supabase.instance.client.auth.currentUser;
    final String provider = user?.appMetadata['provider'] ?? 'email';
    final String providerName =
        provider == 'kakao' ? '카카오톡' : (provider == 'google' ? '구글' : '이메일');
    final String joinDate = user?.createdAt != null
        ? DateFormat('yyyy년 MM월 dd일').format(DateTime.parse(user!.createdAt))
        : '-';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 8, bottom: 12),
          child: Text('계정 정보',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: AppTheme.textSub)),
        ),
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: AppTheme.border, width: 1.0),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 24,
                  offset: const Offset(0, 8)),
            ],
          ),
          child: Column(
            children: [
              _buildInfoRow('로그인 방식', providerName),
              Divider(height: 32, color: AppTheme.border.withOpacity(0.5)),
              _buildInfoRow('이메일', user?.email ?? '연결된 이메일 없음'),
              Divider(height: 32, color: AppTheme.border.withOpacity(0.5)),
              _buildInfoRow('가입 일자', joinDate),
            ],
          ),
        ),
        const SizedBox(height: 32),
        const Padding(
          padding: EdgeInsets.only(left: 8, bottom: 12),
          child: Text('계정 관리',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  color: AppTheme.textSub)),
        ),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: AppTheme.border, width: 1.0),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 24,
                  offset: const Offset(0, 8)),
            ],
          ),
          child: ListTile(
            onTap: _changePassword,
            leading: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppTheme.brandInk.withOpacity(0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.lock_reset_rounded,
                  color: AppTheme.brandInk, size: 20),
            ),
            title: const Text('비밀번호 설정 변경',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Pretendard',
                    fontSize: 15)),
            subtitle: const Text('이메일로 재설정 링크를 받습니다.',
                style: TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSub,
                    fontFamily: 'Pretendard')),
            trailing: const Icon(Icons.arrow_forward_ios,
                size: 14, color: AppTheme.divider),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          ),
        ),
      ],
    );
  }

  Widget _buildInfoRow(String label, String value) {
    return ProfileInfoRow(label: label, value: value);
  }
}

class ProfileInfoRow extends StatelessWidget {
  const ProfileInfoRow({super.key, required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(
            flex: 2,
            child: Text(label,
                style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppTheme.textSub,
                    fontFamily: 'Pretendard',
                    fontSize: 14))),
        const SizedBox(width: 16),
        Expanded(
            flex: 5,
            child: Text(value,
                textAlign: TextAlign.end,
                style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textMain,
                    fontFamily: 'Pretendard',
                    fontSize: 15))),
      ],
    );
  }
}
