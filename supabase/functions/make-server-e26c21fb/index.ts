// MODULUM · Edge Function multiempresa (reemplaza index.ts de make-server-e26c21fb)
// Cambios respecto a la versión por usuario:
//  · Todo se indexa por EMPRESA (no por usuario): el equipo comparte escenas y fichas.
//  · Cada escena y cada ficha tiene su propia llave en KV (se acabó el arreglo único que
//    se leía y reescribía: con muchos usuarios guardando a la vez se perdían escenas).
//  · Cada ruta exige empresa activa y rol (aurea_mi_empresa) y respeta "solo propios".
import { Hono } from "npm:hono";
import { cors } from "npm:hono/cors";
import { logger } from "npm:hono/logger";
import { createClient } from "jsr:@supabase/supabase-js@2.49.8";
import * as kv from "./kv_store.tsx";
import { registrarAprobacion, ESTADOS_BLOQUEAN_ESCENA } from "./aprobacion.ts";   // se asume el kv_store estándar: get, set, del, mdel, getByPrefix
const app = new Hono();
const BUCKET = "mecanizados";
const SCENE_BUCKET = "escenas";
const prefix = "/make-server-e26c21fb";

// ▼ Quién puede escribir (guardar/borrar escenas, publicar o limpiar mecanizados). 'lectura' nunca.
const ESCRIBE = ["admin", "disenador", "asesor", "produccion"];

const admin = () => createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
);

async function usuario(c: any) {
  const authorization = c.req.header("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) return null;
  const client = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: authorization } } },
  );
  const { data, error } = await client.auth.getUser();
  return error || !data.user ? null : { user: data.user, client };
}

// Sesión + empresa activa + rol. Devuelve { res } si hay que cortar, o el contexto.
async function ctx(c: any, roles?: string[]): Promise<any> {
  const auth = await usuario(c);
  if (!auth) return { res: c.json({ error: "Sesión no válida" }, 401) };
  const { data, error } = await auth.client.rpc("aurea_mi_empresa");
  if (error || !data?.empresa_id || data.activo === false) {
    return { res: c.json({ error: "Tu usuario no pertenece a una empresa activa" }, 403) };
  }
  if (roles && !roles.includes(data.rol)) return { res: c.json({ error: "Tu rol no permite esta acción" }, 403) };
  return { auth, empresaId: String(data.empresa_id), rol: String(data.rol), soloPropios: !!data.solo_propios };
}

async function crearBucket(nombre: string, limiteMB: number) {
  const s = admin();
  const { data } = await s.storage.getBucket(nombre);
  if (!data) {
    const { error } = await s.storage.createBucket(nombre, {
      public: false, fileSizeLimit: limiteMB * 1024 * 1024, allowedMimeTypes: ["application/json"],
    });
    if (error && !/already exists/i.test(error.message)) throw error;
  }
}
const asegurarBucket = () => crearBucket(BUCKET, 5);
const asegurarBucketEscenas = () => crearBucket(SCENE_BUCKET, 25);

// ---------- llaves por EMPRESA (una llave por escena / por ficha: sin carreras de escritura) ----------
const sceneKey = (empresaId: string, id: string) => `scene:${empresaId}:${id}`;
const prodSceneKey = (empresaId: string, projectId: string, sceneId: string) => `production-scene:${empresaId}:${projectId}:${sceneId}`;
const ID_OK = /^[a-zA-Z0-9_-]{1,128}$/;

async function escenasEmpresa(empresaId: string): Promise<any[]> {
  const v = await kv.getByPrefix(`scene:${empresaId}:`);
  return Array.isArray(v) ? v : [];
}

// Proyectos que este usuario puede ver (el RLS de "proyectos" decide; incluye "solo propios" de asesores)
async function proyectosVisibles(auth: any, ids: string[]) {
  const u = [...new Set(ids.filter(Boolean).map(String))], ok = new Set<string>();
  for (let i = 0; i < u.length; i += 100) {
    const { data } = await auth.client.from("proyectos").select("id").in("id", u.slice(i, i + 100));
    (data || []).forEach((r: any) => ok.add(String(r.id)));
  }
  return ok;
}
async function verificarProyecto(auth: any, projectId: string) {
  const { data, error } = await auth.client.from("proyectos").select("id").eq("id", projectId).maybeSingle();
  return !error && data;
}

