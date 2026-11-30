-- Esquema de Gestor de Empresas en Neon (Postgres + Managed Better Auth + Data API).
--
-- Se aplica sobre una base con la API de datos y la autenticación de Neon ya activadas:
-- ellas crean el esquema "auth" (auth.uid() devuelve el id del usuario del JWT) y el rol
-- "authenticated". No lleva datos ni secretos: es solo estructura y reglas de seguridad.
--
-- Modelo de acceso:
--   * Un negocio "individual" tiene como id el id de su dueño. Un negocio "grupo" además
--     tiene filas en business_members (admin o employee).
--   * Admin = el dueño (id del negocio = su id) o un miembro con rol admin.
--   * El id del usuario sale de private.current_user_id() (que llama a auth.uid()).
--   * Casi todo se comparte con cualquier miembro; lo administrativo es solo del admin.
--   * Los permisos "ver_dashboard" y "ver_reportes" de business_members los aplica la
--     interfaz, no la base (igual que antes de migrar).

-- ---------------------------------------------------------------------------------------
-- Funciones auxiliares de seguridad. Van en un esquema aparte que la API de datos NO
-- expone, para que nadie pueda invocarlas como endpoints (/rest/v1/rpc/...). Solo se
-- usan desde las políticas.
-- ---------------------------------------------------------------------------------------
create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated;

-- Quién es el usuario de la petición. TODAS las reglas lo preguntan aquí en vez de llamar a
-- auth.uid() directamente: es un único punto para definir la identidad, y permite probar
-- las políticas reales simulando usuarios sin tocar el esquema "auth", que es de Neon.
-- SECURITY DEFINER es imprescindible: el rol "authenticated" (el de la API de datos) no tiene
-- permiso sobre el esquema "auth", y sin esto TODA escritura protegida falla con "permission
-- denied for schema auth". auth.uid() lee el token de la petición (no depende de quién ejecuta).
create or replace function private.current_user_id()
returns uuid
language sql stable security definer
set search_path = ''
as $$ select auth.uid() $$;
revoke all on function private.current_user_id() from public;
grant execute on function private.current_user_id() to authenticated, anonymous;

-- ---------------------------------------------------------------------------------------
-- Tablas
-- ---------------------------------------------------------------------------------------
create table public.businesses (
  id uuid primary key,
  name text not null,
  created_at timestamptz default now(),
  business_type text,
  team_size integer,
  onboarding_completed boolean default false,
  updated_at timestamptz default now(),
  legal_name text,
  tax_id text,
  phone text,
  address text,
  logo_url text,
  currency_symbol text default '$',
  tax_enabled boolean default false,
  tax_percentage numeric default 0,
  tax_included_in_price boolean default false,
  payment_methods jsonb,
  global_low_stock_alert boolean default true,
  -- Preferencias del negocio (configuración inicial): actividad, descripción, colores de marca,
  -- región (país, formato de fecha, zona horaria) y módulos activos.
  settings jsonb not null default '{}'::jsonb
);

create table public.business_members (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  user_id uuid not null,
  role text not null check (role in ('admin', 'employee')),
  created_at timestamptz not null default now(),
  employee_name text,
  role_title text,
  permissions jsonb default '{}'::jsonb,
  unique (business_id, user_id)
);
create index business_members_user_idx on public.business_members (user_id);

create table public.employee_invites (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  code text not null unique,
  used boolean not null default false,
  used_by uuid,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '7 days')
);
create index employee_invites_business_idx on public.employee_invites (business_id);

create table public.products (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  category text,
  purchase_price numeric not null default 0,
  sale_price numeric not null default 0,
  stock integer not null default 0,
  min_stock integer not null default 0,
  sku text,
  updated_at timestamptz default now()
);
create index products_business_idx on public.products (business_id);

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  name text not null,
  phone text,
  created_at timestamptz default now()
);
create index customers_business_idx on public.customers (business_id);

create table public.sales (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  items jsonb not null,
  total numeric not null,
  profit numeric not null,
  payment_method text not null,
  created_at timestamptz default now()
);
create index sales_business_created_idx on public.sales (business_id, created_at desc);

create table public.customer_credits (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid not null references public.customers(id),
  sale_id uuid not null references public.sales(id),
  amount numeric not null,
  amount_paid numeric not null default 0,
  status text not null default 'pendiente' check (status in ('pendiente', 'parcial', 'pagado')),
  created_at timestamptz not null default now(),
  due_date date,
  late_fee_applied boolean default false
);
create index customer_credits_business_idx on public.customer_credits (business_id);
create index customer_credits_customer_idx on public.customer_credits (customer_id);

