const RETRYABLE_CODES = new Set(['P1001', 'P1002', 'P1008', 'P1017']);

export async function withRetry<T>(
  fn: () => Promise<T>,
  { maxAttempts = 3, baseDelayMs = 200, maxDelayMs = 2000 } = {}
): Promise<T> {
  for (let attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      return await fn();
    } catch (error: any) {
      if (!RETRYABLE_CODES.has(error?.code) || attempt === maxAttempts) throw error;
      const delay = Math.min(baseDelayMs * 2 ** (attempt - 1), maxDelayMs);
      console.warn(`[retry] ${error.code} — attempt ${attempt}/${maxAttempts}, waiting ${delay}ms`);
      await new Promise(r => setTimeout(r, delay));
    }
  }
  throw new Error('unreachable');
}