// Estado del proyecto que impide tocar la escena (aprobación en curso o ya aprobada). null = libre.
async function estadoBloqueanteEscena(auth: any, projectId: string): Promise<string | null> {
  const { data } = await auth.client.from("proyectos").select("estado").eq("id", projectId).maybeSingle();
  return data && ESTADOS_BLOQUEAN_ESCENA.includes(data.estado) ? String(data.estado) : null;
}
const msgBloqueo = (estado: string) =>
  `El proyecto está en «${estado}». La escena no se puede modificar; para cambios, pide al estudio que solicite una nueva versión.`;

async function limpiarProyecto(empresaId: string, projectId: string) {
  const escenas = await kv.getByPrefix(`production-scene:${empresaId}:${projectId}:`) || [];
  let archivos = 0, fichas = 0;
  for (const sc of escenas) {
    const paths = Array.isArray(sc.paths) ? sc.paths : [], tokens = Array.isArray(sc.tokens) ? sc.tokens : [];
    if (paths.length) {
      const { error } = await admin().storage.from(BUCKET).remove(paths);
      if (error) throw error;
    }
    if (tokens.length) await kv.mdel(tokens.map((t: string) => `production-piece:${t}`));
    await kv.del(prodSceneKey(empresaId, projectId, String(sc.sceneId)));
    archivos += paths.length; fichas += tokens.length;
  }
  return { archivos, fichas };
}

async function limpiarLoteProduccion(lote: any) {
  const paths = Array.isArray(lote?.paths) ? lote.paths : [];
  const tokens = Array.isArray(lote?.tokens) ? lote.tokens : [];
  if (paths.length) {
    const { error } = await admin().storage.from(BUCKET).remove(paths);
    if (error) throw error;
  }
  if (tokens.length) await kv.mdel(tokens.map((t: string) => `production-piece:${t}`));
}

app.use('*', logger(console.log));
app.use("/*", cors({
  origin: "https://aureaestudioco.github.io",
  allowHeaders: ["Content-Type", "Authorization"],
  allowMethods: ["GET", "POST", "PUT", "DELETE", "OPTIONS"],
  exposeHeaders: ["Content-Length"],
  maxAge: 600,
}));

app.get("/make-server-e26c21fb/health", (c) => c.json({ status: "ok" }));

// ================= APROBACIÓN DEL CLIENTE (enlace + código + firma) =================
registrarAprobacion(app, { prefix, ESCRIBE, ctx, admin, verificarProyecto, kv });

// ================= ESCENAS (compartidas por toda la empresa) =================
app.get(`${prefix}/scenes`, async (c) => {
  try {
    const x = await ctx(c); if (x.res) return x.res;
    let scenes = await escenasEmpresa(x.empresaId);
    if (x.rol === "asesor" && x.soloPropios) {
      const ok = await proyectosVisibles(x.auth, scenes.map((s: any) => s.projectId));
      scenes = scenes.filter((s: any) => ok.has(String(s.projectId)));
    }
    const { data: act, error: actErr } = await x.auth.client.rpc("aurea_bloqueos_activos");
    if (actErr) throw actErr;
    const usoPor = new Map((Array.isArray(act) ? act : []).map((l: any) => [String(l.escena_id), l]));
    return c.json({ scenes: scenes.map(({ path: _path, ...scene }: any) => {
      const u: any = usoPor.get(String(scene.id));
      return u ? { ...scene, enUsoPor: u.email, enUsoDesde: u.desde } : scene;
    }) });
  } catch (error) {
    console.error("scenes/list", error);
    return c.json({ error: "No se pudieron cargar las escenas" }, 500);
  }
});

app.get(`${prefix}/scenes/:id`, async (c) => {
  try {
    const x = await ctx(c); if (x.res) return x.res;
    const id = c.req.param("id");
    if (!ID_OK.test(id)) return c.json({ error: "Escena no válida" }, 400);
    const ref = await kv.get(sceneKey(x.empresaId, id));
    if (!ref?.path) return c.json({ error: "No encontré esa escena en tu empresa" }, 404);
    if (x.rol === "asesor" && x.soloPropios && !(await proyectosVisibles(x.auth, [ref.projectId])).has(String(ref.projectId))) {
      return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    }
    const { data, error } = await admin().storage.from(SCENE_BUCKET).download(ref.path);
    if (error || !data) return c.json({ error: "No se pudo descargar la escena" }, 404);
    return c.json({ scene: JSON.parse(await data.text()) });
  } catch (error) {
    console.error("scenes/get", error);
    return c.json({ error: "No se pudo abrir la escena" }, 500);
  }
});

