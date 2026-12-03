// 展示聊天搜索分组、结果及提示。 / Display chat search groups, results and tips.

import 'package:citizen_system/theme.dart';

import 'package:flutter/material.dart';
import 'package:language/language.dart';

// 按分区展示聊天搜索结果及提示。 / Display chat search results and prompts by subdivision.

class ChatSearchItem {
  const ChatSearchItem({
    required this.key,
    required this.leading,
    required this.title,
    required this.onTap,
    this.subtitle,
  });

  final Key key;
  final Widget leading;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
}

class ChatSearchSection {
  const ChatSearchSection({required this.title, required this.items});

  final String title;
  final List<ChatSearchItem> items;
}

/// 可复用的本地搜索页面；宿主注入已授权的数据和导航。 / Reusable local search screen; hosts inject authorized data and navigation.
class ChatSearchView extends StatelessWidget {
  const ChatSearchView({
    super.key,
    required this.controller,
    required this.query,
    required this.onQueryChanged,
    required this.onClear,
    required this.sections,
    this.loading = false,
    this.searching = false,
    this.error,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onClear;
  final List<ChatSearchSection> sections;
  final bool loading;
  final bool searching;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final hasQuery = query.isNotEmpty;
    final noHit =
        hasQuery && sections.every((section) => section.items.isEmpty);
    return Scaffold(
      backgroundColor: AppTheme.scaffoldBg,
      appBar: AppBar(
        title: Text(MaterialLocalizations.of(context).searchFieldLabel),
        actions: [
          if (hasQuery)
            TextButton(
              onPressed: onClear,
              child: Text(Language.of(context).uiClear),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              key: const ValueKey('chat-search-input'),
              controller: controller,
              autofocus: true,
              onChanged: onQueryChanged,
              decoration: InputDecoration(
                hintText: Language.of(
                  context,
                ).uiSearchConversationsContactsChat,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: AppLayout.scaled(context, 20),
                ),
              ),
            ),
          ),
          if (loading || searching)
            LinearProgressIndicator(
              key: const ValueKey('chat-search-progress'),
              minHeight: AppLayout.scaled(context, 2),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(error!, style: TextStyle(color: AppTheme.danger)),
            ),
          Expanded(
            child: !hasQuery
                ? _SearchHint()
                : (loading || searching) && noHit
                ? Center(
                    child: Text(
                      Language.of(context).uiSearchingLocalContent,
                    ),
                  )
                : noHit
                ? Center(
                    child: Text(
                      Language.of(context).uiNoRelevantContentFound,
                    ),
                  )
                : ListView(
                    padding: EdgeInsets.only(
                      bottom: AppLayout.scaled(context, 24),
                    ),
                    children: [
                      for (final section in sections)
                        if (section.items.isNotEmpty) ...[
                          _SectionHeader(title: section.title),
                          for (final item in section.items)
                            ListTile(
                              key: item.key,
                              leading: item.leading,
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: item.subtitle == null
                                  ? null
                                  : Text(
                                      item.subtitle!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                              onTap: item.onTap,
                            ),
                        ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        title,
        style: TextStyle(
          color: AppTheme.textTertiary,
          fontSize: AppLayout.scaled(context, 12),
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SearchHint extends StatelessWidget {
  const _SearchHint();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: AppLayout.scaled(context, 32),
        ),
        child: Text(
          Language.of(context).uiEnterKeywordsToSearch,
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.textTertiary),
        ),
      ),
    );
  }
}
