import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/chat_api_service.dart';
import '../data/it_helpdesk_agent_response.dart';

class ItHelpdeskAgentScreen extends ConsumerStatefulWidget {
  const ItHelpdeskAgentScreen({super.key});

  @override
  ConsumerState<ItHelpdeskAgentScreen> createState() =>
      _ItHelpdeskAgentScreenState();
}

class _ItHelpdeskAgentScreenState
    extends ConsumerState<ItHelpdeskAgentScreen> {
  final TextEditingController _questionController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  bool _isLoading = false;
  String? _question;
  String? _error;
  ItHelpdeskAgentResponse? _response;

  @override
  void dispose() {
    _questionController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final question = _questionController.text.trim();
    if (question.isEmpty || _isLoading) return;
    setState(() {
      _isLoading = true;
      _question = question;
      _response = null;
      _error = null;
    });
    try {
      final response =
          await ref.read(chatApiServiceProvider).askItHelpdeskAgent(question);
      if (!mounted) return;
      setState(() {
        _response = response;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst(RegExp(r'^ApiException: '), '');
        _isLoading = false;
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('סוכן תמיכת IT'),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(16),
                  children: [
                    Card(
                      color: colors.primaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.menu_book_outlined,
                              color: colors.onPrimaryContainer,
                              size: 26,
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Text(
                                'תארו את התקלה, הודעת השגיאה והמכשיר או המערכת '
                                'שבהם היא מופיעה. הסוכן מחפש בקריאות IT שטופלו '
                                'ובנהלים המאושרים ומציע צעדי בדיקה. בדקו את '
                                'ההמלצות לפני ביצוע שינוי; הסוכן אינו משנה '
                                'מערכות.',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_question != null) ...[
                      const SizedBox(height: 12),
                      _MessageCard(
                        title: 'תיאור התקלה',
                        child: SelectableText(_question!),
                      ),
                    ],
                    if (_isLoading) ...[
                      const SizedBox(height: 20),
                      const Center(child: CircularProgressIndicator()),
                      const SizedBox(height: 8),
                      const Text(
                        'מחפש במקורות IT ומכין תשובה…',
                        textAlign: TextAlign.center,
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      _MessageCard(
                        title: 'לא ניתן לקבל תשובה',
                        child: Text(
                          _error!,
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    ],
                    if (_response != null) ...[
                      const SizedBox(height: 12),
                      _MessageCard(
                        title: 'המלצות',
                        child: SelectableText(_response!.answer),
                      ),
                      if (_response!.relevantSources.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        _MessageCard(
                          title: 'מקורות שנבדקו',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: _response!.relevantSources
                                .map(_buildSource)
                                .toList(growable: false),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              _buildInput(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSource(ItHelpdeskAgentSource source) {
    final label = source.type == 'ticket' && source.id != null
        ? 'קריאה #${source.id} — ${source.title}'
        : source.name;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.source_outlined, size: 18),
          const SizedBox(width: 8),
          Expanded(child: SelectableText(label)),
        ],
      ),
    );
  }

  Widget _buildInput(BuildContext context) {
    return Material(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _questionController,
                minLines: 1,
                maxLines: 5,
                maxLength: 1000,
                enabled: !_isLoading,
                textInputAction: TextInputAction.newline,
                decoration: const InputDecoration(
                  hintText: 'תארו את התקלה או הדביקו הודעת שגיאה',
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: 'חיפוש פתרון',
              onPressed: _isLoading ? null : _ask,
              icon: _isLoading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
            ),
          ],
        ),
      ),
    );
  }
}

class _MessageCard extends StatelessWidget {
  final String title;
  final Widget child;

  const _MessageCard({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}
