/// Helpdesk domain models
library;

import 'package:equatable/equatable.dart';

// ---------------------------------------------------------------------------
// Ticket form field types
// ---------------------------------------------------------------------------

/// Valid field types for a department ticket form field.
enum HelpdeskTicketFormFieldType {
  input,
  textarea,
  radio,
  select;

  static HelpdeskTicketFormFieldType fromString(String value) {
    switch (value.toLowerCase()) {
      case 'textarea':
        return HelpdeskTicketFormFieldType.textarea;
      case 'radio':
        return HelpdeskTicketFormFieldType.radio;
      case 'select':
        return HelpdeskTicketFormFieldType.select;
      default:
        return HelpdeskTicketFormFieldType.input;
    }
  }

  String toApiValue() {
    switch (this) {
      case HelpdeskTicketFormFieldType.textarea:
        return 'textarea';
      case HelpdeskTicketFormFieldType.radio:
        return 'radio';
      case HelpdeskTicketFormFieldType.select:
        return 'select';
      case HelpdeskTicketFormFieldType.input:
        return 'input';
    }
  }
}

/// Valid input sub-types for [HelpdeskTicketFormFieldType.input].
enum HelpdeskTicketFormInputType {
  text,
  tel,
  number;

  static HelpdeskTicketFormInputType fromString(String value) {
    switch (value.toLowerCase()) {
      case 'tel':
        return HelpdeskTicketFormInputType.tel;
      case 'number':
        return HelpdeskTicketFormInputType.number;
      default:
        return HelpdeskTicketFormInputType.text;
    }
  }

  String toApiValue() {
    switch (this) {
      case HelpdeskTicketFormInputType.tel:
        return 'tel';
      case HelpdeskTicketFormInputType.number:
        return 'number';
      case HelpdeskTicketFormInputType.text:
        return 'text';
    }
  }
}

Map<String, dynamic>? _asStringDynamicMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, val) => MapEntry(key.toString(), val));
  }
  return null;
}

String _asString(dynamic value, {String fallback = ''}) {
  if (value == null) return fallback;
  final normalized = value.toString().trim();
  return normalized.isEmpty ? fallback : normalized;
}