create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  customer_id uuid references public.customers(id) on delete set null,
  customer_name text,
  items jsonb not null,
  subtotal numeric not null,
  tax_amount numeric default 0,
  total numeric not null,
  created_at timestamptz default now(),
  invoice_number text,
  sale_id uuid references public.sales(id) on delete set null
);
create index invoices_business_created_idx on public.invoices (business_id, created_at desc);

create table public.inventory_movements (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  type text not null,
  quantity integer not null,
  stock_before integer not null,
  stock_after integer not null,
  reason text,
  created_at timestamptz not null default now()
);
create index inventory_movements_business_idx on public.inventory_movements (business_id, created_at desc);

create table public.activity_log (
  id uuid primary key default gen_random_uuid(),
  business_id uuid not null references public.businesses(id) on delete cascade,
  user_name text not null,
  action text not null,
  created_at timestamptz default now(),
  entity_type text,
  entity_id uuid,
  old_values jsonb,
  new_values jsonb
);
create index activity_log_business_idx on public.activity_log (business_id, created_at desc);

-- ---------------------------------------------------------------------------------------
-- Funciones de acceso (SECURITY DEFINER: leen business_members saltándose su propia RLS,
-- que si no se llamaría a sí misma en bucle)
-- ---------------------------------------------------------------------------------------
create or replace function private.is_business_member(check_business_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.business_members m
    where m.business_id = check_business_id and m.user_id = private.current_user_id()
  );
$$;

