/// Models for Meal programmes (`/api/meal-programmes`), step 2: the register of
/// schools and companies, their programmes, members and guardians. Every field
/// defaults on read.
library;

String _s(dynamic v) => v is String ? v : '';
int _i(dynamic v) => v is num ? v.toInt() : 0;
List<Map<String, dynamic>> _maps(dynamic v) =>
    v is List ? v.whereType<Map<String, dynamic>>().toList() : const [];

class MpSlotPrice {
  const MpSlotPrice({required this.effectiveFrom, required this.priceCents});
  final String effectiveFrom;
  final int priceCents;
}

class MpSlot {
  const MpSlot({required this.id, required this.name, this.prices = const [], this.currentPriceCents});
  final String id;
  final String name;
  final List<MpSlotPrice> prices;

  /// The price in force today, or null when none has started yet.
  final int? currentPriceCents;

  /// The price to show and edit: today's, else the first one scheduled.
  int? get shownPriceCents => currentPriceCents ?? (prices.isEmpty ? null : prices.last.priceCents);

  factory MpSlot.fromJson(Map<String, dynamic> j) => MpSlot(
        id: _s(j['id']),
        name: _s(j['name']),
        prices: _maps(j['prices'])
            .map((p) => MpSlotPrice(effectiveFrom: _s(p['effectiveFrom']), priceCents: _i(p['priceCents'])))
            .toList(),
        currentPriceCents: j['currentPriceCents'] is num ? _i(j['currentPriceCents']) : null,
      );
}

class MpChecklistItem {
  const MpChecklistItem({required this.key, required this.label, required this.done, required this.required, this.detail = ''});
  final String key;
  final String label;
  final bool done;
  final bool required;
  final String detail;
}

class MpProgramme {
  const MpProgramme({
    required this.id,
    required this.institutionId,
    required this.institutionName,
    required this.institutionType,
    required this.name,
    this.status = 'DRAFT',
    this.startDate = '',
    this.endDate,
    this.weekdays = const [1, 2, 3, 4, 5],
    this.slots = const [],
    this.countBasis = 'CHECK_IN',
    this.chargeTrigger = 'COLLECTED',
    this.payer = 'GUARDIAN',
    this.allowAdvance = true,
    this.allowArrears = true,
    this.billingInterval = 'TERM',
    this.cutoffTime,
    this.cutoffDaysBefore = 0,
    this.guaranteedMinimum = 0,
    this.dishes = const [],
    this.signedOffBy,
    this.checklist = const [],
    this.ready = false,
    this.activeMembers = 0,
    this.copiedFromName,
  });

  final String id;
  final String institutionId;
  final String institutionName;
  final String institutionType;
  final String name;
  final String status;
  final String startDate;
  final String? endDate;
  final List<int> weekdays;
  final List<MpSlot> slots;
  final String countBasis;
  final String chargeTrigger;
  final String payer;
  final bool allowAdvance;
  final bool allowArrears;
  final String billingInterval;
  final String? cutoffTime;

  /// The cut-off falls this many days before the meal (0 = the same day).
  final int cutoffDaysBefore;
  final int guaranteedMinimum;

  /// The standing menu staff order from. Switched-off dishes are kept.
  final List<MpDish> dishes;
  final String? signedOffBy;
  final List<MpChecklistItem> checklist;
  final bool ready;
  final int activeMembers;

  /// The programme this one was duplicated from, if it was.
  final String? copiedFromName;

  bool get isSchool => institutionType == 'SCHOOL';
  bool get guardianPays => payer == 'GUARDIAN';
  bool get isDraft => status == 'DRAFT';
  bool get isLive => status == 'ACTIVE';
  bool get countedByOrder => countBasis == 'ORDER';
  List<MpDish> get activeDishes => dishes.where((d) => d.active).toList();

  /// "Class" for a school, "Department" for a company.
  String get groupLabel => isSchool ? 'Class' : 'Department';

