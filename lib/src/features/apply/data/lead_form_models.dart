import '../../../core/utils/json_utils.dart';

/// The store-application form — shared by the public `/apply/{token}` page and
/// the console's form builder, so the two can never drift.
///
/// Mirrors `server/src/services/super-admin/lead-form.service.ts`.

/// Field types, wire value → human label (the builder's type dropdown).
const kLeadFieldTypeLabels = <String, String>{
  'TEXT': 'Short text',
  'TEXTAREA': 'Long text',
  'EMAIL': 'Email',
  'PHONE': 'Phone',
  'NUMBER': 'Number',
  'SELECT': 'Choose one',
  'MULTISELECT': 'Choose many',
  'CHECKBOX': 'Yes / no',
  'FILE': 'File upload',
};

/// What each store-creation mapping is called in the builder.
const kLeadMappingLabels = <String, String>{
  'storeName': 'Store name',
  'ownerName': 'Owner name',
  'ownerEmail': 'Owner email',
  'ownerPhone': 'Owner phone',
  'businessType': 'Business type',
};

/// Mappings the server forces to stay required — a store can't be created
/// without them. Mirrors `ALWAYS_REQUIRED` in `lead-form.service.ts`; the
/// builder greys those toggles rather than letting a save silently undo them.
const kLeadAlwaysRequired = <String>{'storeName', 'ownerName', 'ownerEmail'};

/// One question on the application form.
///
/// A field with [mapsTo] set feeds the Add-store wizard, so the server keeps it
/// present, enabled and of a fixed type no matter what the builder sends — the
/// UI mirrors that by locking those controls rather than letting a save fail.
class LeadFormField {
  const LeadFormField({
    required this.id,
    required this.label,
    required this.type,
    required this.required,
    required this.enabled,
    required this.section,
    required this.sortOrder,
    this.placeholder,
    this.helpText,
    this.options = const [],
    this.mapsTo,
  });

  final String id;
  final String label;
  final String type;
  final bool required;
  final bool enabled;
  final String section;
  final int sortOrder;
  final String? placeholder;
  final String? helpText;
  final List<String> options;

  /// Non-null = this answer becomes part of the store when the lead converts.
  final String? mapsTo;

  bool get isLocked => mapsTo != null;
  bool get hasOptions => type == 'SELECT' || type == 'MULTISELECT';

  /// Attachments don't live in `answers` — they're uploaded as they're picked
  /// and stored on the lead, so this type needs its own plumbing everywhere.
  bool get isFile => type == 'FILE';

