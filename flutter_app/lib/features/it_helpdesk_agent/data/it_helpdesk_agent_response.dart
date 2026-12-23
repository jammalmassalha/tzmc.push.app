class ItHelpdeskAgentSource {
  final String type;
  final int? id;
  final String name;
  final String title;

  const ItHelpdeskAgentSource({
    required this.type,
    required this.id,
    required this.name,
    required this.title,
  });

  factory ItHelpdeskAgentSource.fromJson(Map<String, dynamic> json) {
    final rawId = json['id'];
    return ItHelpdeskAgentSource(
      type: json['type']?.toString() ?? 'document',
      id: rawId is num ? rawId.toInt() : int.tryParse(rawId?.toString() ?? ''),
      name: json['name']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
    );
  }
}

class ItHelpdeskAgentResponse {
  final String answer;
  final List<ItHelpdeskAgentSource> relevantSources;

  const ItHelpdeskAgentResponse({
    required this.answer,
    required this.relevantSources,
  });

  factory ItHelpdeskAgentResponse.fromJson(Map<String, dynamic> json) {
    final sources = json['relevantSources'] as List? ?? const [];
    return ItHelpdeskAgentResponse(
      answer: json['answer']?.toString() ?? '',
      relevantSources: sources
          .whereType<Map>()
          .map(
            (source) => ItHelpdeskAgentSource.fromJson(
              source.map((key, value) => MapEntry(key.toString(), value)),
            ),
          )
          .toList(growable: false),
    );
  }
}
