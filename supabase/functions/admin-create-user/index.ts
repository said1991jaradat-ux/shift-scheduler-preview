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
  .select("role,employee_id")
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

    const canCallerManageShift = async (shiftCode: string) => {
      const { data, error } = await callerClient.rpc("can_manage_shift", { p_shift: shiftCode });
      if (error) {
        console.error("Shift permission lookup failed:", error);
        throw new Error("تعذر التحقق من صلاحية الشفت.");
      }
      return data === true;
    };

    const body = await req.json();

    if (body.action === "reset_password") {
      const employeeId = Number(body.employee_id);
      const password = String(body.temporary_password || "");
      if (!Number.isInteger(employeeId) || employeeId < 1 || password.length < 8) {
        return json({ error: "رقم الموظف غير صحيح أو كلمة المرور أقل من 8 أحرف." }, 400);
      }
      const { data: targetProfile, error: targetError } = await admin
        .from("profiles")
        .select("id,email,full_name,employee_id")
        .eq("employee_id", employeeId)
        .maybeSingle();
      if (targetError) {
        console.error("Password reset profile lookup failed:", targetError);
        return json({ error: "تعذر العثور على حساب الموظف." }, 500);
      }
      if (!targetProfile) return json({ error: "لا يوجد حساب مرتبط بهذا الموظف." }, 404);
      const { data: targetEmployee, error: targetEmployeeError } = await admin.from("employees")
        .select("id,employee_data").eq("id", employeeId).maybeSingle();
      if (targetEmployeeError || !targetEmployee) return json({ error: "تعذر التحقق من شفت الموظف." }, 500);
      if (!(await canCallerManageShift(String(targetEmployee.employee_data?.shift || "")))) {
        return json({ error: "لا تملك صلاحية إدارة حساب موظف من هذا الشفت." }, 403);
      }

      const { error: passwordError } = await admin.auth.admin.updateUserById(targetProfile.id, { password });
      if (passwordError) {
        console.error("Admin password reset failed:", passwordError);
        return json({ error: "تعذر إعادة تعيين كلمة المرور." }, 500);
      }
      const { error: flagError } = await admin.from("profiles")
        .update({ must_change_password: true })
        .eq("id", targetProfile.id);
      if (flagError) {
        console.error("Password reset flag update failed:", flagError);
        return json({ error: "تم تغيير كلمة المرور، لكن تعذر فرض تغييرها عند الدخول التالي." }, 500);
      }
      return json({ ok: true, email: targetProfile.email, employee_name: targetProfile.full_name || targetProfile.email });
    }

    if (body.bulk === true) {
      if (Number(callerProfile.employee_id) !== 19) {
        return json({ error: "إنشاء الحسابات الجماعي متاح للمشرف العام فقط." }, 403);
      }
      const approvedEmails: Record<number, string> = {
        38: "ahmed.amer@mada.ps", 20: "ashraf.daraghmeh@mada.ps",
        33: "ayham.alia@mada.ps", 15: "basil.midani@mada.ps",
        18: "fadi.shobaki@mada.ps", 32: "islam.khatatbeh@mada.ps",
        21: "mahmoud.atatrah@mada.ps", 28: "mahmoud.thabet@mada.ps",
        27: "mohamad.hamdan@mada.ps", 22: "mohammad.awwad@mada.ps",
        17: "mohammad.faqih@mada.ps", 25: "mohammad.sous@mada.ps",
        16: "mohammad.yassin@mada.ps", 30: "mohammed.ahmed@mada.ps",
        37: "mohammed.hajjaj@mada.ps", 23: "muhammad.aljamal@mada.ps",
        31: "omar.alselkhi@mada.ps", 34: "sameh.hindi@mada.ps",
        24: "sari.salahidin@mada.ps", 35: "waseem.abujamous@mada.ps",
        36: "yanal.turkman@mada.ps", 29: "yazan.walweel@mada.ps",
        26: "yousef.abushaar@mada.ps", 1: "lara.noor@mada.ps",
        2: "amjad.shouli@mada.ps", 3: "adel.shkokani@mada.ps",
        4: "safya.khdeer@mada.ps", 5: "nashat.atari@mada.ps",
        6: "noor.hweati@mada.ps", 7: "ahed.ghnimat@mada.ps",
        8: "beesan.ajaj@mada.ps", 9: "hadeel.makhtoob@mada.ps",
        10: "mai.saboobeh@mada.ps", 11: "maremar.samara@mada.ps",
        12: "noor.ibrahim@mada.ps", 13: "renal.abunjem@mada.ps",
        14: "momen.iter@mada.ps", 39: "naeem.eideh@mada.ps"
      };

      const password = String(body.temporary_password || "");
      if (password.length < 8) {
        return json({ error: "كلمة المرور المؤقتة يجب ألا تقل عن 8 أحرف." }, 400);
      }

      const employeeIds = Object.keys(approvedEmails).map(Number);
      const { data: employeeRows, error: employeesError } = await admin
        .from("employees")
        .select("id,employee_data")
        .in("id", employeeIds);

      if (employeesError) {
        console.error("Bulk employee lookup failed:", employeesError);
        return json({ error: "تعذر قراءة قائمة الموظفين من قاعدة البيانات." }, 500);
      }

      const { data: profileRows, error: profilesError } = await admin
        .from("profiles")
        .select("employee_id,email");

      if (profilesError) {
        console.error("Bulk profile lookup failed:", profilesError);
        return json({ error: "تعذر قراءة الحسابات الموجودة." }, 500);
      }

      const employeeMap = new Map((employeeRows || []).map((row: any) => [Number(row.id), row]));
      const existingEmployeeIds = new Set((profileRows || [])
        .filter((row: any) => row.employee_id !== null)
        .map((row: any) => Number(row.employee_id)));
      const existingEmails = new Set((profileRows || [])
        .map((row: any) => String(row.email || "").toLowerCase()));

      const created: Array<{ employee_id: number; employee_name: string; email: string; role: string }> = [];
      const skipped: Array<{ employee_id: number; email: string; reason: string }> = [];
      const failed: Array<{ employee_id: number; email: string; reason: string }> = [];

      for (const employeeId of employeeIds) {
        const email = approvedEmails[employeeId];
        if (existingEmployeeIds.has(employeeId) || existingEmails.has(email)) {
          skipped.push({ employee_id: employeeId, email, reason: "يوجد حساب مرتبط مسبقًا" });
          continue;
        }

        const employee = employeeMap.get(employeeId);
        if (!employee) {
          failed.push({ employee_id: employeeId, email, reason: "سجل الموظف غير موجود" });
          continue;
        }

        const employeeRole = String(employee.employee_data?.role || "Agent");
        if (!["Supervisor", "Team Leader", "Agent"].includes(employeeRole)) {
          failed.push({ employee_id: employeeId, email, reason: "دور الموظف غير معتمد" });
          continue;
        }

        const { data: createdUser, error: createError } = await admin.auth.admin.createUser({
          email,
          password,
          email_confirm: true,
          user_metadata: { employee_id: employeeId }
        });

        if (createError || !createdUser.user) {
          failed.push({
            employee_id: employeeId,
            email,
            reason: createError?.message || "تعذر إنشاء حساب الدخول"
          });
          continue;
        }

        const fullName = String(employee.employee_data?.name || email);
        const { error: insertError } = await admin.from("profiles").insert({
          id: createdUser.user.id,
          email,
          full_name: fullName,
          role: employeeRole,
          employee_id: employeeId,
          must_change_password: true
        });

        if (insertError) {
          await admin.auth.admin.deleteUser(createdUser.user.id);
          console.error("Bulk profile insert failed:", { employeeId, code: insertError.code });
          failed.push({ employee_id: employeeId, email, reason: "فشل ربط الحساب بسجل الموظف؛ تم التراجع عن إنشائه" });
          continue;
        }

        created.push({ employee_id: employeeId, employee_name: fullName, email, role: employeeRole });
      }

      return json({
        ok: true,
        created,
        skipped,
        failed,
        summary: {
          total: employeeIds.length,
          created: created.length,
          skipped: skipped.length,
          failed: failed.length
        }
      });
    }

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
    if (!(await canCallerManageShift(String(employee.employee_data?.shift || "")))) {
      return json({ error: "لا تملك صلاحية إنشاء حساب لموظف من هذا الشفت." }, 403);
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
