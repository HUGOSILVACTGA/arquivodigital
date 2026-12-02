import { withSupabase } from "jsr:@supabase/server@^1";
import { createClient } from "npm:@supabase/supabase-js@2";

async function hashIp(ip: string, pepper: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(pepper),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"]
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    key,
    new TextEncoder().encode(ip)
  );
  return Array.from(new Uint8Array(signature))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("");
}

export default {
  fetch: withSupabase(
    { auth: "publishable" },
    async (req, _ctx) => {
      if (req.method !== "POST") {
        return Response.json({ error: "Metodo nao permitido" }, { status: 405 });
      }

      try {
        const body = await req.json();
        const username = String(body.username ?? "").trim().toLowerCase();
        const password = String(body.password ?? "");

        if (
          !/^[a-z0-9._-]{2,30}$/.test(username) ||
          password.length < 1 ||
          password.length > 256
        ) {
          return Response.json(
            { error: "Usuario ou senha invalidos" },
            { status: 401 }
          );
        }

        const url = Deno.env.get("SUPABASE_URL");
        const secretKeys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")!);
        const publishableKeys = JSON.parse(
          Deno.env.get("SUPABASE_PUBLISHABLE_KEYS")!
        );
        const pepper = Deno.env.get("LOGIN_RATE_LIMIT_PEPPER");

        if (!url || !pepper || !secretKeys.default || !publishableKeys.default) {
          throw new Error("Configuracao incompleta");
        }

        const ip = req.headers.get("cf-connecting-ip")?.trim() ?? "";
        if (!ip) {
          return Response.json(
            { error: "Origem nao identificada" },
            { status: 503 }
          );
        }

        const ipHash = await hashIp(ip, pepper);
        const admin = createClient(url, secretKeys.default, {
          auth: { persistSession: false, autoRefreshToken: false }
        });

        const { data: allowed, error: checkError } = await admin.rpc(
          "manage_login_rate_limit",
          {
            p_username: username,
            p_ip_hash: ipHash,
            p_action: "check"
          }
        );
        if (checkError) throw new Error("Falha ao consultar limite de login");

        if (allowed !== true) {
          return Response.json(
            { error: "Muitas tentativas. Aguarde 15 minutos." },
            { status: 429 }
          );
        }

        const { data: profile, error: profileError } = await admin
          .from("profiles")
          .select("id, username, active")
          .eq("username", username)
          .maybeSingle();

        if (profileError) throw new Error("Falha ao consultar perfil");

        if (!profile || !profile.active) {
          const { error } = await admin.rpc("manage_login_rate_limit", {
            p_username: username,
            p_ip_hash: ipHash,
            p_action: "failure"
          });
          if (error) throw new Error("Falha ao registrar tentativa");
          return Response.json(
            { error: "Usuario ou senha invalidos" },
            { status: 401 }
          );
        }

        const authClient = createClient(url, publishableKeys.default, {
          auth: { persistSession: false, autoRefreshToken: false }
        });

        const alias = `${username}@login.arquivodigital.invalid`;
        const { data, error } = await authClient.auth.signInWithPassword({
          email: alias,
          password
        });

        if (
          error ||
          !data.session ||
          !data.user ||
          data.user.id !== profile.id
        ) {
          const { error: failureError } = await admin.rpc(
            "manage_login_rate_limit",
            {
              p_username: username,
              p_ip_hash: ipHash,
              p_action: "failure"
            }
          );
          if (failureError) throw new Error("Falha ao registrar tentativa");
          return Response.json(
            { error: "Usuario ou senha invalidos" },
            { status: 401 }
          );
        }

        const { error: clearError } = await admin.rpc(
          "manage_login_rate_limit",
          {
            p_username: username,
            p_ip_hash: ipHash,
            p_action: "success"
          }
        );
        if (clearError) throw new Error("Falha ao limpar controle de login");

        return Response.json({
          success: true,
          access_token: data.session.access_token,
          refresh_token: data.session.refresh_token,
          expires_at: data.session.expires_at,
          expires_in: data.session.expires_in,
          token_type: data.session.token_type,
          user: { id: data.user.id, username: profile.username }
        });
      } catch {
        return Response.json({ error: "Erro interno no login" }, { status: 500 });
      }
    }
  )
};