  factory MpProgramme.fromJson(Map<String, dynamic> j) {
    final c = j['checklist'] is Map<String, dynamic> ? j['checklist'] as Map<String, dynamic> : const <String, dynamic>{};
    return MpProgramme(
      id: _s(j['id']),
      institutionId: _s(j['institutionId']),
      institutionName: _s(j['institutionName']),
      institutionType: _s(j['institutionType']).isEmpty ? 'SCHOOL' : _s(j['institutionType']),
      name: _s(j['name']),
      status: _s(j['status']).isEmpty ? 'DRAFT' : _s(j['status']),
      startDate: _s(j['startDate']),
      endDate: j['endDate'] as String?,
      weekdays: j['weekdays'] is List ? (j['weekdays'] as List).whereType<num>().map((e) => e.toInt()).toList() : const [1, 2, 3, 4, 5],
      slots: _maps(j['slots']).map(MpSlot.fromJson).toList(),
      countBasis: _s(j['countBasis']).isEmpty ? 'CHECK_IN' : _s(j['countBasis']),
      chargeTrigger: _s(j['chargeTrigger']).isEmpty ? 'COLLECTED' : _s(j['chargeTrigger']),
      payer: _s(j['payer']).isEmpty ? 'GUARDIAN' : _s(j['payer']),
      allowAdvance: j['allowAdvance'] as bool? ?? true,
      allowArrears: j['allowArrears'] as bool? ?? true,
      billingInterval: _s(j['billingInterval']).isEmpty ? 'TERM' : _s(j['billingInterval']),
      cutoffTime: j['cutoffTime'] as String?,
      cutoffDaysBefore: _i(j['cutoffDaysBefore']),
      guaranteedMinimum: _i(j['guaranteedMinimum']),
      dishes: _maps(j['dishes']).map(MpDish.fromJson).toList(),
      signedOffBy: j['signedOffBy'] as String?,
      checklist: _maps(c['items'])
          .map((i) => MpChecklistItem(
                key: _s(i['key']),
                label: _s(i['label']),
                done: i['done'] == true,
                required: i['required'] != false,
                detail: _s(i['detail']),
              ))
          .toList(),
      ready: c['ready'] == true,
      activeMembers: _i(c['activeMembers']),
      copiedFromName: j['copiedFromName'] as String?,
    );
  }
}

class MpDish {
  const MpDish({required this.id, required this.name, this.active = true});
  final String id;
  final String name;
  final bool active;
  factory MpDish.fromJson(Map<String, dynamic> j) =>
      MpDish(id: _s(j['id']), name: _s(j['name']), active: j['active'] != false);
}

class MpInstitution {
  const MpInstitution({
    required this.id,
    required this.name,
    required this.type,
    this.site = '',
    this.contactName = '',
    this.contactPhone = '',
    this.contactEmail = '',
    this.billingName = '',
    this.billingAddress = '',
    this.programmes = const [],
  });
  final String id;
  final String name;
  final String type;
  final String site;
  final String contactName;
  final String contactPhone;
  final String contactEmail;
  final String billingName;
  final String billingAddress;
  final List<MpProgramme> programmes;

  bool get isSchool => type == 'SCHOOL';

  factory MpInstitution.fromJson(Map<String, dynamic> j) => MpInstitution(
        id: _s(j['id']),
        name: _s(j['name']),
        type: _s(j['type']).isEmpty ? 'SCHOOL' : _s(j['type']),
        site: _s(j['site']),
        contactName: _s(j['contactName']),
        contactPhone: _s(j['contactPhone']),
        contactEmail: _s(j['contactEmail']),
        billingName: _s(j['billingName']),
        billingAddress: _s(j['billingAddress']),
        programmes: _maps(j['programmes']).map(MpProgramme.fromJson).toList(),
      );
}

class MpGuardian {
  const MpGuardian({required this.name, required this.phone, this.primary = false});
  final String name;
  final String phone;
  final bool primary;
}

class MpMember {
  const MpMember({
    required this.id,
    required this.name,
    required this.group,
    this.externalId,
    this.status = 'ACTIVE',
    this.guardians = const [],
    this.notes = '',
  });
  final String id;
  final String name;
  final String group;
  final String? externalId;
  final String status;
  final List<MpGuardian> guardians;
  final String notes;

  bool get isActive => status == 'ACTIVE';
  MpGuardian? get primaryGuardian =>
      guardians.isEmpty ? null : guardians.firstWhere((g) => g.primary, orElse: () => guardians.first);

  factory MpMember.fromJson(Map<String, dynamic> j) => MpMember(
        id: _s(j['id']),
        name: _s(j['name']),
        group: _s(j['group']),
        externalId: j['externalId'] as String?,
        status: _s(j['status']).isEmpty ? 'ACTIVE' : _s(j['status']),
        guardians: _maps(j['guardians'])
            .map((g) => MpGuardian(name: _s(g['name']), phone: _s(g['phone']), primary: g['primary'] == true))
            .toList(),
        notes: _s(j['notes']),
      );
}

class MpMemberList {
  const MpMemberList({this.items = const [], this.groups = const [], this.active = 0, this.inactive = 0});
  final List<MpMember> items;
  final List<String> groups;
  final int active;
  final int inactive;

  factory MpMemberList.fromJson(Map<String, dynamic> j) {
    final counts = j['counts'] is Map ? j['counts'] as Map : const {};
    return MpMemberList(
      items: _maps(j['items']).map(MpMember.fromJson).toList(),
      groups: j['groups'] is List ? (j['groups'] as List).whereType<String>().toList() : const [],
      active: _i(counts['active']),
      inactive: _i(counts['inactive']),
    );
  }
}

