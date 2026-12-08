import type { AiProviderConfig } from './super-admin/platform-config.service.js';
import { AppError } from '../middleware/errorHandler.js';

export interface OcrImage {
  buffer: Buffer;
  mimeType: string;
}

export interface ExtractedCustomer {
  name: string;
  phone: string;
}

const EXTRACTION_PROMPT = `You are a data-extraction assistant. The image(s) contain a list of customers — for example a handwritten or printed sheet, a contact list, or a table. Read every customer you can.
Return ONLY a JSON object with this exact shape: {"rows":[{"name": string, "phone": string}]}.
- "name": the customer's full name.
- "phone": their phone number, digits only (you may keep a single leading "+").
Do not include any commentary, explanation, markdown, or code fences. If a row is unreadable, omit it. If there are no customers, return {"rows":[]}.`;

// Variable specifier keeps TypeScript from requiring the optional SDKs at
// compile time; they are resolved at runtime once installed.
function loadModule(name: string): Promise<any> {
  return import(name);
}

function normalizePhone(value: unknown): string {
  if (value == null) return '';
  return String(value).trim().replace(/[^\d+]/g, '');
}

function parseRows(text: string): ExtractedCustomer[] {
  let cleaned = (text || '').trim();
  // Strip markdown code fences if the model wrapped its output.
  if (cleaned.startsWith('```')) {
    cleaned = cleaned.replace(/^```(?:json)?/i, '').replace(/```\s*$/, '').trim();
  }
  // Fall back to the first JSON-looking span if there is stray prose.
  if (!cleaned.startsWith('{') && !cleaned.startsWith('[')) {
    const start = cleaned.search(/[[{]/);
    if (start >= 0) cleaned = cleaned.slice(start);
  }

  let parsed: any;
  try {
    parsed = JSON.parse(cleaned);
  } catch {
    throw new AppError(422, 'AI provider returned output that could not be parsed');
  }

  const arr = Array.isArray(parsed)
    ? parsed
    : Array.isArray(parsed?.rows)
      ? parsed.rows
      : null;
  if (!arr) {
    throw new AppError(422, 'AI provider returned an unexpected shape');
  }

  const out: ExtractedCustomer[] = [];
  for (const item of arr) {
    if (!item || typeof item !== 'object') continue;
    const name = typeof item.name === 'string' ? item.name.trim() : '';
    const phone = normalizePhone(item.phone);
    if (!name && !phone) continue;
    out.push({ name, phone });
  }
  return out;
}

async function extractOpenAI(images: OcrImage[], cfg: AiProviderConfig): Promise<string> {
  const OpenAI = (await loadModule('openai')).default;
  const client = new OpenAI({ apiKey: cfg.apiKey });
  const content = [
    { type: 'text', text: EXTRACTION_PROMPT },
    ...images.map((img) => ({
      type: 'image_url',
      image_url: { url: `data:${img.mimeType};base64,${img.buffer.toString('base64')}` },
    })),
  ];
  const resp = await client.chat.completions.create({
    model: cfg.model,
    max_tokens: 4096,
    response_format: { type: 'json_object' },
    messages: [{ role: 'user', content }],
  });
  return resp.choices?.[0]?.message?.content ?? '';
}

async function extractAnthropic(images: OcrImage[], cfg: AiProviderConfig): Promise<string> {
  const Anthropic = (await loadModule('@anthropic-ai/sdk')).default;
  const client = new Anthropic({ apiKey: cfg.apiKey });
  const content = [
    ...images.map((img) => ({
      type: 'image',
      source: { type: 'base64', media_type: img.mimeType, data: img.buffer.toString('base64') },
    })),
    { type: 'text', text: EXTRACTION_PROMPT },
  ];
  const resp = await client.messages.create({
    model: cfg.model,
    max_tokens: 4096,
    messages: [{ role: 'user', content }],
  });
  return (resp.content ?? [])
    .filter((c: any) => c.type === 'text')
    .map((c: any) => c.text)
    .join('');
}

async function extractGemini(images: OcrImage[], cfg: AiProviderConfig): Promise<string> {
  const { GoogleGenerativeAI } = await loadModule('@google/generative-ai');
  const genAI = new GoogleGenerativeAI(cfg.apiKey);
  const model = genAI.getGenerativeModel({ model: cfg.model });
  const parts = [
    { text: EXTRACTION_PROMPT },
    ...images.map((img) => ({
      inlineData: { mimeType: img.mimeType, data: img.buffer.toString('base64') },
    })),
  ];
  const resp = await model.generateContent(parts);
  return resp.response.text();
}

async function pingOpenAI(cfg: AiProviderConfig): Promise<void> {
  const OpenAI = (await loadModule('openai')).default;
  const client = new OpenAI({ apiKey: cfg.apiKey });
  await client.chat.completions.create({
    model: cfg.model,
    max_tokens: 1,
    messages: [{ role: 'user', content: 'ping' }],
  });
}

async function pingAnthropic(cfg: AiProviderConfig): Promise<void> {
  const Anthropic = (await loadModule('@anthropic-ai/sdk')).default;
  const client = new Anthropic({ apiKey: cfg.apiKey });
  await client.messages.create({
    model: cfg.model,
    max_tokens: 1,
    messages: [{ role: 'user', content: 'ping' }],
  });
}

async function pingGemini(cfg: AiProviderConfig): Promise<void> {
  const { GoogleGenerativeAI } = await loadModule('@google/generative-ai');
  const genAI = new GoogleGenerativeAI(cfg.apiKey);
  const model = genAI.getGenerativeModel({ model: cfg.model });
  await model.generateContent('ping');
}

export const ocrService = {
  /**
   * Run the super-admin-configured vision provider over the given images and
   * return the customers it could read. Throws AppError(422) on bad output.
   */
  async extractCustomers(images: OcrImage[], cfg: AiProviderConfig): Promise<ExtractedCustomer[]> {
    if (!cfg.isEnabled || !cfg.apiKey) {
      throw new AppError(409, 'AI provider is not configured. Ask a platform owner to set it up.');
    }
    if (!cfg.model) {
      throw new AppError(409, 'AI provider model is not configured.');
    }
    if (images.length === 0) {
      throw new AppError(400, 'No images provided');
    }

    let text: string;
    try {
      switch (cfg.provider) {
        case 'OPENAI':
          text = await extractOpenAI(images, cfg);
          break;
        case 'ANTHROPIC':
          text = await extractAnthropic(images, cfg);
          break;
        case 'GEMINI':
          text = await extractGemini(images, cfg);
          break;
        default:
          throw new AppError(409, `Unsupported AI provider: ${cfg.provider}`);
      }
    } catch (err: any) {
      if (err instanceof AppError) throw err;
      throw new AppError(502, `AI provider request failed: ${err?.message || 'unknown error'}`);
    }

    return parseRows(text);
  },

  /** Lightweight credential check used by the super-admin "Test" button. */
  async testProvider(cfg: AiProviderConfig): Promise<{ success: boolean; message: string }> {
    try {
      switch (cfg.provider) {
        case 'OPENAI':
          await pingOpenAI(cfg);
          break;
        case 'ANTHROPIC':
          await pingAnthropic(cfg);
          break;
        case 'GEMINI':
          await pingGemini(cfg);
          break;
        default:
          return { success: false, message: `Unsupported AI provider: ${cfg.provider}` };
      }
      return { success: true, message: 'AI provider credentials are valid' };
    } catch (err: any) {
      return { success: false, message: err?.message || 'Failed to reach AI provider' };
    }
  },
};