create or replace function private.is_business_admin(check_business_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select check_business_id = private.current_user_id()
    or exists (
      select 1 from public.business_members m
      where m.business_id = check_business_id and m.user_id = private.current_user_id() and m.role = 'admin'
    );
$$;

create or replace function private.has_business_access(check_business_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select check_business_id = private.current_user_id() or private.is_business_member(check_business_id);
$$;

revoke all on function private.is_business_member(uuid) from public;
revoke all on function private.is_business_admin(uuid) from public;
revoke all on function private.has_business_access(uuid) from public;
grant execute on function private.is_business_member(uuid) to authenticated;
grant execute on function private.is_business_admin(uuid) to authenticated;
grant execute on function private.has_business_access(uuid) to authenticated;

-- ---------------------------------------------------------------------------------------
-- Prueba de acceso (7 días por defecto)
--
-- Cada cuenta nueva tiene un periodo de prueba que cuenta desde su fecha de alta (neon_auth."user".
-- "createdAt", que el usuario no puede cambiar). Pasado el plazo el negocio queda de SOLO LECTURA: se
-- siguen pudiendo leer (y exportar) los datos, pero ninguna escritura entra (lo exigen las políticas
-- de abajo, no la interfaz).
--   * El plazo (días) vive en private.app_settings y solo lo cambian las cuentas autorizadas
--     mediante set_trial_days().
--   * Las cuentas de private.access_admins no caducan. Solo cuentan con el correo VERIFICADO: así nadie
--     puede darse de alta con uno de esos correos y obtener acceso ilimitado.
--   * El plazo es del NEGOCIO (su dueño; business.id = id del dueño): los empleados de un negocio
--     trabajan mientras el dueño tenga acceso.
-- Ninguna de las dos tablas es accesible desde la API de datos (RLS activado, sin políticas ni permisos).
-- ---------------------------------------------------------------------------------------
create table if not exists private.access_admins (email text primary key check (email = lower(email)));
create table if not exists private.app_settings (key text primary key, value jsonb not null);
alter table private.access_admins enable row level security;
alter table private.app_settings enable row level security;
revoke all on private.access_admins, private.app_settings from public, anonymous, authenticated;
insert into private.access_admins (email) values ('marcosjimenezpolanco323@gmail.com'), ('ainovasystem3@gmail.com')
  on conflict do nothing;
insert into private.app_settings (key, value) values ('trial_days', '7'::jsonb) on conflict do nothing;

create or replace function private.is_access_admin(p_user uuid) returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from neon_auth."user" u
    join private.access_admins a on a.email = lower(u.email)
    where u.id = p_user and u."emailVerified" is true and coalesce(u.banned, false) is false
  );
$$;

create or replace function private.trial_days() returns integer
language sql stable security definer set search_path = ''
as $$
  select coalesce((select (value #>> '{}')::integer from private.app_settings where key = 'trial_days'), 7);
$$;

create or replace function private.business_active(p_business uuid) returns boolean
language sql stable security definer set search_path = ''
as $$
  select private.is_access_admin(p_business)
      or exists (select 1 from neon_auth."user" u
                 where u.id = p_business and now() < u."createdAt" + make_interval(days => private.trial_days()));
$$;

revoke all on function private.is_access_admin(uuid), private.trial_days(), private.business_active(uuid) from public;
grant execute on function private.business_active(uuid) to authenticated;

-- Estado de acceso del negocio del usuario (o de uno al que pertenece). La interfaz lo usa para el
-- cronómetro y para mostrar la pantalla de «acceso terminado». La hora es la del servidor.
create or replace function public.access_status(p_business_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_uid uuid := private.current_user_id();
  v_b uuid;
  v_days integer := private.trial_days();
  v_created timestamptz;
  v_owner_free boolean;
  v_exp timestamptz;
begin
  if v_uid is null then return null; end if;
  v_b := coalesce(p_business_id, v_uid);
  if v_b <> v_uid and not private.has_business_access(v_b) then v_b := v_uid; end if;
  select "createdAt" into v_created from neon_auth."user" where id = v_b;
  v_owner_free := private.is_access_admin(v_b);
  v_exp := v_created + make_interval(days => v_days);
  return jsonb_build_object(
    'privileged', private.is_access_admin(v_uid),
    'unlimited', v_owner_free,
    'trial_days', v_days,
    'started_at', v_created,
    'expires_at', case when v_owner_free then null else v_exp end,
    'active', v_owner_free or now() < v_exp,
    'server_now', now(),
    'is_owner', v_b = v_uid
  );
end;
$$;

-- Cambia la duración (días) del periodo de prueba de TODAS las cuentas. Solo cuentas autorizadas.
create or replace function public.set_trial_days(p_days integer) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if not private.is_access_admin(private.current_user_id()) then
    raise exception 'Solo las cuentas autorizadas pueden cambiar la duración de la prueba.';
  end if;
  if p_days is null or p_days < 1 or p_days > 3650 then
    raise exception 'La duración debe estar entre 1 y 3650 días.';
  end if;
  insert into private.app_settings (key, value) values ('trial_days', to_jsonb(p_days))
    on conflict (key) do update set value = excluded.value;
  return public.access_status(null);
end;
$$;

revoke all on function public.access_status(uuid), public.set_trial_days(integer) from public, anonymous;
grant execute on function public.access_status(uuid), public.set_trial_days(integer) to authenticated;

-- ---------------------------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------------------------
alter table public.businesses enable row level security;
alter table public.business_members enable row level security;
alter table public.employee_invites enable row level security;
alter table public.products enable row level security;
alter table public.customers enable row level security;
alter table public.sales enable row level security;
alter table public.customer_credits enable row level security;
alter table public.invoices enable row level security;
alter table public.inventory_movements enable row level security;
alter table public.activity_log enable row level security;

-- Negocio: lo ve cualquier miembro; cada usuario solo puede crear el suyo (id = su id);
-- modificarlo o borrarlo es del admin.
create policy businesses_select on public.businesses for select to authenticated
  using ((select private.has_business_access(id)));
create policy businesses_insert on public.businesses for insert to authenticated
  with check (id = (select private.current_user_id()) and (select private.business_active(id)));
create policy businesses_update on public.businesses for update to authenticated
  using ((select private.is_business_admin(id)) and (select private.business_active(id)))
  with check ((select private.is_business_admin(id)) and (select private.business_active(id)));
create policy businesses_delete on public.businesses for delete to authenticated
  using ((select private.is_business_admin(id)) and (select private.business_active(id)));

-- Miembros: se ven entre sí; solo un admin los crea, cambia o quita. Un empleado entra
-- únicamente por redeem_invite_code, nunca insertándose a sí mismo: de lo contrario
-- cualquiera podría hacerse admin de un negocio ajeno.
create policy members_select on public.business_members for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy members_insert on public.business_members for insert to authenticated
  with check ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy members_update on public.business_members for update to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)))
  with check ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy members_delete on public.business_members for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));

-- Invitaciones: solo el admin.
create policy invites_admin on public.employee_invites for all to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)))
  with check ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));

