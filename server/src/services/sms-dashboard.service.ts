import { Timestamp } from 'firebase-admin/firestore';
import { getTenantRoot } from '../lib/tenant-context.js';
import { fromCents } from '../lib/money.js';

function smsMessages() {
  return getTenantRoot().collection('sms_messages');
}
function smsWalletRef() {
  return getTenantRoot().collection('sms_wallet').doc('wallet');
}
function smsCampaigns() {
  return getTenantRoot().collection('sms_campaigns');
}
function smsUsageDaily() {
  return getTenantRoot().collection('sms_usage_daily');
}

interface UsageDoc {
  date: Timestamp;
  dateKey: string;
  messagesSent: number;
  messagesDelivered?: number;
  messagesFailed: number;
  totalCostCents: number;
  totalGatewayCostCents?: number;
  profitCents?: number;
}

export const smsDashboardService = {
  async getStats() {
    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const todayTs = Timestamp.fromDate(today);
    const startOfMonth = new Date(today.getFullYear(), today.getMonth(), 1);
    const startOfMonthTs = Timestamp.fromDate(startOfMonth);

    const [walletDoc, todaySnap, monthSnap, recentCampaignsSnap] = await Promise.all([
      smsWalletRef().get(),
      smsMessages()
        .where('createdAt', '>=', todayTs)
        .where('status', '!=', 'QUEUED')
        .get(),
      smsMessages()
        .where('createdAt', '>=', startOfMonthTs)
        .where('status', '!=', 'QUEUED')
        .get(),
      smsCampaigns().orderBy('createdAt', 'desc').limit(5).get(),
    ]);

    let monthDelivered = 0;
    let monthSpendCents = 0;
    for (const d of monthSnap.docs) {
      const data = d.data() as { status: string; chargedAmountCents: number | null };
      if (data.status === 'DELIVERED') monthDelivered++;
      monthSpendCents += data.chargedAmountCents ?? 0;
    }
    const monthMessages = monthSnap.size;
    const deliveryRate = monthMessages > 0 ? Math.round((monthDelivered / monthMessages) * 100) : 0;

    return {
      walletBalance: walletDoc.exists
        ? fromCents((walletDoc.data() as { balanceCents: number }).balanceCents)
        : 0,
      messagesToday: todaySnap.size,
      messagesThisMonth: monthMessages,
      monthlyDeliveryRate: deliveryRate,
      monthlySpend: fromCents(monthSpendCents),
      recentCampaigns: recentCampaignsSnap.docs.map((d) => {
        const data = d.data() as {
          campaignNumber: string;
          name: string;
          status: string;
          totalRecipients: number;
          totalSent: number;
          totalDelivered: number;
          totalFailed: number;
          actualCostCents?: number | null;
          createdAt: Timestamp;
        };
        return {
          id: d.id,
          campaignNumber: data.campaignNumber,
          name: data.name,
          status: data.status,
          totalRecipients: data.totalRecipients,
          totalSent: data.totalSent,
          totalDelivered: data.totalDelivered,
          totalFailed: data.totalFailed,
          actualCost: data.actualCostCents != null ? fromCents(data.actualCostCents) : null,
          createdAt: data.createdAt.toDate(),
        };
      }),
    };
  },

  async getUsage(days = 30) {
    const start = new Date();
    start.setDate(start.getDate() - days);
    start.setHours(0, 0, 0, 0);
    const snap = await smsUsageDaily()
      .where('date', '>=', Timestamp.fromDate(start))
      .orderBy('date', 'asc')
      .get();
    return snap.docs.map((d) => {
      const data = d.data() as UsageDoc;
      return {
        id: d.id,
        date: data.date.toDate(),
        messagesSent: data.messagesSent,
        messagesDelivered: data.messagesDelivered ?? 0,
        messagesFailed: data.messagesFailed,
        totalCost: fromCents(data.totalCostCents),
        totalGatewayCost: data.totalGatewayCostCents != null ? fromCents(data.totalGatewayCostCents) : 0,
        profit: data.profitCents != null ? fromCents(data.profitCents) : 0,
      };
    });
  },

  async getProfitReport() {
    const startOfMonth = new Date();
    startOfMonth.setDate(1);
    startOfMonth.setHours(0, 0, 0, 0);
    const startOfMonthTs = Timestamp.fromDate(startOfMonth);

    const [monthSnap, allSnap] = await Promise.all([
      smsUsageDaily().where('date', '>=', startOfMonthTs).get(),
      smsUsageDaily().get(),
    ]);

    const aggregate = (snap: FirebaseFirestore.QuerySnapshot) => {
      let totalCost = 0;
      let totalGatewayCost = 0;
      let profit = 0;
      let messagesSent = 0;
      let messagesDelivered = 0;
      let messagesFailed = 0;
      for (const d of snap.docs) {
        const data = d.data() as UsageDoc;
        totalCost += data.totalCostCents;
        totalGatewayCost += data.totalGatewayCostCents ?? 0;
        profit += data.profitCents ?? 0;
        messagesSent += data.messagesSent;
        messagesDelivered += data.messagesDelivered ?? 0;
        messagesFailed += data.messagesFailed;
      }
      return {
        totalRevenue: fromCents(totalCost),
        totalGatewayCost: fromCents(totalGatewayCost),
        profit: fromCents(profit),
        messagesSent,
        messagesDelivered,
        messagesFailed,
      };
    };

    return {
      monthly: aggregate(monthSnap),
      allTime: (() => {
        const a = aggregate(allSnap);
        return {
          totalRevenue: a.totalRevenue,
          totalGatewayCost: a.totalGatewayCost,
          profit: a.profit,
          messagesSent: a.messagesSent,
        };
      })(),
    };
  },
};
