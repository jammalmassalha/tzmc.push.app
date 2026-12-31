/// Core domain models for the chat application.
///
/// These models mirror the TypeScript interfaces from the Angular frontend
/// defined in frontend/src/app/core/models/chat.models.ts
library;

import 'package:equatable/equatable.dart';

/// Resolves the correct chat room ID for a message, preventing self-chats.
/// 
/// This function implements bulletproof logic to determine which chat thread
/// a message belongs to:
/// - For group messages: returns the groupId
/// - For 1-on-1 sent messages (where currentUserId is the sender): returns the recipientId
/// - For 1-on-1 received messages (where currentUserId is the recipient): returns the senderId
/// 
/// Returns null if the message would create a self-chat (sender == recipient == currentUserId).
/// This prevents a user from ever opening a chat with themselves.
/// 
/// Example:
///   User A sends to User B:
///   - On A's device: senderId=A, recipientId=B → resolveChatRoomId returns B
///   - On B's device: senderId=A, recipientId=B → resolveChatRoomId returns A
String? resolveChatRoomId({
  required String? groupId,
  required String? senderId,
  required String? recipientId,
  required String currentUserId,
}) {
  // Group messages: use groupId as the chat room identifier
  if (groupId != null && groupId.isNotEmpty) {
    return normalizeChatId(groupId);
  }

  // Normalize for case-insensitive comparison
  final senderNorm = (senderId ?? '').trim().toLowerCase();
  final recipientNorm = (recipientId ?? '').trim().toLowerCase();
  final currentNorm = currentUserId.trim().toLowerCase();

  // Safety check: if sender and recipient are the same, this is invalid
  if (senderNorm.isEmpty || recipientNorm.isEmpty || currentNorm.isEmpty) {
    return null;
  }

  // Self-chat protection: if sender == recipient == current user, skip
  if (isSameUser(senderNorm, recipientNorm) && isSameUser(senderNorm, currentNorm)) {
    return null;
  }

  // Determine chat room based on message direction:
  // If I sent the message (sender == currentUser), the chat room is with the recipient
  if (isSameUser(senderNorm, currentNorm)) {
    return isSameUser(recipientNorm, currentNorm) ? null : recipientNorm;
  }

  // If I received the message (recipient == currentUser), the chat room is with the sender
  if (isSameUser(recipientNorm, currentNorm)) {
    return senderNorm;
  }

  // This shouldn't happen in normal operation (message not from/to current user)
  // but we prevent self-chats as a last resort
  return isSameUser(senderNorm, currentNorm) ? null : senderNorm;
}

String normalizeChatId(String chatId) => chatId.trim().toLowerCase();

class ShuttleShiftOption extends Equatable {
  final String label;
  final String submitValue;

  const ShuttleShiftOption({
    required this.label,
    required this.submitValue,
  });

  factory ShuttleShiftOption.fromJson(Map<String, dynamic> json) {
    return ShuttleShiftOption(
      label: json['label']?.toString() ?? '',
      submitValue: json['submitValue']?.toString() ?? '',
    );
  }

  @override
  List<Object?> get props => [label, submitValue];
}

/// Format-tolerant identity key for a user id / phone number, so `+972501234567`,
/// `972501234567` and `0501234567` compare equal. Non-numeric ids (group ids,
/// usernames) fall back to the lowercased, trimmed value.
String userIdentityKey(String? value) {
  final raw = (value ?? '').trim().toLowerCase();
  if (raw.isEmpty) return '';
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length >= 7 && RegExp(r'^[\d\s+\-().]+$').hasMatch(raw)) {
    return digits.length > 9 ? digits.substring(digits.length - 9) : digits;
  }
  return raw;
}

/// True when [a] and [b] identify the same user.
bool isSameUser(String? a, String? b) {
  final ka = userIdentityKey(a);
  return ka.isNotEmpty && ka == userIdentityKey(b);
}

/// Group type enumeration
enum GroupType { group, community }

/// Message delivery status
enum DeliveryStatus {
  pending,
  sent,
  queued,
  failed,
  delivered,
  read,
}

/// Receipt status of an outgoing message, derived from the lifecycle
/// timestamps (see [ChatMessage.receiptStatus]):
///   • sending   — not yet stored on the server (no tick / clock)
///   • sent      — stored on the server (single grey tick ✓)
///   • delivered — received on the recipient's device (double grey tick ✓✓)
///   • read      — read by the recipient (double blue tick ✓✓)
enum MessageReceiptStatus { sending, sent, delivered, read }

/// Message reaction
class MessageReaction extends Equatable {
  final String emoji;
  final String reactor;
  final String? reactorName;

  const MessageReaction({
    required this.emoji,
    required this.reactor,
    this.reactorName,
  });

  @override
  List<Object?> get props => [emoji, reactor, reactorName];

