import 'package:flutter/material.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/groo_avatar.dart';

/// Shared record surface for own-group and delegated weekly records.
class PrayerRecordCard extends StatelessWidget {
  const PrayerRecordCard(
      {super.key,
      required this.name,
      required this.isPresent,
      required this.controller,
      this.focusNode,
      this.readOnly = false,
      this.onChanged,
      this.trailing,
      this.nameBadge,
      this.statusControl,
      this.footer,
      this.inputKey,
      this.avatarUrl});
  final String name;
  final bool isPresent;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool readOnly;
  final ValueChanged<String>? onChanged;
  final Widget? trailing, nameBadge, statusControl, footer;
  final Key? inputKey;
  final String? avatarUrl;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ListTile(
            contentPadding: const EdgeInsets.fromLTRB(16, 16, 8, 4),
            leading: GrooAvatar(
                imageUrl: avatarUrl,
                radius: 20,
                backgroundColor: isPresent
                    ? AppTheme.completionSurface
                    : AppTheme.selectionSurface),
            title: Row(children: [
              Expanded(
                  child: Text(name,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.textMain))),
              if (nameBadge != null) nameBadge!
            ]),
            subtitle: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Align(
                    alignment: Alignment.centerLeft,
                    child: statusControl ??
                        Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                                color: isPresent
                                    ? AppTheme.completionSurface
                                    : AppTheme.selectionSurface,
                                borderRadius: BorderRadius.circular(6)),
                            child: Text(isPresent ? '참석' : '미참석',
                                style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: isPresent
                                        ? AppTheme.chartAccent
                                        : AppTheme.textMain))))),
            trailing: trailing,
          ),
          const SizedBox(height: 8),
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(children: [
                TextField(
                    key: inputKey,
                    controller: controller,
                    focusNode: focusNode,
                    canRequestFocus: !readOnly,
                    readOnly: readOnly,
                    onChanged: onChanged,
                    onTapOutside: (_) =>
                        FocusManager.instance.primaryFocus?.unfocus(),
                    minLines: 2,
                    maxLines: null,
                    style: TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        color: readOnly
                            ? AppTheme.textSub
                            : const Color(0xFF475569)),
                    decoration: InputDecoration(
                        filled: true,
                        fillColor: AppTheme.secondaryBackground,
                        hintText: isPresent ? '기도제목 입력' : '미참석자 기도제목',
                        hintStyle: const TextStyle(
                            color: Color(0xFF94A3B8), fontSize: 13),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none),
                        enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none),
                        focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none))),
                if (footer != null) footer!,
              ])),
        ]),
      );
}
