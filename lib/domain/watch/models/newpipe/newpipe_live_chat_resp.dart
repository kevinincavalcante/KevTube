/// One page of live-chat polling results (SmartTube/MediaServiceCore V2).
class LiveChatPage {
  final List<LiveChatMessage> messages;
  final List<String> removals;
  final String? nextKey;
  final int waitMs;

  const LiveChatPage({
    required this.messages,
    required this.removals,
    this.nextKey,
    this.waitMs = 1000,
  });

  factory LiveChatPage.fromJson(Map<String, dynamic> json) => LiveChatPage(
        messages: ((json['messages'] as List<dynamic>?) ?? [])
            .map((e) => LiveChatMessage.fromJson(e as Map<String, dynamic>))
            .toList(),
        removals: ((json['removals'] as List<dynamic>?) ?? [])
            .map((e) => e.toString())
            .toList(),
        nextKey: json['nextKey'] as String?,
        waitMs: (json['waitMs'] as num?)?.toInt() ?? 1000,
      );
}

class LiveChatMessage {
  final String? id;
  final String? author;
  final String? text;
  final String? photo;
  final int? timestampUs;
  final String? kind;
  final String? authorId;

  const LiveChatMessage({
    this.id,
    this.author,
    this.text,
    this.photo,
    this.timestampUs,
    this.kind,
    this.authorId,
  });

  factory LiveChatMessage.fromJson(Map<String, dynamic> json) =>
      LiveChatMessage(
        id: json['id'] as String?,
        author: json['author'] as String?,
        text: json['text'] as String?,
        photo: json['photo'] as String?,
        timestampUs: (json['timestampUs'] as num?)?.toInt(),
        kind: json['kind'] as String?,
        authorId: json['authorId'] as String?,
      );
}
