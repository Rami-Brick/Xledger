-- =============================================================================
-- profiles RLS fix — closes the privilege-escalation hole (audit finding H1)
-- Applied to production swskmgqwdwikwkwqzgaz on 2026-07-02 and verified.
--
-- Replace the profiles GRANT + auth_update_own_profile policy block in the
-- backup xledger-schema.sql with this, so any rebuilt/staging environment is
-- born secure instead of reproducing the vulnerability.
--
-- Root cause: a table-level UPDATE grant to `authenticated` plus a policy whose
-- WITH CHECK only verified `id = auth.uid()` (never the `role` column) let any
-- logged-in user run  UPDATE profiles SET role='admin' WHERE id = auth.uid().
-- =============================================================================

-- Remove self-service write access. The app only ever SELECTs from profiles,
-- so revoking UPDATE breaks nothing. Role changes happen via the Supabase
-- dashboard / service_role (which bypass this), or a SECURITY DEFINER admin fn.
REVOKE UPDATE ON public.profiles FROM authenticated, anon;

-- Belt-and-suspenders: even if an UPDATE grant is ever re-added, the policy
-- itself forbids a user changing their own role (pins it to the stored value).
DROP POLICY IF EXISTS auth_update_own_profile ON public.profiles;
CREATE POLICY auth_update_own_profile
  ON public.profiles FOR UPDATE
  USING (id = auth.uid())
  WITH CHECK (
    id = auth.uid()
    AND role = (SELECT p.role FROM public.profiles p WHERE p.id = auth.uid())
  );

-- The existing read policy is fine and unchanged:
--   CREATE POLICY auth_read_profiles ON public.profiles FOR SELECT USING (true);

-- ---------------------------------------------------------------------------
-- Verification (optional) — simulate a viewer and confirm the exploit fails:
--
--   SET LOCAL role = 'authenticated';
--   SELECT set_config('request.jwt.claims',
--     '{"sub":"<viewer-uuid>","role":"authenticated"}', true);
--   UPDATE public.profiles SET role='admin' WHERE id='<viewer-uuid>';
--   -- expected: ERROR  permission denied for table profiles
--   RESET role;
-- ---------------------------------------------------------------------------
