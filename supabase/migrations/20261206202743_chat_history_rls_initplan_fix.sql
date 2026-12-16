drop policy if exists "conversations: lecture propriétaire"   on public.chat_conversations;
drop policy if exists "conversations: création propriétaire"  on public.chat_conversations;
drop policy if exists "conversations: suppression propriétaire" on public.chat_conversations;
drop policy if exists "messages: lecture propriétaire"  on public.chat_messages;
drop policy if exists "messages: création propriétaire" on public.chat_messages;

create policy "conversations: lecture propriétaire"
  on public.chat_conversations for select to authenticated
  using (user_id = (select auth.uid()));
create policy "conversations: création propriétaire"
  on public.chat_conversations for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy "conversations: suppression propriétaire"
  on public.chat_conversations for delete to authenticated
  using (user_id = (select auth.uid()));

create policy "messages: lecture propriétaire"
  on public.chat_messages for select to authenticated
  using (exists (select 1 from public.chat_conversations c
                 where c.id = conversation_id and c.user_id = (select auth.uid())));
create policy "messages: création propriétaire"
  on public.chat_messages for insert to authenticated
  with check (exists (select 1 from public.chat_conversations c
                      where c.id = conversation_id and c.user_id = (select auth.uid())));;
