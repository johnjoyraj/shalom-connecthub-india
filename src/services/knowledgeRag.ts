import type { UserWithRoles } from '../types/domain';
import { hasAdminScope } from './permissions';

export type KnowledgeVisibility = 'public' | 'org_member' | 'admin';

export interface KnowledgeChunk {
  id: string;
  appId: string;
  organisationId: string | null;
  visibility: KnowledgeVisibility;
  title: string;
  sourcePath: string;
  content: string;
}

export interface KnowledgeSearchHit extends KnowledgeChunk {
  score: number;
}

const APPROVED_KNOWLEDGE_CHUNKS: KnowledgeChunk[] = [
  {
    id: 'ctx-connecthub-staff',
    appId: 'connecthub',
    organisationId: null,
    visibility: 'public',
    title: 'Staff Connect & CV Privacy Policy',
    sourcePath: 'ai/context/connecthub-india.md',
    content:
      'Staff Connect supports job posts, candidate profiles, and private CVs. Candidate CVs are strictly isolated to the candidate, the hiring employer they applied to, and authorized administrators. AI matching never guarantees candidate qualifications.',
  },
  {
    id: 'ctx-connecthub-property',
    appId: 'connecthub',
    organisationId: null,
    visibility: 'public',
    title: 'Property Connect Address Privacy & Title Disclaimer',
    sourcePath: 'ai/context/connecthub-india.md',
    content:
      'Property Connect enforces address privacy modes (PUBLIC, CITY_LOCALITY_ONLY, ON_APPROVED_VISIT) and restricts documents to the property owner, assigned agent, and admins. Platform verification NEVER constitutes legal property title verification.',
  },
  {
    id: 'ctx-connecthub-school',
    appId: 'connecthub',
    organisationId: null,
    visibility: 'public',
    title: 'School Connect Directory & Admissions',
    sourcePath: 'ai/context/connecthub-india.md',
    content:
      'School Connect covers schools, preschools, and coaching institutes across India with classes, facilities, teaching/non-teaching vacancies, and strict cross-school admin isolation.',
  },
  {
    id: 'ctx-connecthub-finance',
    appId: 'connecthub',
    organisationId: null,
    visibility: 'public',
    title: 'Subscription Plans, GST & UPI Payments',
    sourcePath: 'ai/context/platform-overview.md',
    content:
      'Subscription tiers include Free (₹0/mo, 1 listing), Starter (₹199), Professional (₹499), Business (₹999), and Premium (₹1,999). Intra-state CGST/SGST and inter-state IGST invoices are generated after verified Razorpay or Finance Admin UPI approval (7379325499@ybl).',
  },
  {
    id: 'ctx-org-sample-policy',
    appId: 'connecthub',
    organisationId: 'org-demo-1',
    visibility: 'org_member',
    title: 'Organisation Onboarding SOP',
    sourcePath: 'ai/context/organisation-rules.md',
    content:
      'Organisation Alpha internal SOP: designated hiring managers review shortlisted candidates within 48 hours and log interview status events.',
  },
  {
    id: 'ctx-admin-ai-governance',
    appId: 'connecthub',
    organisationId: null,
    visibility: 'admin',
    title: 'Admin AI Budget & Moderation Governance',
    sourcePath: 'ai/context/security-ai-rules.md',
    content:
      'Administrators govern AI spend via monthly_budget_cap_inr (default ₹800/month), per_user_daily_limit (25/day), feature toggles in ai_settings, and mandatory human review for HIGH-severity moderation flags.',
  },
];

function tokenize(text: string): string[] {
  return text
    .toLowerCase()
    .split(/[^a-z0-9]+/)
    .filter((t) => t.length >= 2);
}

export function isChunkAuthorizedForUser(
  chunk: KnowledgeChunk,
  user: UserWithRoles | null,
  callerOrgIds: string[] = []
): boolean {
  if (chunk.visibility === 'public') return true;
  if (!user) return false;
  if (hasAdminScope(user.roles, 'system') || hasAdminScope(user.roles, 'moderation')) {
    return true;
  }
  if (chunk.visibility === 'org_member' && chunk.organisationId) {
    return callerOrgIds.includes(chunk.organisationId);
  }
  return false;
}

export function searchApprovedKnowledge(
  user: UserWithRoles | null,
  query: string,
  options: {
    callerOrgIds?: string[];
    topK?: number;
    customChunks?: KnowledgeChunk[];
  } = {}
): KnowledgeSearchHit[] {
  const qTokens = tokenize(query);
  if (!qTokens.length) return [];

  const pool = options.customChunks ?? APPROVED_KNOWLEDGE_CHUNKS;
  const callerOrgIds = options.callerOrgIds ?? [];
  const topK = Math.max(1, Math.min(options.topK ?? 3, 8));

  // Mandatory pre-retrieval authorization filter
  const authorized = pool.filter((chunk) => isChunkAuthorizedForUser(chunk, user, callerOrgIds));
  const qSet = new Set(qTokens);

  const scored: KnowledgeSearchHit[] = [];
  for (const chunk of authorized) {
    const cTokens = tokenize(`${chunk.title} ${chunk.content}`);
    const uniqueHits = Array.from(qSet).filter((t) => cTokens.includes(t)).length;
    if (uniqueHits === 0) continue;
    const score = Math.round((uniqueHits / Math.sqrt(cTokens.length + 4)) * 1000) / 1000;
    scored.push({ ...chunk, score });
  }

  return scored.sort((a, b) => b.score - a.score).slice(0, topK);
}