int _asInt(dynamic value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

/// Visibility settings for the built-in initial helpdesk form inputs.
class HelpdeskInitialFormConfig extends Equatable {
  final bool showTitle;
  final bool showDescription;
  final bool showLocation;
  final bool showPhone;
  final bool showPriority;
  final bool showAttachment;

  const HelpdeskInitialFormConfig({
    this.showTitle = true,
    this.showDescription = true,
    this.showLocation = true,
    this.showPhone = true,
    this.showPriority = true,
    this.showAttachment = true,
  });

  @override
  List<Object?> get props => [
        showTitle,
        showDescription,
        showLocation,
        showPhone,
        showPriority,
        showAttachment,
      ];

  factory HelpdeskInitialFormConfig.fromJson(Map<String, dynamic>? json) {
    final raw = json ?? const <String, dynamic>{};
    return HelpdeskInitialFormConfig(
      showTitle: raw['title'] != false,
      showDescription: raw['description'] != false,
      showLocation: raw['location'] != false,
      showPhone: raw['phone'] != false,
      showPriority: raw['priority'] != false,
      showAttachment: raw['attachment'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'title': showTitle,
        'description': showDescription,
        'location': showLocation,
        'phone': showPhone,
        'priority': showPriority,
        'attachment': showAttachment,
      };

  HelpdeskInitialFormConfig copyWith({
    bool? showTitle,
    bool? showDescription,
    bool? showLocation,
    bool? showPhone,
    bool? showPriority,
    bool? showAttachment,
  }) {
    return HelpdeskInitialFormConfig(
      showTitle: showTitle ?? this.showTitle,
      showDescription: showDescription ?? this.showDescription,
      showLocation: showLocation ?? this.showLocation,
      showPhone: showPhone ?? this.showPhone,
      showPriority: showPriority ?? this.showPriority,
      showAttachment: showAttachment ?? this.showAttachment,
    );
  }
}

/// Department ticket form config payload (dynamic fields + initial visibility).
class HelpdeskDepartmentTicketFormConfig extends Equatable {
  final List<HelpdeskTicketFormField> fields;
  final HelpdeskInitialFormConfig initialForm;

  const HelpdeskDepartmentTicketFormConfig({
    this.fields = const [],
    this.initialForm = const HelpdeskInitialFormConfig(),
  });

  @override
  List<Object?> get props => [fields, initialForm];

  factory HelpdeskDepartmentTicketFormConfig.fromJson(
      Map<String, dynamic> json) {
    final rawFields = json['fields'] as List? ?? const [];
    return HelpdeskDepartmentTicketFormConfig(
      fields: rawFields
          .whereType<Map<String, dynamic>>()
          .map(HelpdeskTicketFormField.fromJson)
          .toList(),
      initialForm: HelpdeskInitialFormConfig.fromJson(
        json['initialForm'] as Map<String, dynamic>?,
      ),
    );
  }
}

/// A single configurable field in a department's custom ticket form.
class HelpdeskTicketFormField extends Equatable {
  final String id;
  final String label;
  final HelpdeskTicketFormFieldType type;
  final HelpdeskTicketFormInputType inputType;
  final bool required;
  final String initialValue;
  final String placeholder;
  final List<String> options;

  const HelpdeskTicketFormField({
    required this.id,
    required this.label,
    this.type = HelpdeskTicketFormFieldType.input,
    this.inputType = HelpdeskTicketFormInputType.text,
    this.required = false,
    this.initialValue = '',
    this.placeholder = '',
    this.options = const [],
  });

  @override
  List<Object?> get props =>
      [id, label, type, inputType, required, initialValue, placeholder, options];

  factory HelpdeskTicketFormField.fromJson(Map<String, dynamic> json) {
    final rawType = (json['type'] as String? ?? '').toLowerCase();
    final type = HelpdeskTicketFormFieldType.fromString(rawType);
    final rawInputType = (json['inputType'] as String? ??
            json['input_type'] as String? ??
            'text')
        .toLowerCase();
    final rawOptions = json['options'];
    final options = rawOptions is List
        ? rawOptions.map((o) => o.toString()).toList()
        : <String>[];
    return HelpdeskTicketFormField(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? json['name'] as String? ?? '',
      type: type,
      inputType: HelpdeskTicketFormInputType.fromString(rawInputType),
      required: json['required'] == true,
      initialValue: json['initialValue'] as String? ??
          json['initial_value'] as String? ??
          '',
      placeholder: json['placeholder'] as String? ?? '',
      options: options,
    );
  }

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{
      'id': id,
      'label': label,
      'type': type.toApiValue(),
      'required': required,
      'initialValue': initialValue,
    };
    if (placeholder.isNotEmpty) json['placeholder'] = placeholder;
    if (type == HelpdeskTicketFormFieldType.input) {
      json['inputType'] = inputType.toApiValue();
    }
    if (type == HelpdeskTicketFormFieldType.radio ||
        type == HelpdeskTicketFormFieldType.select) {
      json['options'] = options;
    }
    return json;
  }

  HelpdeskTicketFormField copyWith({
    String? id,
    String? label,
    HelpdeskTicketFormFieldType? type,
    HelpdeskTicketFormInputType? inputType,
    bool? required,
    String? initialValue,
    String? placeholder,
    List<String>? options,
  }) {
    return HelpdeskTicketFormField(
      id: id ?? this.id,
      label: label ?? this.label,
      type: type ?? this.type,
      inputType: inputType ?? this.inputType,
      required: required ?? this.required,
      initialValue: initialValue ?? this.initialValue,
      placeholder: placeholder ?? this.placeholder,
      options: options ?? this.options,
    );
  }
}

// ---------------------------------------------------------------------------
// Department
// ---------------------------------------------------------------------------

class HelpdeskTicketStatus extends Equatable {
  final int id;
  final String key;
  final String label;
  final String colorHex;
  final int sortOrder;
  final bool isTerminal;
  final bool isDefault;

  const HelpdeskTicketStatus({
    this.id = 0,
    required this.key,
    required this.label,
    this.colorHex = '#757575',
    this.sortOrder = 0,
    this.isTerminal = false,
    this.isDefault = false,
  });

  @override
  List<Object?> get props =>
      [id, key, label, colorHex, sortOrder, isTerminal, isDefault];

  factory HelpdeskTicketStatus.fromJson(Map<String, dynamic> json) {
    return HelpdeskTicketStatus(
      id: _asInt(json['id'], fallback: 0),
      key: _asString(json['key'] ?? json['statusKey'] ?? json['status_key']),
      label: _asString(
        json['label'] ?? json['displayLabel'] ?? json['display_label'],
      ),
      colorHex: _asString(
        json['colorHex'] ?? json['color_hex'],
        fallback: '#757575',
      ),
      sortOrder: _asInt(json['sortOrder'] ?? json['sort_order'], fallback: 0),
      isTerminal: json['isTerminal'] == true || json['is_terminal'] == true,
      isDefault: json['isDefault'] == true || json['is_default'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        if (id > 0) 'id': id,
        'key': key,
        'label': label,
        'colorHex': colorHex,
        'sortOrder': sortOrder,
        'isTerminal': isTerminal,
        'isDefault': isDefault,
      };

  HelpdeskTicketStatus copyWith({
    int? id,
    String? key,
    String? label,
    String? colorHex,
    int? sortOrder,
    bool? isTerminal,
    bool? isDefault,
  }) {
    return HelpdeskTicketStatus(
      id: id ?? this.id,
      key: key ?? this.key,
      label: label ?? this.label,
      colorHex: colorHex ?? this.colorHex,
      sortOrder: sortOrder ?? this.sortOrder,
      isTerminal: isTerminal ?? this.isTerminal,
      isDefault: isDefault ?? this.isDefault,
    );
  }
}

/// A single helpdesk department as returned by the API.
class HelpdeskDepartmentEntry extends Equatable {
  final int id;
  final String name;
  final String? icon;
  final String status;
  final int sortOrder;
  final List<HelpdeskTicketStatus> ticketStatuses;
  final List<HelpdeskTicketFormField> ticketForm;
  final HelpdeskInitialFormConfig initialForm;
  final List<DepartmentUserPermission> permissions;
  final String? resolvedRole;

  const HelpdeskDepartmentEntry({
    required this.id,
    required this.name,
    this.icon,
    this.status = 'active',
    this.sortOrder = 0,
    this.ticketStatuses = const [],
    this.ticketForm = const [],
    this.initialForm = const HelpdeskInitialFormConfig(),
    this.permissions = const [],
    this.resolvedRole,
  });

  bool get isActive => status == 'active';

  @override
  List<Object?> get props =>
      [id, name, icon, status, sortOrder, ticketStatuses, ticketForm, initialForm, permissions, resolvedRole];

  factory HelpdeskDepartmentEntry.fromJson(Map<String, dynamic> json) {
    final rawStatuses = json['ticketStatuses'] ?? json['ticket_statuses'];
    final ticketStatuses = rawStatuses is List
        ? rawStatuses
            .map(_asStringDynamicMap)
            .whereType<Map<String, dynamic>>()
            .map(HelpdeskTicketStatus.fromJson)
            .toList()
        : <HelpdeskTicketStatus>[];
    final rawForm = json['ticketForm'] ?? json['ticket_form'];
    final ticketForm = rawForm is List
        ? rawForm
            .map(_asStringDynamicMap)
            .whereType<Map<String, dynamic>>()
            .map(HelpdeskTicketFormField.fromJson)
            .toList()
        : <HelpdeskTicketFormField>[];
    final initialFormMap = _asStringDynamicMap(json['initialForm']);
    final rawPerms = json['permissions'];
    final permissions = rawPerms is List
        ? rawPerms
            .map(_asStringDynamicMap)
            .whereType<Map<String, dynamic>>()
            .map(DepartmentUserPermission.fromJson)
            .toList()
        : <DepartmentUserPermission>[];
    return HelpdeskDepartmentEntry(
      id: _asInt(json['id'], fallback: 0),
      name: _asString(json['name']),
      icon: _asString(json['icon']).isEmpty ? null : _asString(json['icon']),
      status: _asString(json['status'], fallback: 'active'),
      sortOrder: _asInt(json['sortOrder'] ?? json['sort_order'], fallback: 0),
      ticketStatuses: ticketStatuses,
      ticketForm: ticketForm,
      initialForm: HelpdeskInitialFormConfig.fromJson(initialFormMap),
      permissions: permissions,
      resolvedRole: _asString(json['resolvedRole']).isEmpty ? null : _asString(json['resolvedRole']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'icon': icon,
        'status': status,
        'sortOrder': sortOrder,
        'ticketStatuses': ticketStatuses.map((status) => status.toJson()).toList(),
        'ticketForm': ticketForm.map((f) => f.toJson()).toList(),
        'initialForm': initialForm.toJson(),
        'permissions': permissions.map((p) => p.toJson()).toList(),
        if (resolvedRole != null) 'resolvedRole': resolvedRole,
      };

  HelpdeskDepartmentEntry copyWith({
    int? id,
    String? name,
    String? icon,
    String? status,
    int? sortOrder,
    List<HelpdeskTicketStatus>? ticketStatuses,
    List<HelpdeskTicketFormField>? ticketForm,
    HelpdeskInitialFormConfig? initialForm,
    List<DepartmentUserPermission>? permissions,
    String? resolvedRole,
  }) {
    return HelpdeskDepartmentEntry(
      id: id ?? this.id,
      name: name ?? this.name,
      icon: icon ?? this.icon,
      status: status ?? this.status,
      sortOrder: sortOrder ?? this.sortOrder,
      ticketStatuses: ticketStatuses ?? this.ticketStatuses,
      ticketForm: ticketForm ?? this.ticketForm,
      initialForm: initialForm ?? this.initialForm,
      permissions: permissions ?? this.permissions,
      resolvedRole: resolvedRole ?? this.resolvedRole,
    );
  }
}

/// Lightweight department model used by admin/helpdesk CRUD flows.
class HelpdeskDepartment extends Equatable {
  final int id;
  final String name;

  const HelpdeskDepartment({
    required this.id,
    required this.name,
  });

  @override
  List<Object?> get props => [id, name];

  factory HelpdeskDepartment.fromJson(Map<String, dynamic> json) {
    return HelpdeskDepartment(
      id: ((json['id'] ?? json['ID']) as num?)?.toInt() ?? 0,
      name: (json['name'] ?? json['department'] ?? json['DepartName'] ?? '')
          .toString(),
    );
  }

  factory HelpdeskDepartment.fromEntry(HelpdeskDepartmentEntry entry) {
    return HelpdeskDepartment(id: entry.id, name: entry.name);
  }
}

/// Legacy department enum kept for backwards compatibility.
// ignore: deprecated_member_use_from_same_package
@Deprecated('Use HelpdeskDepartment instead')
enum LegacyHelpdeskDepartment {
  it('מערכות מידע'),
  maintenance('אחזקה');

  final String label;
  const LegacyHelpdeskDepartment(this.label);

  static LegacyHelpdeskDepartment fromString(String value) {
    switch (value) {
      case 'מערכות מידע':
        return LegacyHelpdeskDepartment.it;
      case 'אחזקה':
        return LegacyHelpdeskDepartment.maintenance;
      default:
        return LegacyHelpdeskDepartment.it;
    }
  }
}

/// Helpdesk ticket status
enum HelpdeskStatus {
  open,
  inProgress,
  resolved,
  closed;

  static HelpdeskStatus fromString(String value) {
    switch (value.toLowerCase()) {
      case 'open':
        return HelpdeskStatus.open;
      case 'in_progress':
        return HelpdeskStatus.inProgress;
      case 'resolved':
        return HelpdeskStatus.resolved;
      case 'closed':
        return HelpdeskStatus.closed;
      default:
        return HelpdeskStatus.open;
    }
  }

  String toApiValue() {
    switch (this) {
      case HelpdeskStatus.open:
        return 'open';
      case HelpdeskStatus.inProgress:
        return 'in_progress';
      case HelpdeskStatus.resolved:
        return 'resolved';
      case HelpdeskStatus.closed:
        return 'closed';
    }
  }
}

/// Helpdesk user role
enum HelpdeskRole {
  admin,
  editor,
  viewer,
  relatedUser;

  static HelpdeskRole fromString(String value) {
    switch (value.trim().toLowerCase()) {
      case 'admin':
        return HelpdeskRole.admin;
      case 'editor':
        return HelpdeskRole.editor;
      case 'viewer':
        return HelpdeskRole.viewer;
      case 'relateduser':
      case 'related_user':
      case 'related':
        return HelpdeskRole.relatedUser;
      default:
        return HelpdeskRole.editor;
    }
  }
}

/// Helpdesk ticket creation payload
class HelpdeskTicketPayload extends Equatable {
  final String subject;
  final String description;
  final String priority;
  /// Department name as a plain string (Hebrew), e.g. 'מערכות מידע'.
  final String department;
  final String? title;
  final String? location;
  final String? phone;
  final String? attachmentUrl;
  /// Per-department dynamic field values keyed by field id.
  final Map<String, dynamic> customFields;

  const HelpdeskTicketPayload({
    this.subject = '',
    this.description = '',
    this.priority = 'normal',
    this.department = '',
    this.title,
    this.location,
    this.phone,
    this.attachmentUrl,
    this.customFields = const {},
  });

  @override
  List<Object?> get props => [subject, description, priority, department, title, location, phone, attachmentUrl, customFields];

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{
      'title': title ?? subject,
      'subject': subject,
      'description': description,
      'department': department,
      'priority': priority,
    };
    if (location != null && location!.isNotEmpty) json['location'] = location;
    if (phone != null && phone!.isNotEmpty) json['phone'] = phone;
    if (attachmentUrl != null && attachmentUrl!.isNotEmpty) json['attachmentUrl'] = attachmentUrl;
    if (customFields.isNotEmpty) json['customFields'] = customFields;
    return json;
  }
}

/// Helpdesk comment model (for UI)
class HelpdeskComment extends Equatable {
  final String id;
  final String author;
  final String content;
  final DateTime createdAt;

  const HelpdeskComment({
    required this.id,
    required this.author,
    required this.content,
    required this.createdAt,
  });

  @override
  List<Object?> get props => [id, author, content, createdAt];

  factory HelpdeskComment.fromJson(Map<String, dynamic> json) {
    return HelpdeskComment(
      id: (json['id'] ?? '').toString(),
      author: json['author'] as String? ?? json['authorUsername'] as String? ?? '',
      content: json['content'] as String? ?? json['noteText'] as String? ?? '',
      createdAt: json['createdAt'] is String 
          ? DateTime.parse(json['createdAt'] as String)
          : DateTime.now(),
    );
  }
}

/// Helpdesk status history (for UI)
class HelpdeskStatusHistory extends Equatable {
  final int id;
  final String? oldStatus;
  final String newStatus;
  final String changedBy;
  final DateTime createdAt;

  const HelpdeskStatusHistory({
    required this.id,
    this.oldStatus,
    required this.newStatus,
    required this.changedBy,
    required this.createdAt,
  });

  @override
  List<Object?> get props => [id, oldStatus, newStatus, changedBy, createdAt];

  factory HelpdeskStatusHistory.fromJson(Map<String, dynamic> json) {
    return HelpdeskStatusHistory(
      id: (json['id'] as num?)?.toInt() ?? 0,
      oldStatus: (json['oldStatus'] ?? json['old_status']) as String?,
      newStatus: (json['newStatus'] ?? json['new_status']) as String? ?? '',
      changedBy: (json['changedBy'] ?? json['changed_by']) as String? ?? '',
      createdAt: DateTime.tryParse(
              (json['createdAt'] ?? json['created_at']) as String? ?? '') ??
          DateTime.now(),
    );
  }
}

/// Helpdesk ticket model
class HelpdeskTicket extends Equatable {
  final String id;
  final String creatorUsername;
  final String department;
  final String subject;
  final String description;
  final String status;
  final String priority;
  final String? handlerUsername;
  final String? location;
  final String? phone;
  final String? attachmentUrl;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<HelpdeskComment> comments;

  const HelpdeskTicket({
    required this.id,
    required this.creatorUsername,
    required this.department,
    required this.subject,
    required this.description,
    required this.status,
    this.priority = 'normal',
    this.handlerUsername,
    this.location,
    this.phone,
    this.attachmentUrl,
    required this.createdAt,
    required this.updatedAt,
    this.comments = const [],
  });

  // Alias for subject
  String get title => subject;

  @override
  List<Object?> get props => [
        id,
        creatorUsername,
        department,
        subject,
        description,
        status,
        priority,
        handlerUsername,
        location,
        phone,
        attachmentUrl,
        createdAt,
        updatedAt,
        comments,
      ];

  factory HelpdeskTicket.fromJson(Map<String, dynamic> json) {
    final commentsJson = json['comments'] as List? ?? json['notes'] as List? ?? [];
    
    return HelpdeskTicket(
      id: (json['id'] ?? '').toString(),
      creatorUsername: json['creatorUsername'] as String? ?? json['creator'] as String? ?? '',
      department: json['department'] as String? ?? json['category'] as String? ?? '',
      subject: json['subject'] as String? ?? json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      status: json['status'] as String? ?? 'open',
      priority: json['priority'] as String? ?? 'normal',
      handlerUsername: json['handlerUsername'] as String? ?? json['assignee'] as String?,
      location: json['location'] as String?,
      phone: json['phone'] as String?,
      attachmentUrl: json['attachmentUrl'] as String?,
      createdAt: json['createdAt'] is String 
          ? DateTime.parse(json['createdAt'] as String)
          : DateTime.now(),
      updatedAt: json['updatedAt'] is String 
          ? DateTime.parse(json['updatedAt'] as String)
          : DateTime.now(),
      comments: commentsJson.map((e) => HelpdeskComment.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }
}

/// Helpdesk managed user
class HelpdeskManagedUser extends Equatable {
  final String username;
  final HelpdeskRole role;
  final String department;
  final List<String> departments;

  const HelpdeskManagedUser({
    required this.username,
    required this.role,
    required this.department,
    this.departments = const [],
  });

  List<String> get allDepartments =>
      departments.isNotEmpty ? departments : (department.isNotEmpty ? [department] : []);

  @override
  List<Object?> get props => [username, role, department, departments];

  factory HelpdeskManagedUser.fromJson(Map<String, dynamic> json) {
    final primaryDepartment = json['department'] as String? ?? '';
    final rawDepartments = json['departments'];
    final departments = rawDepartments is List
        ? rawDepartments.map((entry) => entry.toString()).where((entry) => entry.trim().isNotEmpty).toList()
        : <String>[];
    return HelpdeskManagedUser(
      username: json['username'] as String? ?? '',
      role: HelpdeskRole.fromString(json['role'] as String? ?? 'editor'),
      department: primaryDepartment,
      departments: departments,
    );
  }
}

String _normalizeHelpdeskUserRole(String? value) {
  switch ((value ?? '').trim().toLowerCase()) {
    case 'admin':
      return 'Admin';
    case 'editor':
      return 'Editor';
    case 'viewer':
      return 'Viewer';
    default:
      return 'Editor';
  }
}

String _normalizeHelpdeskUserStatus(dynamic value) {
  if (value == true) return 'Active';
  if (value == false) return 'Inactive';
  if (value == null) return 'Active';
  final normalized = value?.toString().trim().toLowerCase() ?? '';
  switch (normalized) {
    case '1':
    case 'active':
    case 'פעיל':
    case 'פעילה':
    case 'enabled':
    case 'true':
    case 'yes':
    case 'on':
      return 'Active';
    case '0':
    case 'inactive':
    case 'לא פעיל':
    case 'לא פעילה':
    case 'disabled':
    case 'false':
    case 'no':
    case 'off':
      return 'Inactive';
    default:
      return 'Inactive';
  }
}

/// Helpdesk user for admin CRUD management.
class HelpdeskUser extends Equatable {
  final int id;
  final String username;
  final String? fullName;
  final String phoneNumber;
  final String role;
  final String department;
  final List<String> departments;
  final DateTime? createdAt;
  final String status;

  const HelpdeskUser({
    required this.id,
    required this.username,
    this.fullName,
    required this.phoneNumber,
    required this.role,
    required this.department,
    this.departments = const [],
    this.createdAt,
    required this.status,
  });

  bool get isActive => status == 'Active';

  /// All departments: prefer multi-department list; fall back to single.
  List<String> get allDepartments =>
      departments.isNotEmpty ? departments : (department.isNotEmpty ? [department] : []);

  @override
  List<Object?> get props => [
        id,
        username,
        fullName,
        phoneNumber,
        role,
        department,
        departments,
        createdAt,
        status,
      ];

  factory HelpdeskUser.fromJson(Map<String, dynamic> json) {
    final createdAtRaw =
        json['createdAt'] ?? json['created_at'] ?? json['CreatedAt'];
    final rawFullName =
        json['fullName'] ?? json['full_name'] ?? json['name'] ?? json['displayName'];
    final normalizedFullName = rawFullName?.toString().trim();
    final username = (json['username'] ?? json['Username'] ?? '').toString();
    final phoneNumber = (json['phone'] ?? json['PhoneNumber'] ?? '').toString().trim();
    final primaryDepartment =
        (json['department'] ?? json['departName'] ?? json['Department'] ?? '')
            .toString();
    // Parse multi-department list (preferred) falling back to single dept.
    final rawDepts = json['departments'];
    final List<String> departments;
    if (rawDepts is List && rawDepts.isNotEmpty) {
      departments = rawDepts.map((e) => e.toString()).toList();
    } else if (primaryDepartment.isNotEmpty) {
      departments = [primaryDepartment];
    } else {
      departments = const [];
    }
    return HelpdeskUser(
      id: _asInt(json['id'] ?? json['ID'], fallback: 0),
      username: username,
      fullName: (normalizedFullName != null && normalizedFullName.isNotEmpty)
          ? normalizedFullName
          : null,
      phoneNumber: phoneNumber,
      role: _normalizeHelpdeskUserRole(
        (json['role'] ?? json['Role'])?.toString(),
      ),
      department: primaryDepartment,
      departments: departments,
      createdAt: createdAtRaw is String && createdAtRaw.trim().isNotEmpty
          ? DateTime.tryParse(createdAtRaw)
          : null,
      status: _normalizeHelpdeskUserStatus(json['status'] ?? json['Status']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        if (fullName != null) 'fullName': fullName,
        'phone': phoneNumber,
        'role': role,
        'department': department,
        'departments': allDepartments,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
        'status': status,
      };
}

/// My role in helpdesk
class HelpdeskMyRole extends Equatable {
  final HelpdeskRole role;
  final String department;
  final List<String> departments;

  const HelpdeskMyRole({
    required this.role,
    required this.department,
    this.departments = const [],
  });

  List<String> get allDepartments =>
      departments.isNotEmpty ? departments : (department.isNotEmpty ? [department] : []);

  @override
  List<Object?> get props => [role, department, departments];

  factory HelpdeskMyRole.fromJson(Map<String, dynamic> json) {
    final dept = json['department'] as String? ?? '';
    final rawDepts = json['departments'];
    final List<String> depts;
    if (rawDepts is List && rawDepts.isNotEmpty) {
      depts = rawDepts.map((e) => e.toString()).toList();
    } else if (dept.isNotEmpty) {
      depts = [dept];
    } else {
      depts = const [];
    }
    return HelpdeskMyRole(
      role: HelpdeskRole.fromString(json['role'] as String? ?? 'editor'),
      department: dept,
      departments: depts,
    );
  }
}

/// Helpdesk dashboard data
class HelpdeskDashboard extends Equatable {
  final List<HelpdeskTicket> ongoing;
  final List<HelpdeskTicket> past;
  final List<HelpdeskTicket> assigned;
  final HelpdeskMyRole? myRole;
  final List<HelpdeskTicket>? editorTickets;
  final List<HelpdeskManagedUser>? handlers;

  const HelpdeskDashboard({
    required this.ongoing,
    required this.past,
    required this.assigned,
    this.myRole,
    this.editorTickets,
    this.handlers,
  });

  /// Get all tickets combined
  List<HelpdeskTicket> get tickets => [...ongoing, ...past, ...assigned];

  @override
  List<Object?> get props => [ongoing, past, assigned, myRole, editorTickets, handlers];

  factory HelpdeskDashboard.fromJson(Map<String, dynamic> json) {
    return HelpdeskDashboard(
      ongoing: (json['ongoing'] as List? ?? []).map((e) => HelpdeskTicket.fromJson(e as Map<String, dynamic>)).toList(),
      past: (json['past'] as List? ?? []).map((e) => HelpdeskTicket.fromJson(e as Map<String, dynamic>)).toList(),
      assigned: (json['assigned'] as List? ?? []).map((e) => HelpdeskTicket.fromJson(e as Map<String, dynamic>)).toList(),
      myRole: json['myRole'] != null ? HelpdeskMyRole.fromJson(json['myRole'] as Map<String, dynamic>) : null,
      editorTickets:
          (json['editorTickets'] as List?)?.map((e) => HelpdeskTicket.fromJson(e as Map<String, dynamic>)).toList(),
      handlers:
          (json['handlers'] as List?)?.map((e) => HelpdeskManagedUser.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }
}

/// Helpdesk note
class HelpdeskNote extends Equatable {
  final int id;
  final int ticketId;
  final String authorUsername;
  final String noteText;
  final String? attachmentUrl;
  final DateTime createdAt;

  const HelpdeskNote({
    required this.id,
    required this.ticketId,
    required this.authorUsername,
    required this.noteText,
    this.attachmentUrl,
    required this.createdAt,
  });

  @override
  List<Object?> get props => [id, ticketId, authorUsername, noteText, attachmentUrl, createdAt];

  factory HelpdeskNote.fromJson(Map<String, dynamic> json) {
    return HelpdeskNote(
      id: (json['id'] as num?)?.toInt() ?? 0,
      ticketId: (json['ticketId'] as num?)?.toInt() ?? 0,
      authorUsername: json['authorUsername'] as String? ?? '',
      noteText: json['noteText'] as String? ?? '',
      attachmentUrl: json['attachmentUrl'] as String?,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
    );
  }
}

/// Helpdesk status history entry (API response)
class HelpdeskStatusHistoryEntry extends Equatable {
  final int id;
  final int ticketId;
  final String? oldStatus;
  final String newStatus;
  final String changedBy;
  final DateTime createdAt;

  const HelpdeskStatusHistoryEntry({
    required this.id,
    required this.ticketId,
    this.oldStatus,
    required this.newStatus,
    required this.changedBy,
    required this.createdAt,
  });

  @override
  List<Object?> get props => [id, ticketId, oldStatus, newStatus, changedBy, createdAt];

  factory HelpdeskStatusHistoryEntry.fromJson(Map<String, dynamic> json) {
    return HelpdeskStatusHistoryEntry(
      id: (json['id'] as num?)?.toInt() ?? 0,
      ticketId: (json['ticketId'] as num?)?.toInt() ?? 0,
      oldStatus: (json['oldStatus'] ?? json['old_status']) as String?,
      newStatus: (json['newStatus'] ?? json['new_status']) as String? ?? '',
      changedBy: (json['changedBy'] ?? json['changed_by']) as String? ?? '',
      createdAt: DateTime.tryParse(
              (json['createdAt'] ?? json['created_at']) as String? ?? '') ??
          DateTime.now(),
    );
  }
}

/// Helpdesk handler assignment history entry (API response)
class HelpdeskHandlerHistoryEntry extends Equatable {
  final int id;
  final int ticketId;
  final String? oldHandler;
  final String? newHandler;
  final String changedBy;
  final DateTime createdAt;

  const HelpdeskHandlerHistoryEntry({
    required this.id,
    required this.ticketId,
    this.oldHandler,
    this.newHandler,
    required this.changedBy,
    required this.createdAt,
  });

  @override
  List<Object?> get props => [id, ticketId, oldHandler, newHandler, changedBy, createdAt];

  factory HelpdeskHandlerHistoryEntry.fromJson(Map<String, dynamic> json) {
    return HelpdeskHandlerHistoryEntry(
      id: (json['id'] as num?)?.toInt() ?? 0,
      ticketId: (json['ticketId'] as num?)?.toInt() ?? 0,
      oldHandler: (json['oldHandler'] ?? json['old_handler']) as String?,
      newHandler: (json['newHandler'] ?? json['new_handler']) as String?,
      changedBy: (json['changedBy'] ?? json['changed_by']) as String? ?? '',
      createdAt: DateTime.tryParse(
              (json['createdAt'] ?? json['created_at']) as String? ?? '') ??
          DateTime.now(),
    );
  }
}

/// Department-level user permission entry.
///
/// A department with no permission entries is open to all helpdesk users.
/// When entries are present, only the listed users (plus global Admins) can
/// access that department.
class DepartmentUserPermission extends Equatable {
  final String userId;
  final String role; // 'Admin' | 'Editor' | 'Viewer'

  const DepartmentUserPermission({
    required this.userId,
    required this.role,
  });

  @override
  List<Object?> get props => [userId, role];

  factory DepartmentUserPermission.fromJson(Map<String, dynamic> json) {
    return DepartmentUserPermission(
      userId: _asString(json['userId'] ?? json['user_id']),
      role: _asString(json['role'], fallback: 'Editor'),
    );
  }

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'role': role,
      };

  DepartmentUserPermission copyWith({String? userId, String? role}) {
    return DepartmentUserPermission(
      userId: userId ?? this.userId,
      role: role ?? this.role,
    );
  }
}
