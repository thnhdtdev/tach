-- Xóa tài khoản từ trong app.
--
-- Khoản chi cũ trong nhóm chung phải còn nguyên cho những người ở lại, nên hồ
-- sơ của người xóa được giữ làm "bia mộ" không còn thông tin cá nhân. Muốn vậy
-- hồ sơ không được biến mất theo tài khoản đăng nhập nữa.
alter table public.profiles drop constraint profiles_id_fkey;
alter table public.profiles add column deleted_at timestamptz;

-- App gọi hàm này trước khi dọn file riêng của người dùng: file phải được xóa
-- lúc họ còn quyền, nên cần biết chắc tài khoản xóa được rồi mới dọn.
create function public.ensure_account_deletable()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not_signed_in';
  end if;
  if exists (
    select 1
    from public.group_members m
    cross join lateral public.group_net(m.group_id) n
    where m.user_id = auth.uid()
      and m.left_at is null
      and n.user_id = auth.uid()
      and n.net <> 0
  ) then
    raise exception 'unsettled';
  end if;
end;
$$;

create function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_group uuid;
begin
  if v_user is null then
    raise exception 'not_signed_in';
  end if;

  -- Khoản riêng và hũ không liên quan tới ai khác: xóa hẳn.
  delete from public.groups
  where type = 'personal' and created_by = v_user;
  delete from public.budgets where user_id = v_user;
  delete from public.reactions where user_id = v_user;

  -- Rời từng nhóm chung theo đúng luật rời nhóm: còn nợ hoặc được nợ thì
  -- `leave_group` báo `unsettled` và cả việc xóa dừng lại, không mất gì.
  for v_group in
    select m.group_id
    from public.group_members m
    where m.user_id = v_user and m.left_at is null
  loop
    perform public.leave_group(v_group);
  end loop;

  -- Không còn khoản chi, bình luận hay lần trả nợ nào nhắc tới thì xóa luôn
  -- hồ sơ; còn thì gỡ hết thông tin cá nhân và giữ lại cái tên thay thế.
  begin
    delete from public.profiles where id = v_user;
  exception when foreign_key_violation then
    update public.profiles
    set name = 'Tài khoản đã xóa',
        avatar_path = null,
        bank_bin = null,
        bank_name = null,
        bank_account = null,
        bank_holder = null,
        deleted_at = now()
    where id = v_user;
  end;

  delete from auth.users where id = v_user;
end;
$$;

revoke execute on function
  public.ensure_account_deletable(),
  public.delete_my_account()
from public, anon;
grant execute on function
  public.ensure_account_deletable(),
  public.delete_my_account()
to authenticated;
