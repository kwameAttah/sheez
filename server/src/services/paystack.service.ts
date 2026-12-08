import axios from 'axios';
import crypto from 'crypto';

const PAYSTACK_BASE_URL = 'https://api.paystack.co';

interface InitializeTransactionInput {
  email: string;
  amount: number; // In GHS (will be converted to pesewas)
  reference: string;
  callbackUrl: string;
  secretKey: string;
  metadata?: Record<string, any>;
}

interface InitializeTransactionResult {
  success: boolean;
  authorizationUrl?: string;
  accessCode?: string;
  reference?: string;
  errorMessage?: string;
}

interface VerifyTransactionResult {
  success: boolean;
  status?: string;
  amount?: number; // In GHS
  reference?: string;
  paidAt?: string;
  channel?: string;
  errorMessage?: string;
}

interface GetBalanceResult {
  success: boolean;
  /** Spendable balance in pesewas, as Paystack reports it. */
  availableCents?: number;
  currency?: string;
  errorMessage?: string;
}

/** Ghana mobile-money provider codes Paystack uses as `bank_code`. */
export type MomoNetwork = 'MTN' | 'VOD' | 'ATL';

interface CreateTransferRecipientInput {
  name: string;
  phone: string;
  network: MomoNetwork;
  secretKey: string;
}

interface CreateTransferRecipientResult {
  success: boolean;
  recipientCode?: string;
  errorMessage?: string;
}

interface InitiateTransferInput {
  recipientCode: string;
  amountCents: number; // pesewas — the exact amount to send
  reference: string;
  reason?: string;
  secretKey: string;
}

interface InitiateTransferResult {
  success: boolean;
  transferCode?: string;
  reference?: string;
  status?: string; // Paystack transfer status: "pending" | "success" | "otp" | ...
  errorMessage?: string;
}

interface FetchTransferResult {
  success: boolean;
  /** Paystack transfer status: "success" | "pending" | "failed" | "reversed" | "otp" | "abandoned" | ... */
  status?: string;
  transferCode?: string;
  reference?: string;
  /** True when Paystack has no record of this transfer (it never reached them). */
  notFound?: boolean;
  errorMessage?: string;
}

