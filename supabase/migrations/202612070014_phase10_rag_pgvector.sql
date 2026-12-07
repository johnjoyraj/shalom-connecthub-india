-- ============================================================================
-- SHALOM CONNECTHUB INDIA — Phase 10: Permission-Filtered RAG (pgvector)
-- ============================================================================
CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS public.ai_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  app_id text NOT NULL DEFAULT 'connecthub',
  organisation_id uuid REFERENCES public.organisations(id) ON DELETE CASCADE,
  visibility text NOT NULL CHECK (visibility IN ('public', 'org_member', 'admin')),
  title text NOT NULL,
  source_path text NOT NULL,
  mime_type text NOT NULL CHECK (mime_type IN ('text/markdown', 'text/plain', 'application/json', 'application/pdf')),
  content_sha256 text NOT NULL,
  retention_days integer NOT NULL DEFAULT 365 CHECK (retention_days > 0),
  expires_at timestamptz,
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT timezone('utc', now()),
  updated_at timestamptz NOT NULL DEFAULT timezone('utc', now()),
  UNIQUE (app_id, source_path, content_sha256)
);

DROP TRIGGER IF EXISTS trg_ai_documents_updated_at ON public.ai_documents;
CREATE TRIGGER trg_ai_documents_updated_at
  BEFORE UPDATE ON public.ai_documents
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE IF NOT EXISTS public.ai_chunks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_id uuid NOT NULL REFERENCES public.ai_documents(id) ON DELETE CASCADE,
  app_id text NOT NULL DEFAULT 'connecthub',
  organisation_id uuid REFERENCES public.organisations(id) ON DELETE CASCADE,
  visibility text NOT NULL CHECK (visibility IN ('public', 'org_member', 'admin')),
  chunk_index integer NOT NULL CHECK (chunk_index >= 0),
  heading text,
  content text NOT NULL,
  token_estimate integer NOT NULL DEFAULT 0,
  embedding vector(768),
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT timezone('utc', now()),
  UNIQUE (document_id, chunk_index)
);

CREATE INDEX IF NOT EXISTS idx_ai_chunks_scope
  ON public.ai_chunks (app_id, visibility, organisation_id);

CREATE INDEX IF NOT EXISTS idx_ai_chunks_embedding_hnsw
  ON public.ai_chunks USING hnsw (embedding vector_cosine_ops);

ALTER TABLE public.ai_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ai_chunks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS ai_documents_read_policy ON public.ai_documents;
CREATE POLICY ai_documents_read_policy ON public.ai_documents
  FOR SELECT
  USING (
    is_active = true
    AND (expires_at IS NULL OR expires_at > timezone('utc', now()))
    AND (
      visibility = 'public'
      OR (
        visibility = 'org_member'
        AND auth.uid() IS NOT NULL
        AND organisation_id IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM public.organisation_members om
          WHERE om.organisation_id = ai_documents.organisation_id
            AND om.user_id = auth.uid()
            AND om.status = 'ACTIVE'
        )
      )
      OR (
        visibility = 'admin'
        AND auth.uid() IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM public.user_roles ur
          WHERE ur.user_id = auth.uid()
            AND ur.is_active = true
            AND ur.role IN ('super_admin', 'admin_moderation', 'admin_finance', 'admin_system')
        )
      )
    )
  );

DROP POLICY IF EXISTS ai_chunks_read_policy ON public.ai_chunks;
CREATE POLICY ai_chunks_read_policy ON public.ai_chunks
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM public.ai_documents d
      WHERE d.id = ai_chunks.document_id
        AND d.is_active = true
        AND (d.expires_at IS NULL OR d.expires_at > timezone('utc', now()))
    )
    AND (
      visibility = 'public'
      OR (
        visibility = 'org_member'
        AND auth.uid() IS NOT NULL
        AND organisation_id IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM public.organisation_members om
          WHERE om.organisation_id = ai_chunks.organisation_id
            AND om.user_id = auth.uid()
            AND om.status = 'ACTIVE'
        )
      )
      OR (
        visibility = 'admin'
        AND auth.uid() IS NOT NULL
        AND EXISTS (
          SELECT 1 FROM public.user_roles ur
          WHERE ur.user_id = auth.uid()
            AND ur.is_active = true
            AND ur.role IN ('super_admin', 'admin_moderation', 'admin_finance', 'admin_system')
        )
      )
    )
  );

CREATE OR REPLACE FUNCTION public.match_ai_chunks(
  query_embedding vector(768),
  filter_app_id text DEFAULT 'connecthub',
  filter_org_id uuid DEFAULT NULL,
  match_count integer DEFAULT 5
)
RETURNS TABLE (
  chunk_id uuid,
  document_id uuid,
  title text,
  source_path text,
  heading text,
  content text,
  similarity double precision
)
LANGUAGE sql
STABLE
AS $$
  SELECT
    c.id AS chunk_id,
    c.document_id,
    d.title,
    d.source_path,
    c.heading,
    c.content,
    1 - (c.embedding <=> query_embedding) AS similarity
  FROM public.ai_chunks c
  JOIN public.ai_documents d ON d.id = c.document_id
  WHERE d.is_active = true
    AND (d.expires_at IS NULL OR d.expires_at > timezone('utc', now()))
    AND (filter_app_id IS NULL OR c.app_id = filter_app_id)
    AND (filter_org_id IS NULL OR c.organisation_id IS NULL OR c.organisation_id = filter_org_id)
  ORDER BY c.embedding <=> query_embedding
  LIMIT LEAST(GREATEST(match_count, 1), 10);
$$;

GRANT SELECT ON public.ai_documents, public.ai_chunks TO anon, authenticated;
GRANT ALL ON public.ai_documents, public.ai_chunks TO service_role;
GRANT EXECUTE ON FUNCTION public.match_ai_chunks(vector, text, uuid, integer) TO anon, authenticated, service_role;