  factory LeadFormField.fromJson(Map<String, dynamic> json) => LeadFormField(
        id: (json['id'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        type: (json['type'] ?? 'TEXT').toString(),
        required: json['required'] == true,
        enabled: json['enabled'] != false,
        section: (json['section'] ?? '').toString(),
        sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
        placeholder: asStringOrNull(json['placeholder']),
        helpText: asStringOrNull(json['helpText']),
        options: (json['options'] as List? ?? const [])
            .map((o) => o.toString())
            .toList(),
        mapsTo: asStringOrNull(json['mapsTo']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'type': type,
        'required': required,
        'enabled': enabled,
        'section': section,
        'sortOrder': sortOrder,
        'placeholder': placeholder,
        'helpText': helpText,
        'options': options,
        'mapsTo': mapsTo,
      };

  LeadFormField copyWith({
    String? label,
    String? type,
    bool? required,
    bool? enabled,
    String? section,
    int? sortOrder,
    String? placeholder,
    String? helpText,
    List<String>? options,
  }) =>
      LeadFormField(
        id: id,
        label: label ?? this.label,
        type: type ?? this.type,
        required: required ?? this.required,
        enabled: enabled ?? this.enabled,
        section: section ?? this.section,
        sortOrder: sortOrder ?? this.sortOrder,
        placeholder: placeholder ?? this.placeholder,
        helpText: helpText ?? this.helpText,
        options: options ?? this.options,
        mapsTo: mapsTo,
      );
}

/// The whole form definition.
class LeadForm {
  const LeadForm({
    required this.title,
    required this.intro,
    required this.successMessage,
    required this.fields,
    required this.version,
    this.updatedAt,
    this.updatedBy,
  });

  final String title;
  final String intro;
  final String successMessage;
  final List<LeadFormField> fields;
  final int version;
  final DateTime? updatedAt;
  final String? updatedBy;

  /// Fields grouped by section, preserving the order sections first appear in.
  List<({String title, List<LeadFormField> fields})> get sections {
    final order = <String>[];
    final map = <String, List<LeadFormField>>{};
    for (final f in fields) {
      final key = f.section.trim().isEmpty ? 'Details' : f.section.trim();
      if (!map.containsKey(key)) {
        order.add(key);
        map[key] = [];
      }
      map[key]!.add(f);
    }
    return [for (final s in order) (title: s, fields: map[s]!)];
  }

  factory LeadForm.fromJson(Map<String, dynamic> json) => LeadForm(
        title: (json['title'] ?? 'Store application').toString(),
        intro: (json['intro'] ?? '').toString(),
        successMessage: (json['successMessage'] ?? '').toString(),
        fields: (json['fields'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(LeadFormField.fromJson)
            .toList(),
        version: (json['version'] as num?)?.toInt() ?? 1,
        updatedAt: asDateOrNull(json['updatedAt']),
        updatedBy: asStringOrNull(json['updatedBy']),
      );

  LeadForm copyWith({
    String? title,
    String? intro,
    String? successMessage,
    List<LeadFormField>? fields,
  }) =>
      LeadForm(
        title: title ?? this.title,
        intro: intro ?? this.intro,
        successMessage: successMessage ?? this.successMessage,
        fields: fields ?? this.fields,
        version: version,
        updatedAt: updatedAt,
        updatedBy: updatedBy,
      );
}

/// A file the shop attached — nearly always a photo of the menu board, but
/// PDFs, Word documents and spreadsheets are accepted too, because that is
/// what a shop already has lying around.
class LeadAttachment {
  const LeadAttachment({
    required this.id,
    required this.fieldId,
    required this.name,
    required this.contentType,
    required this.size,
    required this.url,
    this.uploadedAt,
  });

  final String id;
  final String fieldId;
  final String name;
  final String contentType;
  final int size;
  final String url;
  final DateTime? uploadedAt;

  bool get isImage => contentType.startsWith('image/');

  bool get isSpreadsheet =>
      contentType.contains('spreadsheet') ||
      contentType.contains('excel') ||
      contentType == 'text/csv';

  bool get isDocument =>
      contentType.contains('word') ||
      contentType.contains('opendocument.text') ||
      contentType == 'application/pdf';

  /// e.g. "2.4 MB" — shown next to the name so an oversized upload is obvious.
  String get readableSize {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(0)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  factory LeadAttachment.fromJson(Map<String, dynamic> json) => LeadAttachment(
        id: (json['id'] ?? '').toString(),
        fieldId: (json['fieldId'] ?? '').toString(),
        name: (json['name'] ?? 'file').toString(),
        contentType: (json['contentType'] ?? '').toString(),
        size: (json['size'] as num?)?.toInt() ?? 0,
        url: (json['url'] ?? '').toString(),
        uploadedAt: asDateOrNull(json['uploadedAt']),
      );
}

/// One milestone on the applicant's progress tracker.
class LeadStatusStep {
  const LeadStatusStep({
    required this.key,
    required this.title,
    required this.done,
    this.at,
  });

  final String key;
  final String title;
  final bool done;
  final DateTime? at;

  factory LeadStatusStep.fromJson(Map<String, dynamic> json) => LeadStatusStep(
        key: (json['key'] ?? '').toString(),
        title: (json['title'] ?? '').toString(),
        done: json['done'] == true,
        at: asDateOrNull(json['at']),
      );
}

/// Where an application stands, in the applicant's own words.
class LeadPublicStatus {
  const LeadPublicStatus({
    required this.stage,
    required this.label,
    required this.message,
    required this.steps,
    required this.closed,
    this.publicNote,
  });

  /// NOT_STARTED | RECEIVED | IN_REVIEW | APPROVED | CLOSED
  final String stage;
  final String label;
  final String message;
  final List<LeadStatusStep> steps;
  final bool closed;

  /// A note staff wrote for the applicant ("we tried calling you Tuesday").
  final String? publicNote;

  bool get isApproved => stage == 'APPROVED';
  bool get notStarted => stage == 'NOT_STARTED';

  factory LeadPublicStatus.fromJson(Map<String, dynamic> json) =>
      LeadPublicStatus(
        stage: (json['stage'] ?? 'NOT_STARTED').toString(),
        label: (json['label'] ?? '').toString(),
        message: (json['message'] ?? '').toString(),
        steps: (json['steps'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(LeadStatusStep.fromJson)
            .toList(),
        closed: json['closed'] == true,
        publicNote: asStringOrNull(json['publicNote']),
      );
}

/// Everything the public `/apply/{token}` page renders in one payload.
class ApplicationView {
  const ApplicationView({
    required this.form,
    required this.status,
    required this.answers,
    required this.attachments,
    required this.submitted,
    required this.editable,
    required this.company,
    required this.name,
  });

  final LeadForm form;
  final LeadPublicStatus status;

  /// Saved answers, or a prefill built from what we already know.
  final Map<String, dynamic> answers;

  /// Files already uploaded, across every FILE question.
  final List<LeadAttachment> attachments;
  final bool submitted;

  /// False once the store exists (or the application was closed) — the form
  /// goes read-only rather than letting someone edit a done deal.
  final bool editable;
  final String company;
  final String name;

  factory ApplicationView.fromJson(Map<String, dynamic> json) => ApplicationView(
        form: LeadForm.fromJson(json['form'] as Map<String, dynamic>? ?? {}),
        status:
            LeadPublicStatus.fromJson(json['status'] as Map<String, dynamic>? ?? {}),
        answers: Map<String, dynamic>.from(
            json['answers'] as Map? ?? const <String, dynamic>{}),
        attachments: (json['attachments'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(LeadAttachment.fromJson)
            .toList(),
        submitted: json['submitted'] == true,
        editable: json['editable'] != false,
        company: (json['company'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
      );
}