app.post(`${prefix}/scenes/sync`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const { auth, empresaId } = x;
    const body = await c.req.json();
    const scene = body?.scene;
    const id = String(scene?.id || "");
    const projectId = String(scene?.proyecto?.id || "");
    if (!ID_OK.test(id) || !projectId || !scene?.nombre) return c.json({ error: "Datos de escena incompletos" }, 400);
    if (!(await verificarProyecto(auth, projectId))) return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    const bloqueo = await estadoBloqueanteEscena(auth, projectId);
    if (bloqueo) return c.json({ error: msgBloqueo(bloqueo), code: "proyecto_bloqueado", estado: bloqueo }, 409);

    const previo = await kv.get(sceneKey(empresaId, id));
    // Edición simultánea: si el cliente envía la versión que cargó y alguien guardó después, avisa en vez de pisar.
    if (previo && body.baseActualizada && previo.actualizada && previo.actualizada !== body.baseActualizada) {
      return c.json({ error: "Otra persona modificó esta escena. Recárgala antes de guardar.", code: "conflicto",
        actualizada: previo.actualizada, actualizadaPor: previo.actualizadaPor || null }, 409);
    }
    const { data: lk, error: lkErr } = await auth.client.rpc("aurea_tomar_bloqueo", { p_escena: id, p_segundos: 90 });
    if (lkErr) throw lkErr;
    if (!lk?.ok) return c.json({ error: "La escena la está usando " + (lk?.por || "otra persona") + ". Ábrela en solo lectura y espera a que la libere.", code: "bloqueada", por: lk?.por, desde: lk?.desde }, 423);
    await asegurarBucketEscenas();
    const path = previo?.path || `${empresaId}/${id}.json`;   // las escenas viejas conservan su ruta
    const updatedAt = new Date().toISOString();
    const { error } = await admin().storage.from(SCENE_BUCKET).upload(
      path, JSON.stringify({ ...scene, actualizada: updatedAt }), { contentType: "application/json", upsert: true });
    if (error) throw error;
    const metadata = {
      id, projectId, path, empresaId,
      proyecto: scene.proyecto,
      nombre: String(scene.nombre),
      estado: scene.estado || "borrador",
      creada: previo?.creada || scene.creada || updatedAt,
      creadaPor: previo?.creadaPor || auth.user.email || auth.user.id,
      actualizada: updatedAt,
      actualizadaPor: auth.user.email || auth.user.id,
      exportada: scene.exportada || null,
    };
    await kv.set(sceneKey(empresaId, id), metadata);
    const { path: _path, ...publicMetadata } = metadata;
    return c.json({ scene: publicMetadata });
  } catch (error) {
    console.error("scenes/sync", error);
    return c.json({ error: error instanceof Error ? error.message : "No se pudo guardar la escena" }, 500);
  }
});

app.delete(`${prefix}/scenes/:id`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const id = c.req.param("id");
    if (!ID_OK.test(id)) return c.json({ error: "Escena no válida" }, 400);
    const ref = await kv.get(sceneKey(x.empresaId, id));
    if (ref?.projectId && !(await verificarProyecto(x.auth, String(ref.projectId)))) {
      return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    }
    const bloqueo = ref?.projectId ? await estadoBloqueanteEscena(x.auth, String(ref.projectId)) : null;
    if (bloqueo) return c.json({ error: msgBloqueo(bloqueo), code: "proyecto_bloqueado", estado: bloqueo }, 409);
    let lockTaken = false;
    if (ref?.projectId) {
      const { data: lock, error } = await x.auth.client.rpc("aurea_tomar_bloqueo", { p_escena: id, p_segundos: 90 });
      if (error) throw error;
      if (!lock?.ok) return c.json({ error: "La escena la está usando " + (lock?.por || "otra persona") + ".", code: "bloqueada", por: lock?.por }, 423);
      lockTaken = true;
    }
    try {
      if (ref?.path) {
        const { error } = await admin().storage.from(SCENE_BUCKET).remove([ref.path]);
        if (error) throw error;
      }
      await kv.del(sceneKey(x.empresaId, id));
    } finally {
      if (lockTaken) {
        const { error } = await x.auth.client.rpc("aurea_soltar_bloqueo", { p_escena: id });
        if (error) throw error;
      }
    }
    return c.json({ deleted: Boolean(ref) });
  } catch (error) {
    console.error("scenes/delete", error);
    return c.json({ error: error instanceof Error ? error.message : "No se pudo eliminar la escena" }, 500);
  }
});

