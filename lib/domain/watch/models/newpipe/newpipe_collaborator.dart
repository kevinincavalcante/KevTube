/// A collaborating channel on a multi-channel YouTube video (e.g. music
/// releases published under two artist profiles).
class NewPipeCollaborator {
  const NewPipeCollaborator({
    required this.id,
    required this.name,
    this.avatarUrl,
    this.subtitle,
    this.verified = false,
  });

  final String id;
  final String name;
  final String? avatarUrl;
  final String? subtitle;
  final bool verified;

  factory NewPipeCollaborator.fromJson(Map<String, dynamic> json) =>
      NewPipeCollaborator(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        avatarUrl: json['avatarUrl'] as String?,
        subtitle: json['subtitle'] as String?,
        verified: (json['verified'] as bool?) ?? false,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'avatarUrl': avatarUrl,
        'subtitle': subtitle,
        'verified': verified,
      };
}
