import '../core/utils/json_utils.dart';
import 'enums.dart';

class SmsWallet {
  const SmsWallet({
    required this.balance,
    required this.totalTopUps,
    required this.totalSpent,
    required this.totalMessages,
    required this.estimatedMessagesRemaining,
  });

  final double balance;
  final double totalTopUps;
  final double totalSpent;
  final int totalMessages;
  final int estimatedMessagesRemaining;

  factory SmsWallet.fromJson(Map<String, dynamic> json) => SmsWallet(
        balance: asDouble(json['balance']),
        totalTopUps: asDouble(json['totalTopUps']),
        totalSpent: asDouble(json['totalSpent']),
        totalMessages: asInt(json['totalMessages']),
        estimatedMessagesRemaining: asInt(json['estimatedMessagesRemaining']),
      );
}

class SmsWalletTransaction {
  const SmsWalletTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.balanceAfter,
    required this.createdAt,
    this.description,
  });

  final String id;
  final String type;
  final double amount;
  final double balanceAfter;
  final DateTime createdAt;
  final String? description;

  factory SmsWalletTransaction.fromJson(Map<String, dynamic> json) =>
      SmsWalletTransaction(
        id: json['id'].toString(),
        type: (json['type'] ?? '').toString(),
        amount: asDouble(json['amount']),
        balanceAfter: asDouble(json['balanceAfter']),
        createdAt: asDate(json['createdAt']),
        description: asStringOrNull(json['description']),
      );
}

class SmsTemplate {
  const SmsTemplate({
    required this.id,
    required this.name,
    required this.content,
    required this.type,
    required this.isSystem,
    required this.isActive,
  });

  final String id;
  final String name;
  final String content;
  final SmsTemplateType type;
  final bool isSystem;
  final bool isActive;

  factory SmsTemplate.fromJson(Map<String, dynamic> json) => SmsTemplate(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        content: (json['content'] ?? '').toString(),
        type: SmsTemplateType.fromWire(json['type'] as String?),
        isSystem: asBool(json['isSystem']),
        isActive: asBool(json['isActive'], true),
      );
}

class SmsCampaign {
  const SmsCampaign({
    required this.id,
    required this.campaignNumber,
    required this.name,
    required this.message,
    required this.status,
    required this.totalRecipients,
    required this.totalSent,
    required this.totalDelivered,
    required this.totalFailed,
    required this.estimatedCost,
    required this.actualCost,
    required this.createdAt,
    this.scheduledAt,
  });

  final String id;
  final String campaignNumber;
  final String name;
  final String message;
  final SmsCampaignStatus status;
  final int totalRecipients;
  final int totalSent;
  final int totalDelivered;
  final int totalFailed;
  final double estimatedCost;
  final double actualCost;
  final DateTime createdAt;
  final DateTime? scheduledAt;

  factory SmsCampaign.fromJson(Map<String, dynamic> json) => SmsCampaign(
        id: json['id'].toString(),
        campaignNumber: (json['campaignNumber'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        message: (json['message'] ?? '').toString(),
        status: SmsCampaignStatus.fromWire(json['status'] as String?),
        totalRecipients: asInt(json['totalRecipients']),
        totalSent: asInt(json['totalSent']),
        totalDelivered: asInt(json['totalDelivered']),
        totalFailed: asInt(json['totalFailed']),
        estimatedCost: asDouble(json['estimatedCost']),
        actualCost: asDouble(json['actualCost']),
        createdAt: asDate(json['createdAt']),
        scheduledAt: asDateOrNull(json['scheduledAt']),
      );
}

class SmsDashboardStats {
  const SmsDashboardStats({
    required this.walletBalance,
    required this.messagesToday,
    required this.messagesThisMonth,
    required this.monthlyDeliveryRate,
    required this.monthlySpend,
  });

  final double walletBalance;
  final int messagesToday;
  final int messagesThisMonth;
  final double monthlyDeliveryRate;
  final double monthlySpend;

  factory SmsDashboardStats.fromJson(Map<String, dynamic> json) =>
      SmsDashboardStats(
        walletBalance: asDouble(json['walletBalance']),
        messagesToday: asInt(json['messagesToday']),
        messagesThisMonth: asInt(json['messagesThisMonth']),
        monthlyDeliveryRate: asDouble(json['monthlyDeliveryRate']),
        monthlySpend: asDouble(json['monthlySpend']),
      );
}

class CustomerSegment {
  const CustomerSegment({
    required this.id,
    required this.name,
    required this.type,
    required this.customerCount,
    required this.isActive,
    this.description,
  });

  final String id;
  final String name;
  final String type;
  final int customerCount;
  final bool isActive;
  final String? description;

  factory CustomerSegment.fromJson(Map<String, dynamic> json) => CustomerSegment(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        type: (json['type'] ?? '').toString(),
        customerCount: asInt(json['customerCount']),
        isActive: asBool(json['isActive'], true),
        description: asStringOrNull(json['description']),
      );
}
