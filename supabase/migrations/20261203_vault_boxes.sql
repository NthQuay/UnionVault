-- Vault: each partner's private vows box. The vows are encrypted in the browser with a key that only
-- the partner's passphrase (or recovery key) can unwrap, so this table only ever holds ciphertext plus
-- a plain word count (used to compare lengths). One row per account and partner (1 or 2).
create table if not exists public.vault_boxes (
  user_id       uuid        not null references auth.users(id) on delete cascade,
  partner       smallint    not null check (partner in (1, 2)),
  box           text        not null default 'heart-seal',   -- which keepsake box artwork they chose
  salt          text        not null,                        -- PBKDF2 salt for the passphrase
  wrapped_pass  text        not null,                        -- data key encrypted with the passphrase key
  wrapped_rec   text        not null,                        -- data key encrypted with the recovery key
  rec_salt      text        not null,                        -- PBKDF2 salt for the recovery key
  cipher        text        not null default '',             -- AES-GCM encrypted drafts (iv.ciphertext, base64)
  word_count    integer     not null default 0 check (word_count >= 0),
  count_kind    text        not null default 'latest' check (count_kind in ('sealed', 'latest')),
  draft_count   integer     not null default 0 check (draft_count >= 0),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  primary key (user_id, partner)
);

alter table public.vault_boxes enable row level security;
revoke all on public.vault_boxes from anon;
revoke all on public.vault_boxes from authenticated;
grant select, insert, update, delete on public.vault_boxes to authenticated;

create policy vault_boxes_select on public.vault_boxes for select to authenticated using (auth.uid() = user_id);
create policy vault_boxes_insert on public.vault_boxes for insert to authenticated with check (auth.uid() = user_id);
create policy vault_boxes_update on public.vault_boxes for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy vault_boxes_delete on public.vault_boxes for delete to authenticated using (auth.uid() = user_id);
