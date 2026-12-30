-- Private end-to-end encrypted attachment storage and scoped call participant insertion.
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('chat-attachments','chat-attachments',false,104857600,array['application/octet-stream'])
on conflict (id) do update set public=false,file_size_limit=104857600,allowed_mime_types=array['application/octet-stream'];

drop policy if exists "Chat participants upload encrypted attachments" on storage.objects;
create policy "Chat participants upload encrypted attachments"
on storage.objects for insert to authenticated
with check (
  bucket_id='chat-attachments'
  and (storage.foldername(name))[1]=(select auth.uid())::text
  and public.can_message_user(((storage.foldername(name))[2])::uuid)
);

drop policy if exists "Chat participants read encrypted attachments" on storage.objects;
create policy "Chat participants read encrypted attachments"
on storage.objects for select to authenticated
using (
  bucket_id='chat-attachments'
  and (
    ((storage.foldername(name))[1]=(select auth.uid())::text
      and public.can_message_user(((storage.foldername(name))[2])::uuid))
    or
    ((storage.foldername(name))[2]=(select auth.uid())::text
      and public.can_message_user(((storage.foldername(name))[1])::uuid))
  )
);

drop policy if exists "Attachment senders delete encrypted attachments" on storage.objects;
create policy "Attachment senders delete encrypted attachments"
on storage.objects for delete to authenticated
using (
  bucket_id='chat-attachments'
  and (storage.foldername(name))[1]=(select auth.uid())::text
);

drop policy if exists call_participants_insert on public.call_participants;
create policy call_participants_insert
on public.call_participants
for insert to authenticated
with check (
  exists (
    select 1 from public.call_rooms r
    where r.id=call_participants.room_id
      and (
        (
          r.group_id is not null
          and private.is_group_member(r.group_id)
          and exists (
            select 1 from public.chat_group_members gm
            where gm.group_id=r.group_id
              and gm.user_id=call_participants.user_id
              and gm.left_at is null
          )
          and (r.created_by=(select auth.uid()) or call_participants.user_id=(select auth.uid()))
        )
        or
        (
          r.group_id is null
          and r.direct_peer_id is not null
          and r.created_by=(select auth.uid())
          and call_participants.user_id in ((select auth.uid()),r.direct_peer_id)
          and coalesce(private.is_call_member_by_contact(r.direct_peer_id),false)
        )
      )
  )
);
