import '../core/utils/json_utils.dart';

class CreditWallet {
  const CreditWallet({
    required this.balance,
    required this.totalPurchased,
    required this.totalUsed,
  });

  final double balance;
  final double totalPurchased;
  final double totalUsed;

  factory CreditWallet.fromJson(Map<String, dynamic> json) => CreditWallet(
        balance: asDouble(json['balance']),
        totalPurchased: asDouble(json['totalPurchased']),
        totalUsed: asDouble(json['totalUsed']),
      );
}

class CreditTransaction {
  const CreditTransaction({
    required this.id,
    required this.type,
    required this.amount,
    required this.createdAt,
    this.description,
  });

  final String id;
  final String type;
  final double amount;
  final DateTime createdAt;
  final String? description;

  factory CreditTransaction.fromJson(Map<String, dynamic> json) =>
      CreditTransaction(
        id: json['id'].toString(),
        type: (json['type'] ?? '').toString(),
        amount: asDouble(json['amount']),
        createdAt: asDate(json['createdAt']),
        description: asStringOrNull(json['description']),
      );
}

class CreditPackage {
  const CreditPackage({
    required this.id,
    required this.name,
    required this.credits,
    required this.price,
  });

  final String id;
  final String name;
  final double credits;
  final double price;

  factory CreditPackage.fromJson(Map<String, dynamic> json) => CreditPackage(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        credits: asDouble(json['credits']),
        price: asDouble(json['price']),
      );
}
