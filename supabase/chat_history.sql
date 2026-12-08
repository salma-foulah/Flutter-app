-- Déjà appliqué sur le projet Supabase (migration « chat_history »).
-- À rejouer seulement sur un autre projet : SQL Editor > New query > Run
-- Historique des conversations du chatbot (une ligne par conversation / par message)

create table if not exists public.chat_conversations (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title       text not null,
  model       text,
  created_at  timestamptz not null default now()
);

create table if not exists public.chat_messages (
  id               bigint generated always as identity primary key,
  conversation_id  uuid not null references public.chat_conversations (id) on delete cascade,
  role             text not null check (role in ('user', 'assistant')),
  content          text not null,
  created_at       timestamptz not null default now()
);

create index if not exists chat_messages_conversation_idx
  on public.chat_messages (conversation_id, created_at);

create index if not exists chat_conversations_user_idx
  on public.chat_conversations (user_id, created_at desc);

-- Sécurité : chaque utilisateur ne voit et ne modifie que SES conversations.
alter table public.chat_conversations enable row level security;
alter table public.chat_messages      enable row level security;

create policy "conversations: lecture propriétaire"
  on public.chat_conversations for select to authenticated using (user_id = (select auth.uid()));
create policy "conversations: création propriétaire"
  on public.chat_conversations for insert to authenticated with check (user_id = (select auth.uid()));
create policy "conversations: suppression propriétaire"
  on public.chat_conversations for delete to authenticated using (user_id = (select auth.uid()));

create policy "messages: lecture propriétaire"
  on public.chat_messages for select to authenticated using (
    exists (select 1 from public.chat_conversations c
            where c.id = conversation_id and c.user_id = (select auth.uid()))
  );
create policy "messages: création propriétaire"
  on public.chat_messages for insert to authenticated with check (
    exists (select 1 from public.chat_conversations c
            where c.id = conversation_id and c.user_id = (select auth.uid()))
  );

-- Droits d'accès (indispensables : sans eux l'API répond 403 même avec les règles RLS ci-dessus).
-- Seuls les utilisateurs connectés (authenticated) ont accès, jamais les visiteurs (anon).
grant select, insert, delete on public.chat_conversations to authenticated;
grant select, insert on public.chat_messages to authenticated;
revoke truncate, references, trigger on public.chat_conversations from anon, authenticated;
revoke truncate, references, trigger on public.chat_messages from anon, authenticated;
