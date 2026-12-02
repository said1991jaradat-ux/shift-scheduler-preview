import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "https://said1991jaradat-ux.github.io",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.startsWith("Bearer ") ? authHeader.slice(7) : "";
    if (!token) return json({ error: "يلزم تسجيل الدخول." }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const publishableKey = Deno.env.get("SUPABASE_ANON_KEY") || Deno.env.get("SUPABASE_PUBLISHABLE_KEY")!;
    const adminKey = Deno.env.get("ADMIN_SECRET_KEY");
    if (!adminKey) return json({ error: "إعداد المفتاح الإداري غير مكتمل." }, 500);

    const callerClient = createClient(supabaseUrl, publishableKey, {
      global: { headers: { Authorization: `Bearer ${token}` } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await callerClient.auth.getUser(token);
    if (userError || !userData.user) return json({ error: "جلسة الدخول غير صالحة." }, 401);

    const admin = createClient(supabaseUrl, adminKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

  const { data: callerProfile, error: profileError } = await callerClient
  .from("profiles")
  .select("role")
  .eq("id", userData.user.id)
  .maybeSingle();

if (profileError) {
  console.error("Profile lookup failed:", profileError);
  return json({ error: "تعذر التحقق من صلاحيات الحساب." }, 500);
}

if (callerProfile?.role !== "Supervisor") {
  console.error("Unauthorized role:", callerProfile?.role);
  return json({ error: "هذه العملية متاحة للمشرف فقط." }, 403);
}
    const body = await req.json();
    const email = String(body.email || "").trim().toLowerCase();
    const employeeId = Number(body.employee_id);
    const password = String(body.temporary_password || "");
    if (!email || !email.includes("@") || !Number.isInteger(employeeId) || employeeId < 1 || password.length < 8) {
      return json({ error: "تحقق من البريد ورقم الموظف. كلمة المرور المؤقتة يجب ألا تقل عن 8 أحرف." }, 400);
    }

    const { data: employee, error: employeeError } = await admin
      .from("employees").select("id,employee_data").eq("id", employeeId).maybeSingle();
    if (employeeError) {
  console.error("Employee lookup failed:", employeeError);
  return json({ error: "تعذر قراءة سجل الموظف من قاعدة البيانات." }, 500);
}

if (!employee) {
  console.error("Employee not found for ID:", employeeId);
  return json({ error: "لم يتم العثور على الموظف بالرقم: " + employeeId }, 404);
}

    const employeeRole = String(employee.employee_data?.role || "Agent");
    if (!["Supervisor", "Team Leader", "Agent"].includes(employeeRole)) {
      return json({ error: "دور الموظف غير معتمد." }, 400);
    }

    const { data: created, error: createError } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
      user_metadata: { employee_id: employeeId },
    });
    if (createError || !created.user) {
      return json({ error: createError?.message || "تعذر إنشاء حساب الدخول." }, 400);
    }

    const fullName = String(employee.employee_data?.name || email);
    const { error: insertError } = await admin.from("profiles").insert({
      id: created.user.id,
      email,
      full_name: fullName,
      role: employeeRole,
      employee_id: employeeId,
      must_change_password: true,
    });

    if (insertError) {
      await admin.auth.admin.deleteUser(created.user.id);
      return json({ error: "فشل ربط الحساب بسجل الموظف؛ تم التراجع عن إنشاء الحساب." }, 500);
    }

    return json({
      ok: true,
      email,
      employee_id: employeeId,
      employee_name: fullName,
      role: employeeRole,
      must_change_password: true,
    }, 201);
  } catch (error) {
    console.error("admin-create-user error:", error);
    return json({ error: "حدث خطأ غير متوقع أثناء إنشاء الحساب." }, 500);
  }
});