app.post(`${prefix}/scenes/cleanup-project`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const { projectId } = await c.req.json();
    if (!projectId || !(await verificarProyecto(x.auth, String(projectId)))) {
      return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    }
    const bloqueo = await estadoBloqueanteEscena(x.auth, String(projectId));
    if (bloqueo) return c.json({ error: msgBloqueo(bloqueo), code: "proyecto_bloqueado", estado: bloqueo }, 409);
    const selected = (await escenasEmpresa(x.empresaId)).filter((s: any) => String(s.projectId) === String(projectId));
    const locks: string[] = [];
    try {
      for (const scene of selected) {
        const { data: lock, error } = await x.auth.client.rpc("aurea_tomar_bloqueo", { p_escena: String(scene.id), p_segundos: 90 });
        if (error) throw error;
        if (!lock?.ok) {
          return c.json({ error: "La escena la está usando " + (lock?.por || "otra persona") + ".", code: "bloqueada", por: lock?.por }, 423);
        }
        locks.push(String(scene.id));
      }
      const paths = selected.map((s: any) => s.path).filter(Boolean);
      if (paths.length) {
        const { error } = await admin().storage.from(SCENE_BUCKET).remove(paths);
        if (error) throw error;
      }
      if (selected.length) await kv.mdel(selected.map((s: any) => sceneKey(x.empresaId, s.id)));
    } finally {
      for (const lockedId of locks) {
        const { error } = await x.auth.client.rpc("aurea_soltar_bloqueo", { p_escena: lockedId });
        if (error) throw error;
      }
    }
    return c.json({ deleted: selected.length });
  } catch (error) {
    console.error("scenes/cleanup-project", error);
    return c.json({ error: error instanceof Error ? error.message : "No se pudieron eliminar las escenas" }, 500);
  }
});

// ================= BLOQUEO DE ESCENA =================
app.post(`${prefix}/scenes/:id/lock`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const id = c.req.param("id");
    if (!ID_OK.test(id)) return c.json({ error: "Escena no válida" }, 400);
    const ref = await kv.get(sceneKey(x.empresaId, id));
    if (!ref?.projectId) return c.json({ error: "No encontré esa escena en tu empresa" }, 404);
    if (!(await verificarProyecto(x.auth, String(ref.projectId)))) return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    const { data: lk, error } = await x.auth.client.rpc("aurea_tomar_bloqueo", { p_escena: id, p_segundos: 90 });
    if (error) throw error;
    if (!lk?.ok) return c.json({ error: "La escena la está usando " + (lk?.por || "otra persona") + ".", code: "bloqueada", por: lk?.por, desde: lk?.desde }, 423);
    return c.json({ ok: true, por: lk.por, desde: lk.desde });
  } catch (error) {
    console.error("scenes/lock", error);
    return c.json({ error: "No se pudo reservar la escena" }, 500);
  }
});

app.post(`${prefix}/scenes/:id/unlock`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const id = c.req.param("id");
    if (!ID_OK.test(id)) return c.json({ error: "Escena no válida" }, 400);
    const ref = await kv.get(sceneKey(x.empresaId, id));
    if (!ref?.projectId) return c.json({ error: "No encontré esa escena en tu empresa" }, 404);
    if (!(await verificarProyecto(x.auth, String(ref.projectId)))) return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    const { error } = await x.auth.client.rpc("aurea_soltar_bloqueo", { p_escena: id });
    if (error) throw error;
    return c.json({ ok: true });
  } catch (error) {
    console.error("scenes/unlock", error);
    return c.json({ error: "No se pudo liberar la escena" }, 500);
  }
});