-- Datos de trabajo: cualquier miembro del negocio los lee, crea y corrige; BORRARLOS es solo del
-- administrador (un empleado no debe poder borrar clientes, productos, facturas ni ventas).
create policy products_select on public.products for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy products_insert on public.products for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy products_update on public.products for update to authenticated
  using ((select private.has_business_access(business_id)) and (select private.business_active(business_id)))
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy products_delete on public.products for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy customers_select on public.customers for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy customers_insert on public.customers for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy customers_update on public.customers for update to authenticated
  using ((select private.has_business_access(business_id)) and (select private.business_active(business_id)))
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy customers_delete on public.customers for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy sales_select on public.sales for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy sales_insert on public.sales for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy sales_update on public.sales for update to authenticated
  using ((select private.has_business_access(business_id)) and (select private.business_active(business_id)))
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy sales_delete on public.sales for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy credits_select on public.customer_credits for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy credits_insert on public.customer_credits for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy credits_update on public.customer_credits for update to authenticated
  using ((select private.has_business_access(business_id)) and (select private.business_active(business_id)))
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy credits_delete on public.customer_credits for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy invoices_select on public.invoices for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy invoices_insert on public.invoices for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy invoices_update on public.invoices for update to authenticated
  using ((select private.has_business_access(business_id)) and (select private.business_active(business_id)))
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy invoices_delete on public.invoices for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy movements_select on public.inventory_movements for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy movements_insert on public.inventory_movements for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy movements_update on public.inventory_movements for update to authenticated
  using ((select private.has_business_access(business_id)) and (select private.business_active(business_id)))
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy movements_delete on public.inventory_movements for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));

-- Registro de actividad: los miembros lo leen y añaden; corregirlo o borrarlo es del admin.
create policy activity_select on public.activity_log for select to authenticated
  using ((select private.has_business_access(business_id)));
create policy activity_insert on public.activity_log for insert to authenticated
  with check ((select private.has_business_access(business_id)) and (select private.business_active(business_id)));
create policy activity_update on public.activity_log for update to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)))
  with check ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));
create policy activity_delete on public.activity_log for delete to authenticated
  using ((select private.is_business_admin(business_id)) and (select private.business_active(business_id)));

-- ---------------------------------------------------------------------------------------
-- Operaciones atómicas
-- ---------------------------------------------------------------------------------------

-- Venta: valida stock (con bloqueo de fila), registra la venta, abre el crédito si aplica
-- y descuenta inventario, todo en una transacción. Corre con los permisos de quien llama,
-- así que la RLS sigue aplicando.
create or replace function public.process_sale(
  p_business_id uuid,
  p_items jsonb,
  p_payment_method text,
  p_customer_id uuid default null,
  p_credit_due_date date default null
) returns public.sales
language plpgsql
set search_path = public
as $$
declare
  v_item jsonb;
  v_product public.products%rowtype;
  v_qty integer;
  v_total numeric := 0;
  v_cost numeric := 0;
  v_sale public.sales%rowtype;
  v_new_stock integer;
begin
  if p_items is null or jsonb_array_length(p_items) = 0 then
    raise exception 'El carrito está vacío.';
  end if;

  if p_payment_method not in ('Efectivo', 'Transferencia', 'Tarjeta', 'Crédito') then
    raise exception 'Método de pago inválido.';
  end if;

  if p_payment_method = 'Crédito' and p_customer_id is null then
    raise exception 'Debe seleccionar un cliente para procesar una venta a crédito.';
  end if;

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_qty := (v_item->>'qty')::integer;

    select * into v_product from public.products
      where id = (v_item->>'id')::uuid and business_id = p_business_id
      for update;

    if not found then
      raise exception 'El producto "%" ya no está disponible en el inventario.', (v_item->>'name');
    end if;

    if v_product.stock <= 0 then
      raise exception 'El producto "%" está agotado.', v_product.name;
    end if;

    if v_qty > v_product.stock then
      raise exception 'Stock insuficiente para "%". Disponible: %, solicitado: %', v_product.name, v_product.stock, v_qty;
    end if;

    v_total := v_total + (v_item->>'subtotal')::numeric;
    v_cost := v_cost + (coalesce((v_item->>'cost')::numeric, 0) * v_qty);
  end loop;

  insert into public.sales (business_id, items, total, profit, payment_method)
  values (p_business_id, p_items, v_total, v_total - v_cost, p_payment_method)
  returning * into v_sale;

  if p_payment_method = 'Crédito' then
    insert into public.customer_credits (business_id, customer_id, sale_id, amount, amount_paid, status, due_date, late_fee_applied)
    values (p_business_id, p_customer_id, v_sale.id, v_total, 0, 'pendiente', p_credit_due_date, false);
  end if;

  for v_item in select * from jsonb_array_elements(p_items)
  loop
    v_qty := (v_item->>'qty')::integer;

    update public.products
      set stock = stock - v_qty
      where id = (v_item->>'id')::uuid
      returning stock into v_new_stock;

    insert into public.inventory_movements (business_id, product_id, product_name, type, quantity, stock_before, stock_after, reason)
    values (p_business_id, (v_item->>'id')::uuid, (v_item->>'name'), 'salida', -v_qty, v_new_stock + v_qty, v_new_stock, 'Venta');
  end loop;

  return v_sale;