export const paystackService = {
  async initializeTransaction(input: InitializeTransactionInput): Promise<InitializeTransactionResult> {
    try {
      const response = await axios.post(
        `${PAYSTACK_BASE_URL}/transaction/initialize`,
        {
          email: input.email,
          amount: Math.round(input.amount * 100), // Convert GHS to pesewas
          reference: input.reference,
          callback_url: input.callbackUrl,
          currency: 'GHS',
          metadata: input.metadata,
        },
        {
          headers: {
            Authorization: `Bearer ${input.secretKey}`,
            'Content-Type': 'application/json',
          },
          timeout: 30000,
        }
      );

      const data = response.data;

      if (data.status) {
        return {
          success: true,
          authorizationUrl: data.data.authorization_url,
          accessCode: data.data.access_code,
          reference: data.data.reference,
        };
      }

      return {
        success: false,
        errorMessage: data.message || 'Failed to initialize transaction',
      };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Paystack error',
      };
    }
  },

  async verifyTransaction(reference: string, secretKey: string): Promise<VerifyTransactionResult> {
    try {
      const response = await axios.get(
        `${PAYSTACK_BASE_URL}/transaction/verify/${encodeURIComponent(reference)}`,
        {
          headers: {
            Authorization: `Bearer ${secretKey}`,
          },
          timeout: 15000,
        }
      );

      const data = response.data;

      if (data.status && data.data) {
        return {
          success: data.data.status === 'success',
          status: data.data.status,
          amount: data.data.amount / 100, // Convert pesewas to GHS
          reference: data.data.reference,
          paidAt: data.data.paid_at,
          channel: data.data.channel,
        };
      }

      return {
        success: false,
        errorMessage: data.message || 'Verification failed',
      };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message,
      };
    }
  },

  /**
   * The account's spendable Paystack balance — the pot every transfer is drawn
   * from (`source: 'balance'`). NOT the same money as the collections you have
   * taken: Paystack Ghana auto-settles collections to the business's bank account
   * unless it is on "Manual payouts", in which case this stays at zero and every
   * transfer is rejected with "Your balance is not enough to fulfil this request".
   *
   * Never throws — an unreadable balance is a `success: false`, so callers can
   * decide whether to fail open (the sweep does).
   */
  async getBalance(secretKey: string, currency = 'GHS'): Promise<GetBalanceResult> {
    try {
      const response = await axios.get(`${PAYSTACK_BASE_URL}/balance`, {
        headers: { Authorization: `Bearer ${secretKey}` },
        timeout: 15000,
      });

      const data = response.data;
      const rows: any[] = data?.data ?? [];
      if (!data.status || rows.length === 0) {
        return { success: false, errorMessage: data?.message || 'Could not read the balance' };
      }

      // Multi-currency accounts return a row per currency. If the one we asked for is
      // absent, say so — do NOT fall back to another currency's row. The caller
      // compares this against pesewas, and a NGN figure passed off as GHS is a wrong
      // number, which is worse than no number: it could green-light a transfer the
      // account cannot fund, or block one it can.
      const row = rows.find((b) => b.currency === currency);
      if (!row) {
        return {
          success: false,
          errorMessage: `No ${currency} balance on this Paystack account (found: ${rows
            .map((b) => b.currency)
            .join(', ')})`,
        };
      }
      return {
        success: true,
        availableCents: row.balance ?? 0,
        currency: row.currency ?? currency,
      };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Paystack balance error',
      };
    }
  },

  /**
   * Refund a settled transaction (fully, or partially via `amountCents` —
   * pesewas, which equal our stored GHS cents). Paystack processes refunds
   * asynchronously; a success here means the refund was accepted.
   */
  async refundTransaction(input: {
    transactionReference: string;
    amountCents?: number;
    secretKey: string;
  }): Promise<{ success: boolean; refundReference?: string; status?: string; errorMessage?: string }> {
    try {
      const response = await axios.post(
        `${PAYSTACK_BASE_URL}/refund`,
        {
          transaction: input.transactionReference,
          ...(input.amountCents !== undefined ? { amount: Math.round(input.amountCents) } : {}),
          currency: 'GHS',
        },
        {
          headers: {
            Authorization: `Bearer ${input.secretKey}`,
            'Content-Type': 'application/json',
          },
          timeout: 30000,
        }
      );

      const data = response.data;
      if (data.status) {
        return {
          success: true,
          refundReference: data.data?.id != null ? String(data.data.id) : undefined,
          status: data.data?.status,
        };
      }
      return { success: false, errorMessage: data.message || 'Refund failed' };
    } catch (error: any) {
      return {
        success: false,
        errorMessage: error.response?.data?.message || error.message || 'Paystack refund error',
      };
    }
  },

  /**
   * Register a mobile-money payout destination as a Paystack transfer
   * recipient. Returns the `recipient_code` used later by `initiateTransfer`.
   * For Ghana momo the provider code (MTN/VOD/ATL) doubles as the bank code and
   * the phone number is the account number.
   */
  async createTransferRecipient(
    input: CreateTransferRecipientInput,
  ): Promise<CreateTransferRecipientResult> {
    try {
      const response = await axios.post(
        `${PAYSTACK_BASE_URL}/transferrecipient`,
        {
          type: 'mobile_money',
          name: input.name,
          account_number: input.phone,
          bank_code: input.network,
          currency: 'GHS',
        },
        {
          headers: {
            Authorization: `Bearer ${input.secretKey}`,
            'Content-Type': 'application/json',
          },
          timeout: 30000,
        },
      );

      const data = response.data;
      if (data.status && data.data?.recipient_code) {
        return { success: true, recipientCode: data.data.recipient_code };
      }
      return {
        success: false,
        errorMessage: data.message || 'Failed to create transfer recipient',
      };
    } catch (error: any) {
      return {
        success: false,
        errorMessage:
          error.response?.data?.message || error.message || 'Paystack recipient error',
      };
    }
  },

  /**
   * Initiate a transfer from the account's Paystack balance to a previously
   * created recipient. `amountCents` is pesewas. The real outcome is confirmed
   * asynchronously by the `transfer.success` / `transfer.failed` webhook; a
   * success here only means Paystack accepted the request (status is typically
   * "pending", or "otp" if transfer OTP is still enabled on the account).
   */
  async initiateTransfer(input: InitiateTransferInput): Promise<InitiateTransferResult> {
    try {
      const response = await axios.post(
        `${PAYSTACK_BASE_URL}/transfer`,
        {
          source: 'balance',
          amount: Math.round(input.amountCents),
          recipient: input.recipientCode,
          reference: input.reference,
          currency: 'GHS',
          reason: input.reason,
        },
        {
          headers: {
            Authorization: `Bearer ${input.secretKey}`,
            'Content-Type': 'application/json',
          },
          timeout: 30000,
        },
      );

      const data = response.data;
      if (data.status && data.data) {
        return {
          success: true,
          transferCode: data.data.transfer_code,
          reference: data.data.reference,
          status: data.data.status,
        };
      }
      return { success: false, errorMessage: data.message || 'Transfer failed' };
    } catch (error: any) {
      return {
        success: false,
        errorMessage:
          error.response?.data?.message || error.message || 'Paystack transfer error',
      };
    }
  },

  /**
   * Read the CURRENT status of a transfer straight from Paystack — the
   * reconciliation counterpart to the `transfer.success`/`failed` webhook.
   *
   * The webhook is the primary finaliser, but it is a single delivery: Paystack
   * only emits it for events the integration is subscribed to, does not retry it
   * forever, and a transient error while handling one drops it. Any of those
   * strands a payout at PENDING for good, because nothing else ever settles the
   * ledger. Polling this endpoint lets the ledger self-heal from Paystack's own
   * authoritative record.
   *
   * Prefers the transfer code (`GET /transfer/:code`); falls back to our own
   * reference (`GET /transfer/verify/:reference`), which also recovers the rare
   * case where Paystack accepted a transfer but our process died before it stored
   * the returned code. A 404 (Paystack has never heard of it) comes back as
   * `notFound`, distinct from a generic error, so the caller can tell "never sent"
   * from "could not check right now". Never throws.
   */
  async fetchTransferStatus(input: {
    transferCode?: string | null;
    reference?: string | null;
    secretKey: string;
  }): Promise<FetchTransferResult> {
    const path = input.transferCode
      ? `/transfer/${encodeURIComponent(input.transferCode)}`
      : input.reference
        ? `/transfer/verify/${encodeURIComponent(input.reference)}`
        : null;
    if (!path) {
      return { success: false, errorMessage: 'No transfer code or reference to look up' };
    }
    try {
      const response = await axios.get(`${PAYSTACK_BASE_URL}${path}`, {
        headers: { Authorization: `Bearer ${input.secretKey}` },
        timeout: 15000,
      });
      const data = response.data;
      if (data.status && data.data) {
        return {
          success: true,
          status: data.data.status,
          transferCode: data.data.transfer_code,
          reference: data.data.reference,
        };
      }
      return { success: false, errorMessage: data.message || 'Could not read the transfer' };
    } catch (error: any) {
      const httpStatus = error.response?.status;
      const msg =
        error.response?.data?.message || error.message || 'Paystack transfer lookup error';
      // A 404 (or an explicit "not found" message) means Paystack has no record of
      // this transfer — meaningfully different from an outage, and the only case in
      // which a caller may safely conclude the money never moved.
      if (httpStatus === 404 || /transfer not found|not found/i.test(String(msg))) {
        return { success: false, notFound: true, errorMessage: msg };
      }
      return { success: false, errorMessage: msg };
    }
  },

  verifyWebhookSignature(body: string, signature: string, secretKey: string): boolean {
    const hash = crypto
      .createHmac('sha512', secretKey)
      .update(body)
      .digest('hex');
    return hash === signature;
  },
};