/// One row of an uploaded list, as read from the file.
class MpImportRow {
  const MpImportRow({
    required this.row,
    required this.name,
    required this.group,
    this.externalId,
    this.guardianName,
    this.guardianPhone,
    this.secondPhone,
  });
  final int row;
  final String name;
  final String group;
  final String? externalId;
  final String? guardianName;
  final String? guardianPhone;
  final String? secondPhone;

  factory MpImportRow.fromJson(Map<String, dynamic> j) => MpImportRow(
        row: _i(j['row']),
        name: _s(j['name']),
        group: _s(j['group']),
        externalId: j['externalId'] as String?,
        guardianName: j['guardianName'] as String?,
        guardianPhone: j['guardianPhone'] as String?,
        secondPhone: j['secondPhone'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'row': row,
        'name': name,
        'group': group,
        if (externalId != null) 'externalId': externalId,
        if (guardianName != null) 'guardianName': guardianName,
        if (guardianPhone != null) 'guardianPhone': guardianPhone,
        if (secondPhone != null) 'secondPhone': secondPhone,
      };
}

class MpFieldChange {
  const MpFieldChange({required this.field, required this.from, required this.to});
  final String field;
  final String from;
  final String to;

  String get label => switch (field) {
        'name' => 'Name',
        'group' => 'Class',
        'externalId' => 'Number',
        'guardianPhone' => 'Parent phone',
        'guardianName' => 'Parent name',
        'status' => 'Status',
        _ => field,
      };
}

/// What the server made of one row: NEW, UNCHANGED, CHANGED, POSSIBLE_DUPLICATE
/// or PROBLEM.
class MpPlannedRow {
  const MpPlannedRow({
    required this.row,
    required this.kind,
    required this.name,
    required this.group,
    this.guardianPhone,
    this.memberId,
    this.memberName,
    this.memberGroup,
    this.changes = const [],
    this.reasons = const [],
    this.duplicateOfRow,
  });
  final int row;
  final String kind;
  final String name;
  final String group;
  final String? guardianPhone;
  final String? memberId;
  final String? memberName;
  final String? memberGroup;
  final List<MpFieldChange> changes;
  final List<String> reasons;
  final int? duplicateOfRow;

  factory MpPlannedRow.fromJson(Map<String, dynamic> j) {
    final v = j['values'] is Map<String, dynamic> ? j['values'] as Map<String, dynamic> : const <String, dynamic>{};
    final m = j['member'] is Map<String, dynamic> ? j['member'] as Map<String, dynamic> : null;
    return MpPlannedRow(
      row: _i(j['row']),
      kind: _s(j['kind']),
      name: _s(v['name']),
      group: _s(v['group']),
      guardianPhone: v['guardianPhone'] as String?,
      memberId: j['memberId'] as String?,
      memberName: m == null ? null : _s(m['name']),
      memberGroup: m == null ? null : _s(m['group']),
      changes: _maps(j['changes'])
          .map((c) => MpFieldChange(field: _s(c['field']), from: _s(c['from']), to: _s(c['to'])))
          .toList(),
      reasons: j['reasons'] is List ? (j['reasons'] as List).whereType<String>().toList() : const [],
      duplicateOfRow: j['duplicateOfRow'] is num ? _i(j['duplicateOfRow']) : null,
    );
  }
}

class MpMissing {
  const MpMissing({required this.memberId, required this.name, required this.group});
  final String memberId;
  final String name;
  final String group;
}

class MpImportPlan {
  const MpImportPlan({this.rows = const [], this.missing = const []});
  final List<MpPlannedRow> rows;
  final List<MpMissing> missing;

  List<MpPlannedRow> of(String kind) => rows.where((r) => r.kind == kind).toList();

  factory MpImportPlan.fromJson(Map<String, dynamic> j) => MpImportPlan(
        rows: _maps(j['rows']).map(MpPlannedRow.fromJson).toList(),
        missing: _maps(j['missing'])
            .map((m) => MpMissing(memberId: _s(m['memberId']), name: _s(m['name']), group: _s(m['group'])))
            .toList(),
      );
}

class MpImportResult {
  const MpImportResult({this.created = 0, this.updated = 0, this.unchanged = 0, this.skipped = 0, this.inactivated = 0});
  final int created;
  final int updated;
  final int unchanged;
  final int skipped;
  final int inactivated;