  factory MessageReaction.fromJson(Map<String, dynamic> json) {
    return MessageReaction(
      emoji: json['emoji'] as String? ?? '',
      reactor: json['reactor'] as String? ?? '',
      reactorName: json['reactorName'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'emoji': emoji,
        'reactor': reactor,
        if (reactorName != null) 'reactorName': reactorName,
      };
}

/// Contact model
class Contact extends Equatable {
  final String username;
  final String displayName;
  final String? info;
  final String? phone;
  final String? upic;
  final int? status;

  const Contact({
    required this.username,
    required this.displayName,
    this.info,
    this.phone,
    this.upic,
    this.status,
  });

  @override
  List<Object?> get props => [username, displayName, info, phone, upic, status];

  factory Contact.fromJson(Map<String, dynamic> json) {
    final fullName = (json['fullName'] ?? json['full_name'] ?? '').toString().trim();
    final displayNameRaw = (json['displayName'] ?? '').toString().trim();
    final exceptionName =
        (json['exceptionName'] ?? json['ExeptionName'] ?? '').toString().trim();
    final name = _parseNameAndInfo(
      fullName.isNotEmpty
          ? fullName
          : (displayNameRaw.isNotEmpty ? displayNameRaw : exceptionName),
    );

    int? status;
    final statusVal = json['status'] ?? json['accessStatus'] ?? json['userStatus'];
    if (statusVal is int) {
      status = statusVal;
    } else if (statusVal != null) {
      status = int.tryParse(statusVal.toString());
    }

    return Contact(
      username: (json['username'] ?? '').toString().trim(),
      displayName: name.name,
      info: name.info,
      phone: (json['phone'] ?? '').toString().trim().nullIfEmpty,
      upic: (json['upic'] ?? '').toString().trim().nullIfEmpty,
      status: status,
    );
  }

  Map<String, dynamic> toJson() => {
        'username': username,
        'displayName': displayName,
        if (info != null) 'info': info,
        if (phone != null) 'phone': phone,
        if (upic != null) 'upic': upic,
        if (status != null) 'status': status,
      };

  static ({String name, String? info}) _parseNameAndInfo(String value) {
    if (value.isEmpty) return (name: '', info: null);

    final infoParts = <String>[];
    final withoutParentheses = value.replaceAllMapped(
      RegExp(r'\(([^()]*)\)'),
      (match) {
        final group = match.group(1)?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
        if (group.isNotEmpty) infoParts.add(group);
        return ' ';
      },
    );

    final cleanedName = withoutParentheses.replaceAll(RegExp(r'\s+'), ' ').trim();
    final mergedInfo = infoParts.isNotEmpty ? infoParts.join(' | ') : null;
    return (name: cleanedName, info: mergedInfo);
  }
}

/// Community group configuration — mirrors Angular's CommunityGroupConfig.
///
/// Groups with no [staticMembers] (or an empty list) are open to all users.
/// Groups with a non-empty [staticMembers] list are restricted to those users.
/// [allowedWriters] are the users permitted to post messages to the group.
class CommunityGroupConfig {
  final String id;
  final String name;
  final List<String>? staticMembers;
  final List<String> allowedWriters;

  const CommunityGroupConfig({
    required this.id,
    required this.name,
    this.staticMembers,
    this.allowedWriters = const [],
  });

  factory CommunityGroupConfig.fromJson(Map<String, dynamic> json) {
    List<String> parseStringList(dynamic value) {
      if (value == null) return const [];
      if (value is List) {
        return value.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
      }
      return const [];
    }

    final parsed = parseStringList(json['staticMembers']);
    return CommunityGroupConfig(
      id: (json['id'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      staticMembers: parsed.isNotEmpty ? parsed : null,
      allowedWriters: parseStringList(json['allowedWriters']),
    );
  }
}

/// Chat group model
class ChatGroup extends Equatable {
  final String id;
  final String name;
  final List<String> members;
  final List<String>? admins;
  final String createdBy;
  final int updatedAt;
  final GroupType type;

  const ChatGroup({
    required this.id,
    required this.name,
    required this.members,
    this.admins,
    required this.createdBy,
    required this.updatedAt,
    required this.type,
  });

  @override
  List<Object?> get props => [id, name, members, admins, createdBy, updatedAt, type];

  factory ChatGroup.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['groupID'] ?? json['groupId'] ?? '').toString().trim();
    final name = (json['name'] ?? json['title'] ?? json['groupName'] ?? '').toString().trim();

    List<String> parseStringList(dynamic value) {
      if (value == null) return [];
      if (value is List) {
        return value.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
      }
      return [];
    }

    final members = parseStringList(json['members'] ?? json['memberList'] ?? json['groupMembers']);
    final admins = parseStringList(json['admins'] ?? json['groupAdmins']);
    final createdBy = (json['createdBy'] ?? json['groupCreatedBy'] ?? '').toString().trim();
    final updatedAt = (json['updatedAt'] ?? json['groupUpdatedAt'] ?? DateTime.now().millisecondsSinceEpoch) as int;
    final typeStr = (json['type'] ?? json['groupType'] ?? 'group').toString();

    return ChatGroup(
      id: id,
      name: name,
      members: members,
      admins: admins.isEmpty ? null : admins,
      createdBy: createdBy.isNotEmpty ? createdBy : (admins.isNotEmpty ? admins.first : ''),
      updatedAt: updatedAt,
      type: typeStr == 'community' ? GroupType.community : GroupType.group,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'members': members,
        if (admins != null) 'admins': admins,
        'createdBy': createdBy,
        'updatedAt': updatedAt,
        'type': type == GroupType.community ? 'community' : 'group',
      };
}

/// Message reference for replies
class MessageReference extends Equatable {
  final String messageId;
  final String sender;
  final String? senderDisplayName;
  final String? body;
  final String? imageUrl;

  const MessageReference({
    required this.messageId,
    required this.sender,
    this.senderDisplayName,
    this.body,
    this.imageUrl,
  });

  @override
  List<Object?> get props => [messageId, sender, senderDisplayName, body, imageUrl];

  factory MessageReference.fromJson(Map<String, dynamic> json) {
    return MessageReference(
      messageId: json['messageId'] as String? ?? '',
      sender: json['sender'] as String? ?? '',
      senderDisplayName: json['senderDisplayName'] as String?,
      body: json['body'] as String?,
      imageUrl: json['imageUrl'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'messageId': messageId,
        'sender': sender,
        if (senderDisplayName != null) 'senderDisplayName': senderDisplayName,
        if (body != null) 'body': body,
        if (imageUrl != null) 'imageUrl': imageUrl,
      };
}

/// Chat message model
class ChatMessage extends Equatable {
  final String id;
  final String messageId;
  final String? clientMsgId;
  final String chatId;
  final int? pts;
  final String sender;
  final String? senderDisplayName;
  final String? recordType;
  final String? body;
  final String? imageUrl;
  final String? thumbnailUrl;
  final String? fileUrl;
  final String? localFilePath;
  final MessageDirection direction;
  final int timestamp;
  final DeliveryStatus deliveryStatus;
  final String? groupId;
  final String? groupName;
  final GroupType? groupType;
  final List<MessageReaction>? reactions;
  final int? editedAt;
  final int? deletedAt;
  final MessageReference? replyTo;
  final bool forwarded;
  final String? forwardedFrom;
  final String? forwardedFromName;
  final int? userReceivedTime;

  /// Sender-side dispatch time. Authoritative key for chronological ordering
  /// of messages inside a conversation (see [effectiveSentTime]).
  final DateTime? sentDateTime;

  /// Server ingest time.
  final DateTime? receiveDateTime;

  /// Recipient read time.
  final DateTime? readDateTime;

  const ChatMessage({
    required this.id,
    required this.messageId,
    this.clientMsgId,
    required this.chatId,
    this.pts,
    required this.sender,
    this.senderDisplayName,
    this.recordType,
    this.body,
    this.imageUrl,
    this.thumbnailUrl,
    this.fileUrl,
    this.localFilePath,
    required this.direction,
    required this.timestamp,
    required this.deliveryStatus,
    this.groupId,
    this.groupName,
    this.groupType,
    this.reactions,
    this.editedAt,
    this.deletedAt,
    this.replyTo,
    this.forwarded = false,
    this.forwardedFrom,
    this.forwardedFromName,
    this.userReceivedTime,
    this.sentDateTime,
    this.receiveDateTime,
    this.readDateTime,
  });

  /// Epoch milliseconds used for strict chronological ordering:
  /// prefers [sentDateTime] and falls back to the legacy [timestamp].
  int get effectiveSentTime => sentDateTime?.millisecondsSinceEpoch ?? timestamp;

  /// Receipt status derived from the lifecycle timestamps, falling back to
  /// [deliveryStatus] for optimistic/local messages that have no timestamps
  /// yet. Timestamps and the transport-level status never downgrade each
  /// other — the highest known state wins.
  MessageReceiptStatus get receiptStatus {
    if (readDateTime != null || deliveryStatus == DeliveryStatus.read) {
      return MessageReceiptStatus.read;
    }
    if (receiveDateTime != null || deliveryStatus == DeliveryStatus.delivered) {
      return MessageReceiptStatus.delivered;
    }
    if (sentDateTime != null &&
        deliveryStatus != DeliveryStatus.pending &&
        deliveryStatus != DeliveryStatus.queued &&
        deliveryStatus != DeliveryStatus.failed) {
      return MessageReceiptStatus.sent;
    }
    if (deliveryStatus == DeliveryStatus.sent) return MessageReceiptStatus.sent;
    return MessageReceiptStatus.sending;
  }

  /// Returns the ID of the peer (the other person) in a direct message conversation.
  /// 
  /// For DMs (groupId is null):
  /// - If this is an outgoing message (direction == outgoing), returns the recipient (chatId)
  /// - If this is an incoming message (direction == incoming), returns the sender
  /// 
  /// For group messages, returns the groupId (not applicable for 1:1 conversations).
  /// 
  /// This method ensures consistent peer identification regardless of message direction,
  /// preventing the creation of duplicate self-chats when messages flow in both directions.
  String getPeerId(String currentUserId) {
    if (groupId != null && groupId!.isNotEmpty) {
      // Group message - peer is the group
      return normalizeChatId(groupId!);
    }
    
    final currentUserNorm = currentUserId.trim().toLowerCase();
    final senderNorm = sender.trim().toLowerCase();
    
    // For direct messages: if I sent it, peer is the recipient (chatId)
    // Otherwise, peer is the sender
    if (senderNorm == currentUserNorm) {
      return chatId; // I am the sender, so peer is the recipient (stored in chatId)
    } else {
      return senderNorm; // I am not the sender, so peer is the sender
    }
  }

  /// Returns the display name for the peer in a conversation.
  /// 
  /// This should be used instead of hardcoding senderDisplayName or senderName,
  /// as it correctly identifies who the current user is talking to.
  /// 
  /// Returns senderDisplayName if available, otherwise returns the peer ID itself.
  String getPeerName(String currentUserId) {
    if (groupId != null && groupId!.isNotEmpty) {
      // Group message - peer is the group (should use groupName in UI)
      return groupName ?? groupId ?? '';
    }
    
    final currentUserNorm = currentUserId.trim().toLowerCase();
    final senderNorm = sender.trim().toLowerCase();
    
    // For direct messages from the other person, use their display name
    if (senderNorm != currentUserNorm && senderDisplayName != null && senderDisplayName!.isNotEmpty) {
      return senderDisplayName!;
    }
    
    // For outgoing messages or when display name is absent, return the peer ID
    return getPeerId(currentUserId);
  }

  /// Parses a flexible timestamp value (ISO 8601 string, epoch milliseconds as
  /// int/num/string, or DateTime) into a UTC [DateTime]. Returns null when the
  /// value is missing or unparseable.
  static DateTime? parseFlexibleDateTime(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    if (value is num) {
      final ms = value.toInt();
      if (ms <= 0) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    }
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    final numeric = int.tryParse(text);
    if (numeric != null) {
      if (numeric <= 0) return null;
      return DateTime.fromMillisecondsSinceEpoch(numeric, isUtc: true);
    }
    return DateTime.tryParse(text)?.toUtc();
  }

  @override
  List<Object?> get props => [
        id,
        messageId,
        clientMsgId,
        chatId,
        pts,
        sender,
        senderDisplayName,
        recordType,
        body,
        imageUrl,
        thumbnailUrl,
        fileUrl,
        localFilePath,
        direction,
        timestamp,
        deliveryStatus,
        groupId,
        groupName,
        groupType,
        reactions,
        editedAt,
        deletedAt,
        replyTo,
        forwarded,
        forwardedFrom,
        forwardedFromName,
        userReceivedTime,
        sentDateTime,
        receiveDateTime,
        readDateTime,
      ];

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final chatId = normalizeChatId(json['chatId'] as String? ?? '');
    return ChatMessage(
      id: json['id'] as String? ?? '',
      messageId: json['messageId'] as String? ?? '',
      clientMsgId: json['clientMsgId'] as String?,
      chatId: chatId,
      pts: json['pts'] as int?,
      sender: json['sender'] as String? ?? '',
      senderDisplayName: json['senderDisplayName'] as String?,
      recordType: json['recordType'] as String?,
      body: json['body'] as String?,
      imageUrl: json['imageUrl'] as String?,
      thumbnailUrl: json['thumbnailUrl'] as String?,
      fileUrl: json['fileUrl'] as String?,
      localFilePath: json['localFilePath'] as String?,
      direction: MessageDirection.values.firstWhere(
        (e) => e.name == json['direction'],
        orElse: () => MessageDirection.incoming,
      ),
      timestamp: json['timestamp'] as int? ?? 0,
      deliveryStatus: DeliveryStatus.values.firstWhere(
        (e) => e.name == json['deliveryStatus'],
        orElse: () => DeliveryStatus.delivered,
      ),
      groupId: (json['groupId'] as String?)?.trim().toLowerCase(),
      groupName: json['groupName'] as String?,
      groupType: json['groupType'] != null
          ? GroupType.values.firstWhere(
              (e) => e.name == json['groupType'],
              orElse: () => GroupType.group,
            )
          : null,
      reactions: json['reactions'] != null
          ? (json['reactions'] as List)
              .map((r) => MessageReaction.fromJson(r as Map<String, dynamic>))
              .toList()
          : null,
      editedAt: json['editedAt'] as int?,
      deletedAt: json['deletedAt'] as int?,
      replyTo: json['replyTo'] != null
          ? MessageReference.fromJson(json['replyTo'] as Map<String, dynamic>)
          : null,
      forwarded: json['forwarded'] as bool? ?? false,
      forwardedFrom: json['forwardedFrom'] as String?,
      forwardedFromName: json['forwardedFromName'] as String?,
      userReceivedTime: json['userReceivedTime'] as int?,
      sentDateTime: parseFlexibleDateTime(json['sentDateTime']),
      receiveDateTime: parseFlexibleDateTime(json['receiveDateTime']),
      readDateTime: parseFlexibleDateTime(json['readDateTime']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'messageId': messageId,
        'clientMsgId': clientMsgId,
        'chatId': chatId,
        'pts': pts,
        'sender': sender,
        'senderDisplayName': senderDisplayName,
        'recordType': recordType,
        'body': body,
        'imageUrl': imageUrl,
        'thumbnailUrl': thumbnailUrl,
        'fileUrl': fileUrl,
        if (localFilePath != null) 'localFilePath': localFilePath,
        'direction': direction.name,
        'timestamp': timestamp,
        'deliveryStatus': deliveryStatus.name,
        'groupId': groupId,
        'groupName': groupName,
        'groupType': groupType?.name,
        'reactions': reactions?.map((r) => r.toJson()).toList(),
        'editedAt': editedAt,
        'deletedAt': deletedAt,
        'replyTo': replyTo?.toJson(),
        'forwarded': forwarded,
        'forwardedFrom': forwardedFrom,
        'forwardedFromName': forwardedFromName,
        'userReceivedTime': userReceivedTime,
        'sentDateTime': sentDateTime?.millisecondsSinceEpoch,
        'receiveDateTime': receiveDateTime?.millisecondsSinceEpoch,
        'readDateTime': readDateTime?.millisecondsSinceEpoch,
      };

  /// Create a copy with updated fields
  ChatMessage copyWith({
    String? id,
    String? messageId,
    String? clientMsgId,
    String? chatId,
    int? pts,
    String? sender,
    String? senderDisplayName,
    String? recordType,
    String? body,
    String? imageUrl,
    String? thumbnailUrl,
    String? fileUrl,
    String? localFilePath,
    MessageDirection? direction,
    int? timestamp,
    DeliveryStatus? deliveryStatus,
    String? groupId,
    String? groupName,
    GroupType? groupType,
    List<MessageReaction>? reactions,
    int? editedAt,
    int? deletedAt,
    MessageReference? replyTo,
    bool? forwarded,
    String? forwardedFrom,
    String? forwardedFromName,
    int? userReceivedTime,
    DateTime? sentDateTime,
    DateTime? receiveDateTime,
    DateTime? readDateTime,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      messageId: messageId ?? this.messageId,
      clientMsgId: clientMsgId ?? this.clientMsgId,
      chatId: chatId ?? this.chatId,
      pts: pts ?? this.pts,
      sender: sender ?? this.sender,
      senderDisplayName: senderDisplayName ?? this.senderDisplayName,
      recordType: recordType ?? this.recordType,
      body: body ?? this.body,
      imageUrl: imageUrl ?? this.imageUrl,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      fileUrl: fileUrl ?? this.fileUrl,
      localFilePath: localFilePath ?? this.localFilePath,
      direction: direction ?? this.direction,
      timestamp: timestamp ?? this.timestamp,
      deliveryStatus: deliveryStatus ?? this.deliveryStatus,
      groupId: groupId ?? this.groupId,
      groupName: groupName ?? this.groupName,
      groupType: groupType ?? this.groupType,
      reactions: reactions ?? this.reactions,
      editedAt: editedAt ?? this.editedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      replyTo: replyTo ?? this.replyTo,
      forwarded: forwarded ?? this.forwarded,
      forwardedFrom: forwardedFrom ?? this.forwardedFrom,
      forwardedFromName: forwardedFromName ?? this.forwardedFromName,
      userReceivedTime: userReceivedTime ?? this.userReceivedTime,
      sentDateTime: sentDateTime ?? this.sentDateTime,
      receiveDateTime: receiveDateTime ?? this.receiveDateTime,
      readDateTime: readDateTime ?? this.readDateTime,
    );
  }
}

/// Message direction
enum MessageDirection { incoming, outgoing }

/// Comparator ordering messages strictly chronologically by their effective
/// sent time ([ChatMessage.effectiveSentTime], i.e. sentDateTime ASC with a
/// legacy timestamp fallback). Ties break on messageId for stability.
int compareMessagesBySentTimeAsc(ChatMessage a, ChatMessage b) {
  final byTime = a.effectiveSentTime.compareTo(b.effectiveSentTime);
  if (byTime != 0) return byTime;
  return a.messageId.compareTo(b.messageId);
}

/// Reverse-chronological variant of [compareMessagesBySentTimeAsc], used by
/// the in-memory store which keeps chat lists newest-first.
int compareMessagesBySentTimeDesc(ChatMessage a, ChatMessage b) =>
    compareMessagesBySentTimeAsc(b, a);

/// Chat list item for displaying in the chat list
class ChatListItem extends Equatable {
  final String id;
  final String title;
  final String? info;
  final String? phone;
  final String subtitle;
  final int lastTimestamp;
  final int unread;
  final bool isGroup;
  final bool pinned;
  final String? avatarUrl;

  const ChatListItem({
    required this.id,
    required this.title,
    this.info,
    this.phone,
    required this.subtitle,
    required this.lastTimestamp,
    required this.unread,
    required this.isGroup,
    required this.pinned,
    this.avatarUrl,
  });

  @override
  List<Object?> get props => [id, title, info, phone, subtitle, lastTimestamp, unread, isGroup, pinned, avatarUrl];
}

/// Incoming server message (raw message from API)
class IncomingServerMessage extends Equatable {
  final String? messageId;
  final String? clientMsgId;
  final int? pts;
  final String? sender;
  final String? toUser;
  final String? recipient;
  final String? type;
  final String? chatId;
  final bool? isTyping;
  final int? editedAt;
  final int? deletedAt;
  final List<String>? messageIds;
  final int? readAt;

  /// Delivery acknowledgment time (epoch ms) carried by `delivery-receipt`
  /// events.
  final int? deliveredAt;
  final String? targetMessageId;
  final String? emoji;
  final String? reactor;
  final String? reactorName;
  final String? body;
  final int? timestamp;
  final String? imageUrl;
  final String? fileUrl;
  final String? groupId;
  final String? groupName;
  final List<String>? groupMembers;
  final String? groupCreatedBy;
  final List<String>? groupAdmins;
  final int? groupUpdatedAt;
  final String? groupType;
  final String? groupSenderName;
  final String? replyToMessageId;
  final String? replyToSender;
  final String? replyToSenderName;
  final String? replyToBody;
  final String? replyToImageUrl;
  final bool? forwarded;
  final String? forwardedFrom;
  final String? forwardedFromName;
  final int? userReceivedTime;

  /// Sender dispatch time in epoch ms (parsed from ISO 8601 or epoch values).
  final int? sentDateTime;

  /// Server ingest time in epoch ms.
  final int? receiveDateTime;

  /// Recipient read time in epoch ms.
  final int? readDateTime;

  const IncomingServerMessage({
    this.messageId,
    this.clientMsgId,
    this.pts,
    this.sender,
    this.toUser,
    this.recipient,
    this.type,
    this.chatId,
    this.isTyping,
    this.editedAt,
    this.deletedAt,
    this.messageIds,
    this.readAt,
    this.deliveredAt,
    this.targetMessageId,
    this.emoji,
    this.reactor,
    this.reactorName,
    this.body,
    this.timestamp,
    this.imageUrl,
    this.fileUrl,
    this.groupId,
    this.groupName,
    this.groupMembers,
    this.groupCreatedBy,
    this.groupAdmins,
    this.groupUpdatedAt,
    this.groupType,
    this.groupSenderName,
    this.replyToMessageId,
    this.replyToSender,
    this.replyToSenderName,
    this.replyToBody,
    this.replyToImageUrl,
    this.forwarded,
    this.forwardedFrom,
    this.forwardedFromName,
    this.userReceivedTime,
    this.sentDateTime,
    this.receiveDateTime,
    this.readDateTime,
  });

  @override
  List<Object?> get props => [
        messageId,
        clientMsgId,
        pts,
        sender,
        toUser,
        recipient,
        type,
        chatId,
        isTyping,
        editedAt,
        deletedAt,
        messageIds,
        readAt,
        deliveredAt,
        targetMessageId,
        emoji,
        reactor,
        reactorName,
        body,
        timestamp,
        imageUrl,
        fileUrl,
        groupId,
        groupName,
        groupMembers,
        groupCreatedBy,
        groupAdmins,
        groupUpdatedAt,
        groupType,
        groupSenderName,
        replyToMessageId,
        replyToSender,
        replyToSenderName,
        replyToBody,
        replyToImageUrl,
        forwarded,
        forwardedFrom,
        forwardedFromName,
        userReceivedTime,
        sentDateTime,
        receiveDateTime,
        readDateTime,
      ];

  factory IncomingServerMessage.fromJson(Map<String, dynamic> json) {
    String? asString(dynamic value) {
      if (value == null) return null;
      final text = value.toString().trim();
      return text.isEmpty ? null : text;
    }

    int? asInt(dynamic value) {
      if (value == null) return null;
      if (value is int) return value;
      if (value is num) return value.toInt();
      return int.tryParse(value.toString().trim());
    }

    List<String>? asStringList(dynamic value) {
      if (value == null) return null;
      if (value is List) {
        final values = value.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
        return values.isEmpty ? null : values;
      }
      final text = value.toString().trim();
      if (text.isEmpty) return null;
      final values = text.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      return values.isEmpty ? null : values;
    }

    final lat = asString(json['latitude'] ?? json['lat']);
    final lon = asString(json['longitude'] ?? json['lng'] ?? json['lon']);
    final locationUrl = asString(json['locationUrl'] ?? json['location']);
    final locationBody = (lat != null && lon != null)
        ? '📍 https://www.google.com/maps?q=$lat,$lon'
        : locationUrl;
    final body = asString(
      json['body'] ??
      json['message'] ??
      json['messageText'] ??
      json['groupMessageText'] ??
      json['reply'],
    ) ?? locationBody;

    return IncomingServerMessage(
      // The chat sync endpoint may return the database column as `id`,
      // while the logs endpoint uses `messageId`. Accept both shapes so a
      // fresh install can hydrate the in-memory chat list from either source.
      messageId: asString(
        json['messageId'] ?? json['message_id'] ?? json['msgId'] ?? json['id'],
      ),
      clientMsgId: asString(json['client_msg_id'] ?? json['clientMsgId']),
      pts: asInt(json['pts']),
      sender: asString(json['sender'] ?? json['from'] ?? json['fromUser']),
      toUser: asString(json['toUser'] ?? json['to']),
      recipient: asString(json['recipient']),
      type: asString(json['type']),
      chatId: asString(json['chatId']),
      isTyping: json['isTyping'] as bool?,
      editedAt: asInt(json['editedAt']),
      deletedAt: asInt(json['deletedAt']),
      messageIds: asStringList(json['messageIds']),
      readAt: asInt(json['readAt']),
      deliveredAt: asInt(json['deliveredAt']),
      targetMessageId: asString(
        json['targetMessageId'] ?? json['target_message_id'],
      ),
      emoji: asString(json['emoji'] ?? json['reaction']),
      reactor: asString(json['reactor']),
      reactorName: asString(json['reactorName']),
      body: body,
      timestamp: asInt(json['timestamp']),
      imageUrl: asString(json['imageUrl'] ?? json['image'] ?? json['imageURL']),
      fileUrl: asString(json['fileUrl'] ?? json['file'] ?? json['attachmentUrl'] ?? json['url']),
      groupId: asString(json['groupId']),
      groupName: asString(json['groupName']),
      groupMembers: asStringList(json['groupMembers']),
      groupCreatedBy: asString(json['groupCreatedBy']),
      groupAdmins: asStringList(json['groupAdmins']),
      groupUpdatedAt: asInt(json['groupUpdatedAt']),
      groupType: asString(json['groupType']),
      groupSenderName: asString(json['groupSenderName'] ?? json['senderName'] ?? json['fromName']),
      replyToMessageId: asString(json['replyToMessageId']),
      replyToSender: asString(json['replyToSender']),
      replyToSenderName: asString(json['replyToSenderName']),
      replyToBody: asString(json['replyToBody']),
      replyToImageUrl: asString(json['replyToImageUrl']),
      forwarded: json['forwarded'] as bool?,
      forwardedFrom: asString(json['forwardedFrom']),
      forwardedFromName: asString(json['forwardedFromName']),
      userReceivedTime: asInt(json['userReceivedTime']),
      sentDateTime:
          ChatMessage.parseFlexibleDateTime(json['sentDateTime'])?.millisecondsSinceEpoch,
      receiveDateTime:
          ChatMessage.parseFlexibleDateTime(json['receiveDateTime'])?.millisecondsSinceEpoch,
      readDateTime:
          ChatMessage.parseFlexibleDateTime(json['readDateTime'])?.millisecondsSinceEpoch,
    );
  }

  Map<String, dynamic> toJson() => {
        if (messageId != null) 'messageId': messageId,
        if (clientMsgId != null) 'client_msg_id': clientMsgId,
        if (pts != null) 'pts': pts,
        if (sender != null) 'sender': sender,
        if (toUser != null) 'toUser': toUser,
        if (recipient != null) 'recipient': recipient,
        if (type != null) 'type': type,
        if (chatId != null) 'chatId': chatId,
        if (isTyping != null) 'isTyping': isTyping,
        if (editedAt != null) 'editedAt': editedAt,
        if (deletedAt != null) 'deletedAt': deletedAt,
        if (messageIds != null) 'messageIds': messageIds,
        if (readAt != null) 'readAt': readAt,
        if (deliveredAt != null) 'deliveredAt': deliveredAt,
        if (targetMessageId != null) 'targetMessageId': targetMessageId,
        if (emoji != null) 'emoji': emoji,
        if (reactor != null) 'reactor': reactor,
        if (reactorName != null) 'reactorName': reactorName,
        if (body != null) 'body': body,
        if (timestamp != null) 'timestamp': timestamp,
        if (imageUrl != null) 'imageUrl': imageUrl,
        if (fileUrl != null) 'fileUrl': fileUrl,
        if (groupId != null) 'groupId': groupId,
        if (groupName != null) 'groupName': groupName,
        if (groupMembers != null) 'groupMembers': groupMembers,
        if (groupCreatedBy != null) 'groupCreatedBy': groupCreatedBy,
        if (groupAdmins != null) 'groupAdmins': groupAdmins,
        if (groupUpdatedAt != null) 'groupUpdatedAt': groupUpdatedAt,
        if (groupType != null) 'groupType': groupType,
        if (groupSenderName != null) 'groupSenderName': groupSenderName,
        if (replyToMessageId != null) 'replyToMessageId': replyToMessageId,
        if (replyToSender != null) 'replyToSender': replyToSender,
        if (replyToSenderName != null) 'replyToSenderName': replyToSenderName,
        if (replyToBody != null) 'replyToBody': replyToBody,
        if (replyToImageUrl != null) 'replyToImageUrl': replyToImageUrl,
        if (forwarded != null) 'forwarded': forwarded,
        if (forwardedFrom != null) 'forwardedFrom': forwardedFrom,
        if (forwardedFromName != null) 'forwardedFromName': forwardedFromName,
        if (userReceivedTime != null) 'userReceivedTime': userReceivedTime,
        if (sentDateTime != null) 'sentDateTime': sentDateTime,
        if (receiveDateTime != null) 'receiveDateTime': receiveDateTime,
        if (readDateTime != null) 'readDateTime': readDateTime,
      };
}

// ---------------------------------------------------------------------------
// Persisted Chat State
// ---------------------------------------------------------------------------

/// State model for persisting chat data to the database.
///
/// Used by ChatDatabase to persist and restore the full chat state.
class PersistedChatState extends Equatable {
  final List<Contact> contacts;
  final List<ChatGroup> groups;
  final Map<String, int> unreadByChat;
  final List<ChatMessage> messages;

  const PersistedChatState({
    this.contacts = const [],
    this.groups = const [],
    this.unreadByChat = const {},
    this.messages = const [],
  });

  @override
  List<Object?> get props => [contacts, groups, unreadByChat, messages];
}

/// Extension for null-if-empty string handling
extension StringNullIfEmpty on String {
  String? get nullIfEmpty => isEmpty ? null : this;
}

// ---------------------------------------------------------------------------
// Messages Sync Response
// ---------------------------------------------------------------------------

/// Structured response model for the `/messages/sync` endpoint.
///
/// Handles both full sync (cold start / initialization) and delta sync
/// (reconnection catch-ups / polling).
class MessagesSyncResponse extends Equatable {
  final bool success;
  final String mode; // 'full' or 'delta'
  final List<dynamic> messages;
  final List<dynamic> chats;
  final int lastSeq;
  final int highestPts;
  final int nextSyncTimestamp;
  final Map<String, dynamic> raw;

  const MessagesSyncResponse({
    this.success = true,
    this.mode = 'full',
    this.messages = const [],
    this.chats = const [],
    this.lastSeq = 0,
    this.highestPts = 0,
    this.nextSyncTimestamp = 0,
    this.raw = const {},
  });

  /// Backward-compatible map accessor allowing `response['messages']`,
  /// `response['chats']`, `response['mode']`, `response['updatedChats']`, etc.
  dynamic operator [](String key) {
    switch (key) {
      case 'success':
        return success;
      case 'mode':
        return mode;
      case 'messages':
      case 'newMessages':
        return messages;
      case 'chats':
      case 'updatedChats':
        return chats;
      case 'last_seq':
      case 'lastSeq':
        return lastSeq;
      case 'highest_pts':
      case 'highestPts':
        return highestPts;
      case 'next_sync_timestamp':
      case 'nextSyncTimestamp':
        return nextSyncTimestamp;
      default:
        return raw[key];
    }
  }

  factory MessagesSyncResponse.fromJson(Map<String, dynamic> json) {
    final mode = (json['mode'] as String?)?.toLowerCase() ?? 'full';
    final rawMessages = (json['messages'] ?? json['newMessages']) as List? ?? const [];
    final rawChats = (json['chats'] ?? json['updatedChats']) as List? ?? const [];
    final lastSeq = (json['last_seq'] as num?)?.toInt() ??
        (json['lastSeq'] as num?)?.toInt() ??
        int.tryParse('${json['last_seq'] ?? json['lastSeq']}') ??
        0;
    final highestPts = (json['highest_pts'] as num?)?.toInt() ??
        (json['highestPts'] as num?)?.toInt() ??
        int.tryParse('${json['highest_pts'] ?? json['highestPts']}') ??
        0;
    final nextSyncTimestamp = (json['next_sync_timestamp'] as num?)?.toInt() ??
        (json['nextSyncTimestamp'] as num?)?.toInt() ??
        int.tryParse('${json['next_sync_timestamp'] ?? json['nextSyncTimestamp']}') ??
        0;

    return MessagesSyncResponse(
      success: json['success'] == true || json['success'] == null,
      mode: mode,
      messages: List<dynamic>.unmodifiable(rawMessages),
      chats: List<dynamic>.unmodifiable(rawChats),
      lastSeq: lastSeq,
      highestPts: highestPts,
      nextSyncTimestamp: nextSyncTimestamp,
      raw: json,
    );
  }

  Map<String, dynamic> toJson() => {
        'success': success,
        'mode': mode,
        'messages': messages,
        'chats': chats,
        'last_seq': lastSeq,
        'highest_pts': highestPts,
        'next_sync_timestamp': nextSyncTimestamp,
      };

  @override
  List<Object?> get props => [
        success,
        mode,
        messages,
        chats,
        lastSeq,
        highestPts,
        nextSyncTimestamp,
      ];
}