// ================= PRODUCCIÓN (fichas QR y mecanizados) =================
app.post(`${prefix}/production/sync`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const { auth, empresaId } = x;
    const body = await c.req.json();
    const projectId = String(body.projectId || "");
    const sceneId = String(body.sceneId || "");
    const pieces = Array.isArray(body.pieces) ? body.pieces : [];
    if (!projectId || !ID_OK.test(sceneId) || !pieces.length || pieces.length > 5000) return c.json({ error: "Datos de producción incompletos o sceneId no válido" }, 400);

    const { data: project, error: projectError } = await auth.client
      .from("proyectos").select("id,estado").eq("id", projectId).maybeSingle();
    if (projectError || !project) return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    if (["entregado", "cancelado"].includes(project.estado)) return c.json({ error: "El proyecto está cerrado; no se pueden publicar nuevos mecanizados" }, 409);

    await asegurarBucket();
    const key = prodSceneKey(empresaId, projectId, sceneId);
    const anterior = await kv.get(key);
    const batchId = crypto.randomUUID().replace(/-/g, "");
    const storage = admin().storage.from(BUCKET), paths: string[] = [], tokens: string[] = [], result: any[] = [];
    try {
      for (const piece of pieces) {
        const token = crypto.randomUUID().replace(/-/g, "");
        const safeNum = String(piece.num || token).replace(/[^a-zA-Z0-9_-]/g, "_");
        const path = `${empresaId}/${projectId}/${sceneId}/${batchId}/${safeNum}_${token}.json`;
        const payload = Object.assign({}, piece, { token, projectId, sceneId, empresaId, publishedAt: new Date().toISOString() });
        const { error } = await storage.upload(path, JSON.stringify(payload), { contentType: "application/json", upsert: false });
        if (error) throw error;
        paths.push(path);
        tokens.push(token);
        await kv.set(`production-piece:${token}`, { path, empresaId, projectId });
        result.push({ num: piece.num, token });
      }
      await kv.set(key, { batchId, paths, tokens, empresaId, projectId, sceneId, publicadaPor: auth.user.email || auth.user.id });
    } catch (error) {
      try {
        const current = await kv.get(key);
        if (current?.batchId !== batchId) await limpiarLoteProduccion({ paths, tokens });
      } catch (cleanupError) {
        console.error("production/sync rollback lote", cleanupError);
      }
      throw error;
    }
    if (anterior) await limpiarLoteProduccion(anterior);
    return c.json({ pieces: result });
  } catch (error) {
    console.error("production/sync", error);
    return c.json({ error: error instanceof Error ? error.message : "No se pudieron publicar los mecanizados" }, 500);
  }
});

// Ficha QR: pública A PROPÓSITO (se escanea en el taller sin iniciar sesión). El token es aleatorio de 128 bits.
app.get(`${prefix}/production/piece/:token`, async (c) => {
  try {
    const token = c.req.param("token");
    if (!/^[a-f0-9]{32}$/i.test(token)) return c.json({ error: "Ficha no válida" }, 400);
    const ref = await kv.get(`production-piece:${token}`);
    if (!ref?.path) return c.json({ error: "La ficha fue eliminada o el proyecto ya fue entregado" }, 410);
    const { data, error } = await admin().storage.from(BUCKET).download(ref.path);
    if (error || !data) return c.json({ error: "La ficha ya no está disponible" }, 410);
    return new Response(await data.text(), { headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" } });
  } catch (error) {
    console.error("production/piece", error);
    return c.json({ error: "No se pudo abrir la ficha" }, 500);
  }
});

app.post(`${prefix}/production/cleanup`, async (c) => {
  try {
    const x = await ctx(c, ESCRIBE); if (x.res) return x.res;
    const { projectId } = await c.req.json();
    if (!projectId || !(await verificarProyecto(x.auth, String(projectId)))) return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    const { data: project, error } = await x.auth.client.from("proyectos").select("id,estado")
      .eq("id", String(projectId)).maybeSingle();
    if (error) throw error;
    if (!project) return c.json({ error: "No tienes acceso a este proyecto" }, 403);
    if (!["entregado", "cancelado"].includes(project.estado) && x.rol !== "admin") {
      return c.json({ error: "Solo se permite limpiar mecanizados en proyectos entregados o cancelados. Un administrador puede autorizar una excepción.", code: "proyecto_activo" }, 409);
    }
    return c.json(await limpiarProyecto(x.empresaId, String(projectId)));
  } catch (error) {
    console.error("production/cleanup", error);
    return c.json({ error: error instanceof Error ? error.message : "No se pudieron eliminar los mecanizados" }, 500);
  }
});

Deno.serve(app.fetch);