end;
$$;

-- Abono a un crédito. Si ya venció la fecha límite y aún no se cobró la mora, suma 10%
-- sobre el saldo pendiente (una sola vez). La fecha se compara con el reloj del servidor.
create or replace function public.process_credit_payment(
  p_business_id uuid,
  p_credit_id uuid,
  p_amount numeric
) returns public.sales
language plpgsql
set search_path = public
as $$
declare
  v_credit public.customer_credits%rowtype;
  v_customer_name text;
  v_is_late boolean;
  v_interest numeric := 0;
  v_new_total numeric;
  v_new_paid numeric;
  v_new_status text;
  v_sale public.sales%rowtype;
begin
  if p_amount is null or p_amount <= 0 then
    raise exception 'El monto del abono debe ser mayor a cero.';
  end if;

  select * into v_credit from public.customer_credits
    where id = p_credit_id and business_id = p_business_id
    for update;

  if not found then
    raise exception 'Crédito no encontrado.';
  end if;

  if v_credit.status = 'pagado' then
    raise exception 'Este crédito ya está pagado.';
  end if;

  select name into v_customer_name from public.customers where id = v_credit.customer_id;

  v_new_total := v_credit.amount;
  v_is_late := v_credit.due_date is not null
    and not coalesce(v_credit.late_fee_applied, false)
    and v_credit.due_date < current_date;

  if v_is_late then
    v_interest := (v_credit.amount - v_credit.amount_paid) * 0.10;
    v_new_total := v_credit.amount + v_interest;
  end if;

  -- No se permite abonar más que el saldo (incluida la mora si aplica): evita violar
  -- credits_amounts_check con un error ilegible.
  if p_amount > (v_new_total - v_credit.amount_paid) + 0.005 then
    raise exception 'El abono (%) supera el saldo pendiente (%).',
      round(p_amount, 2), round(v_new_total - v_credit.amount_paid, 2);
  end if;

  v_new_paid := v_credit.amount_paid + p_amount;
  v_new_status := case when v_new_paid >= v_new_total then 'pagado' else 'parcial' end;

  update public.customer_credits
    set amount = v_new_total,
        amount_paid = v_new_paid,
        status = v_new_status,
        late_fee_applied = case when v_is_late then true else late_fee_applied end
    where id = p_credit_id;

  insert into public.sales (business_id, items, total, profit, payment_method)
  values (
    p_business_id,
    jsonb_build_array(jsonb_build_object(
      'name', 'Abono a crédito - ' || coalesce(v_customer_name, 'Cliente') || (case when v_is_late then ' (incl. recargo por mora 10%)' else '' end),
      'qty', 1, 'price', p_amount, 'subtotal', p_amount
    )),
    p_amount,
    p_amount + v_interest,
    'Abono Crédito'
  )
  returning * into v_sale;

  return v_sale;
end;
$$;

-- Canjear un código de invitación: convierte al usuario en empleado del negocio. Es
-- SECURITY DEFINER porque el empleado todavía no pertenece al negocio y, por tanto, la
-- RLS no le dejaría leer la invitación ni insertarse como miembro.
create or replace function public.redeem_invite_code(
  input_code text,
  input_employee_name text default null
) returns uuid
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_invite record;
  v_user_id uuid := private.current_user_id();
begin
  if v_user_id is null then
    raise exception 'Debes iniciar sesión para canjear una invitación.';
  end if;

  select * into v_invite from public.employee_invites where code = input_code;

  if v_invite.id is null then
    raise exception 'Código de invitación inválido o ya utilizado.';
  end if;

  if v_invite.used and v_invite.used_by is distinct from v_user_id then
    raise exception 'Código de invitación inválido o ya utilizado.';
  end if;

  if not v_invite.used and v_invite.expires_at < now() then
    raise exception 'Este código de invitación expiró. Solicita uno nuevo.';
  end if;

  update public.employee_invites
    set used = true, used_by = v_user_id
    where id = v_invite.id;

  insert into public.business_members (business_id, user_id, role, employee_name, role_title)
  values (v_invite.business_id, v_user_id, 'employee', input_employee_name, 'Empleado')
  on conflict (business_id, user_id) do update
    set employee_name = coalesce(excluded.employee_name, public.business_members.employee_name);

  return v_invite.business_id;