  factory MpImportResult.fromJson(Map<String, dynamic> j) => MpImportResult(
        created: _i(j['created']),
        updated: _i(j['updated']),
        unchanged: _i(j['unchanged']),
        skipped: _i(j['skipped']),
        inactivated: _i(j['inactivated']),
      );
}

/// GHS from pesewas, for display: 2500 → "GH₵ 25.00".
String mpMoney(int cents) => 'GH₵ ${(cents / 100).toStringAsFixed(2)}';

/// Pesewas from what someone typed ("25", "25.5", "GHS 25.50"), or null.
int? mpParseMoney(String raw) {
  final t = raw.replaceAll(RegExp(r'[^0-9.]'), '');
  if (t.isEmpty) return null;
  final v = double.tryParse(t);
  if (v == null || v < 0) return null;
  return (v * 100).round();
}

/// A member's balance, in pesewas.
class MpStatement {
  const MpStatement({this.advanceCents = 0, this.arrearsCents = 0, this.lastServedDate, this.hasOpeningBalance = false});
  final int advanceCents;
  final int arrearsCents;
  final String? lastServedDate;
  final bool hasOpeningBalance;

  factory MpStatement.fromJson(Map<String, dynamic> j) {
    final b = j['balance'] is Map ? j['balance'] as Map : const {};
    return MpStatement(
      advanceCents: _i(b['advanceCents']),
      arrearsCents: _i(b['arrearsCents']),
      lastServedDate: j['lastServedDate'] as String?,
      hasOpeningBalance: j['hasOpeningBalance'] == true,
    );
  }
}

/// One person a copy from another programme would bring (see `previewCopy`).
class MpCopyRow {
  const MpCopyRow({
    required this.sourceMemberId,
    required this.name,
    required this.group,
    required this.fromGroup,
    this.guardianName,
    this.guardianPhone,
    this.hasPhoto = false,
    this.hasCode = false,
    this.kind = 'NEW',
    this.reasons = const [],
    this.matchName,
    this.matchGroup,
  });
  final String sourceMemberId;
  final String name;

  /// The class on the new programme, after any renaming.
  final String group;
  final String fromGroup;
  final String? guardianName;
  final String? guardianPhone;
  final bool hasPhoto;
  final bool hasCode;

  /// NEW, HERE (already on this programme), MAYBE (looks like someone here) or PROBLEM.
  final String kind;
  final List<String> reasons;
  final String? matchName;
  final String? matchGroup;

  bool get isNew => kind == 'NEW';
  bool get isHere => kind == 'HERE';
  bool get isMaybe => kind == 'MAYBE';

  factory MpCopyRow.fromJson(Map<String, dynamic> j) {
    final m = j['match'] is Map<String, dynamic> ? j['match'] as Map<String, dynamic> : null;
    return MpCopyRow(
      sourceMemberId: _s(j['sourceMemberId']),
      name: _s(j['name']),
      group: _s(j['group']),
      fromGroup: _s(j['fromGroup']),
      guardianName: j['guardianName'] as String?,
      guardianPhone: j['guardianPhone'] as String?,
      hasPhoto: j['hasPhoto'] == true,
      hasCode: j['hasCode'] == true,
      kind: _s(j['kind']).isEmpty ? 'NEW' : _s(j['kind']),
      reasons: (j['reasons'] is List ? (j['reasons'] as List).whereType<String>().toList() : const <String>[]),
      matchName: m == null ? null : _s(m['name']),
      matchGroup: m == null ? null : _s(m['group']),
    );
  }
}

class MpCopyPreview {
  const MpCopyPreview({required this.sourceName, required this.institutionName, this.groups = const [], this.rows = const []});
  final String sourceName;
  final String institutionName;

  /// The source's classes, with how many active people in each.
  final List<({String group, int count})> groups;
  final List<MpCopyRow> rows;

  factory MpCopyPreview.fromJson(Map<String, dynamic> j) {
    final src = j['source'] is Map<String, dynamic> ? j['source'] as Map<String, dynamic> : const <String, dynamic>{};
    return MpCopyPreview(
      sourceName: _s(src['name']),
      institutionName: _s(src['institutionName']),
      groups: _maps(j['groups']).map((g) => (group: _s(g['group']), count: _i(g['count']))).toList(),
      rows: _maps(j['rows']).map(MpCopyRow.fromJson).toList(),
    );
  }
}

class MpCopyResult {
  const MpCopyResult({this.created = 0, this.alreadyHere = 0, this.skipped = 0, this.photos = 0});
  final int created;
  final int alreadyHere;
  final int skipped;
  final int photos;
  factory MpCopyResult.fromJson(Map<String, dynamic> j) => MpCopyResult(
        created: _i(j['created']),
        alreadyHere: _i(j['alreadyHere']),
        skipped: _i(j['skipped']),
        photos: _i(j['photos']),
      );
}
