import '../core/utils/json_utils.dart';
import 'enums.dart';

class StoreSettings {
  const StoreSettings({
    required this.id,
    required this.name,
    required this.currency,
    required this.currencySymbol,
    required this.taxRate,
    required this.taxEnabled,
    this.address,
    this.phone,
    this.email,
    this.logo,
    this.receiptHeader,
    this.receiptFooter,
    this.showLogoOnReceipt = false,
    this.posShowOrderType = true,
    this.posDefaultOrderType = OrderType.dineIn,
    this.posShowTableSelect = false,
    this.posShowKitchenNotes = false,
    this.posShowCustomer = false,
    this.posShowPaymentMethod = true,
    this.posDefaultPayment = PaymentMethod.cash,
    this.posShowSplitPayment = false,
    this.posShowSmsReceipt = false,
    this.posPrintReceipt = true,
    this.posShowSalesTotal = true,
    this.kitchenRecipesEnabled = false,
    this.modifiersEnabled = false,
  });

  final String id;
  final String name;
  final String currency;
  final String currencySymbol;
  final double taxRate;
  final bool taxEnabled;
  final String? address;
  final String? phone;
  final String? email;
  final String? logo;
  final String? receiptHeader;
  final String? receiptFooter;
  final bool showLogoOnReceipt;
  final bool posShowOrderType;
  final OrderType posDefaultOrderType;
  final bool posShowTableSelect;
  final bool posShowKitchenNotes;
  final bool posShowCustomer;
  final bool posShowPaymentMethod;
  final PaymentMethod posDefaultPayment;
  final bool posShowSplitPayment;
  final bool posShowSmsReceipt;
  final bool posPrintReceipt;
  final bool posShowSalesTotal;
  final bool kitchenRecipesEnabled;
  final bool modifiersEnabled;

  factory StoreSettings.fromJson(Map<String, dynamic> json) => StoreSettings(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'goFoodBase').toString(),
        currency: (json['currency'] ?? 'GHS').toString(),
        currencySymbol: (json['currencySymbol'] ?? '₵').toString(),
        taxRate: asDouble(json['taxRate']),
        taxEnabled: asBool(json['taxEnabled']),
        address: asStringOrNull(json['address']),
        phone: asStringOrNull(json['phone']),
        email: asStringOrNull(json['email']),
        logo: asStringOrNull(json['logo']),
        receiptHeader: asStringOrNull(json['receiptHeader']),
        receiptFooter: asStringOrNull(json['receiptFooter']),
        showLogoOnReceipt: asBool(json['showLogoOnReceipt']),
        posShowOrderType: asBool(json['posShowOrderType'], true),
        posDefaultOrderType:
            OrderType.fromWire(json['posDefaultOrderType'] as String?),
        posShowTableSelect: asBool(json['posShowTableSelect']),
        posShowKitchenNotes: asBool(json['posShowKitchenNotes']),
        posShowCustomer: asBool(json['posShowCustomer']),
        posShowPaymentMethod: asBool(json['posShowPaymentMethod'], true),
        posDefaultPayment:
            PaymentMethod.fromWire(json['posDefaultPayment'] as String?),
        posShowSplitPayment: asBool(json['posShowSplitPayment']),
        posShowSmsReceipt: asBool(json['posShowSmsReceipt']),
        posPrintReceipt: asBool(json['posPrintReceipt'], true),
        posShowSalesTotal: asBool(json['posShowSalesTotal'], true),
        kitchenRecipesEnabled: asBool(json['kitchenRecipesEnabled']),
        modifiersEnabled: asBool(json['modifiersEnabled']),
      );
}