end;
$$;

-- Estas tres se exponen como endpoints: solo para usuarios con sesión.
revoke all on function public.process_sale(uuid, jsonb, text, uuid, date) from public;
revoke all on function public.process_credit_payment(uuid, uuid, numeric) from public;
revoke all on function public.redeem_invite_code(text, text) from public;
grant execute on function public.process_sale(uuid, jsonb, text, uuid, date) to authenticated;
grant execute on function public.process_credit_payment(uuid, uuid, numeric) to authenticated;
grant execute on function public.redeem_invite_code(text, text) to authenticated;

-- ---------------------------------------------------------------------------------------
-- Diagnóstico: quién cree la base que es la persona de la petición. La app lo consulta al
-- entrar y avisa si no coincide con la sesión (si no coincide, las reglas rechazan todo).
-- ---------------------------------------------------------------------------------------
create or replace function public.whoami() returns jsonb
language sql stable security definer set search_path = ''
as $$ select jsonb_build_object(
  'db_role_invoker', session_user,
  'private_uid', private.current_user_id(),
  'auth_uid', auth.uid(),
  'sub', auth.jwt()->>'sub',
  'jwt_role', auth.jwt()->>'role',
  'jwt_exp', auth.jwt()->>'exp',
  'now', extract(epoch from now())::bigint,
  'has_access_to_own_business', private.has_business_access(private.current_user_id())) $$;
revoke all on function public.whoami() from public;
grant execute on function public.whoami() to authenticated, anonymous;

-- ---------------------------------------------------------------------------------------
-- Diagnóstico temporal (quitar cuando se resuelva la intermitencia de "row-level security"
-- en la primera escritura tras entrar): la app deja aquí qué identidad vio la base.
-- ---------------------------------------------------------------------------------------
create table if not exists private.diag_log (id bigserial primary key, at timestamptz not null default now(), data jsonb not null);
create or replace function public.report_diag(p jsonb) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p is null or length(p::text) > 4000 then return; end if;
  if (select count(*) from private.diag_log where at > now() - interval '1 minute') > 60 then return; end if;
  if random() < 0.02 then delete from private.diag_log where at < now() - interval '30 days'; end if;
  insert into private.diag_log(data) values (jsonb_build_object('client', p, 'auth_uid', auth.uid(), 'jwt_sub', auth.jwt()->>'sub', 'jwt_role', auth.jwt()->>'role', 'jwt_iat', auth.jwt()->>'iat', 'jwt_exp', auth.jwt()->>'exp', 'now', extract(epoch from now())::bigint, 'session_user', session_user));
end $$;
revoke all on function public.report_diag(jsonb) from public;
grant execute on function public.report_diag(jsonb) to authenticated, anonymous;

-- ---------------------------------------------------------------------------------------
-- Índices de claves foráneas e integridad de datos (2026-11-22)
-- ---------------------------------------------------------------------------------------
create index if not exists customer_credits_sale_id_idx on public.customer_credits(sale_id);
create index if not exists inventory_movements_product_id_idx on public.inventory_movements(product_id);
create index if not exists invoices_sale_id_idx on public.invoices(sale_id);
create index if not exists invoices_customer_id_idx on public.invoices(customer_id);

alter table public.products drop constraint if exists products_values_check;
alter table public.products add constraint products_values_check check (purchase_price >= 0 and sale_price >= 0 and stock >= 0 and min_stock >= 0);
alter table public.customers drop constraint if exists customers_name_check;
alter table public.customers add constraint customers_name_check check (length(btrim(name)) between 1 and 150 and (phone is null or length(phone) <= 40));
alter table public.customer_credits drop constraint if exists credits_amounts_check;
alter table public.customer_credits add constraint credits_amounts_check check (amount >= 0 and amount_paid >= 0 and amount_paid <= amount);
alter table public.sales drop constraint if exists sales_total_check;
alter table public.sales add constraint sales_total_check check (total >= 0);
alter table public.invoices drop constraint if exists invoices_total_check;
alter table public.invoices add constraint invoices_total_check check (total >= 0 and subtotal >= 0);
